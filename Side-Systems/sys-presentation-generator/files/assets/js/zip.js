/**
 * Minimal ZIP reader/writer for offline PPTX ↔ HTML package handling.
 * Uses native DecompressionStream / CompressionStream (Chromium / Edge).
 */
(function (global) {
  'use strict';

  var enc = new TextEncoder();
  var dec = new TextDecoder('utf-8');

  function u16(v, o) { return v.getUint16(o, true); }
  function u32(v, o) { return v.getUint32(o, true); }
  function writeU16(arr, o, n) { arr[o] = n & 255; arr[o + 1] = (n >>> 8) & 255; }
  function writeU32(arr, o, n) {
    arr[o] = n & 255; arr[o + 1] = (n >>> 8) & 255;
    arr[o + 2] = (n >>> 16) & 255; arr[o + 3] = (n >>> 24) & 255;
  }

  function crcTable() {
    var t = new Uint32Array(256);
    for (var n = 0; n < 256; n++) {
      var c = n;
      for (var k = 0; k < 8; k++) c = (c & 1) ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
      t[n] = c >>> 0;
    }
    return t;
  }
  var CRC = crcTable();
  function crc32(buf) {
    var c = 0xffffffff;
    for (var i = 0; i < buf.length; i++) c = CRC[(c ^ buf[i]) & 255] ^ (c >>> 8);
    return (c ^ 0xffffffff) >>> 0;
  }

  async function inflateRaw(bytes) {
    if (!bytes || !bytes.length) return new Uint8Array(0);
    if (typeof DecompressionStream === 'undefined') {
      throw new Error('הדפדפן לא תומך בפריסת ZIP מקומית');
    }
    var ds = new DecompressionStream('deflate-raw');
    var writer = ds.writable.getWriter();
    var reader = ds.readable.getReader();
    writer.write(bytes);
    writer.close();
    var chunks = [];
    var total = 0;
    while (true) {
      var r = await reader.read();
      if (r.done) break;
      chunks.push(r.value);
      total += r.value.length;
    }
    var out = new Uint8Array(total);
    var off = 0;
    for (var i = 0; i < chunks.length; i++) {
      out.set(chunks[i], off);
      off += chunks[i].length;
    }
    return out;
  }

  async function deflateRaw(bytes) {
    if (!bytes || !bytes.length) return new Uint8Array(0);
    if (typeof CompressionStream === 'undefined') {
      throw new Error('הדפדפן לא תומך בדחיסת ZIP מקומית');
    }
    var cs = new CompressionStream('deflate-raw');
    var writer = cs.writable.getWriter();
    var reader = cs.readable.getReader();
    writer.write(bytes);
    writer.close();
    var chunks = [];
    var total = 0;
    while (true) {
      var r = await reader.read();
      if (r.done) break;
      chunks.push(r.value);
      total += r.value.length;
    }
    var out = new Uint8Array(total);
    var off = 0;
    for (var i = 0; i < chunks.length; i++) {
      out.set(chunks[i], off);
      off += chunks[i].length;
    }
    return out;
  }

  function findEocd(view, bytes) {
    // EOCD is at the end; comment can be up to 65535 bytes.
    var min = Math.max(0, bytes.length - 65557);
    for (var i = bytes.length - 22; i >= min; i--) {
      if (u32(view, i) === 0x06054b50) return i;
    }
    return -1;
  }

  /**
   * @param {ArrayBuffer} buffer
   * @returns {Promise<Record<string, Uint8Array>>}
   */
  async function unzip(buffer) {
    var view = new DataView(buffer);
    var bytes = new Uint8Array(buffer);
    var files = Object.create(null);
    var eocd = findEocd(view, bytes);
    if (eocd < 0) throw new Error('קובץ ZIP לא תקין (חסר EOCD)');

    var entries = u16(view, eocd + 10);
    var centralOffset = u32(view, eocd + 16);
    var offset = centralOffset;

    for (var n = 0; n < entries; n++) {
      if (u32(view, offset) !== 0x02014b50) throw new Error('רשומת ZIP מרכזית פגומה');
      var method = u16(view, offset + 10);
      var compSize = u32(view, offset + 20);
      var nameLen = u16(view, offset + 28);
      var extraLen = u16(view, offset + 30);
      var commentLen = u16(view, offset + 32);
      var localOff = u32(view, offset + 42);
      var name = dec.decode(bytes.subarray(offset + 46, offset + 46 + nameLen));
      var nextCentral = offset + 46 + nameLen + extraLen + commentLen;

      if (!name.endsWith('/')) {
        if (u32(view, localOff) !== 0x04034b50) throw new Error('כותרת מקומית חסרה: ' + name);
        var localNameLen = u16(view, localOff + 26);
        var localExtraLen = u16(view, localOff + 28);
        // Prefer sizes from local header when present; else central.
        var localComp = u32(view, localOff + 18);
        var useComp = localComp || compSize;
        var dataStart = localOff + 30 + localNameLen + localExtraLen;
        var data = bytes.subarray(dataStart, dataStart + useComp);
        var content;
        if (method === 0) content = data.slice();
        else if (method === 8) content = await inflateRaw(data);
        else throw new Error('שיטת דחיסה לא נתמכת (' + method + ') ב-' + name);
        files[name.replace(/\\/g, '/')] = content;
      }
      offset = nextCentral;
    }
    return files;
  }

  /**
   * @param {Record<string, Uint8Array|string|ArrayBuffer>} entries
   * @returns {Promise<Blob>}
   */
  async function zip(entries) {
    var locals = [];
    var central = [];
    var offset = 0;
    var names = Object.keys(entries);
    for (var i = 0; i < names.length; i++) {
      var name = names[i].replace(/\\/g, '/');
      var raw = entries[name];
      var data;
      if (typeof raw === 'string') data = enc.encode(raw);
      else if (raw instanceof ArrayBuffer) data = new Uint8Array(raw);
      else data = raw;
      var nameBytes = enc.encode(name);
      var compressed = await deflateRaw(data);
      var useStore = compressed.length >= data.length;
      var payload = useStore ? data : compressed;
      var method = useStore ? 0 : 8;
      var crc = crc32(data);
      var local = new Uint8Array(30 + nameBytes.length + payload.length);
      writeU32(local, 0, 0x04034b50);
      writeU16(local, 4, 20);
      writeU16(local, 6, 0);
      writeU16(local, 8, method);
      writeU16(local, 10, 0);
      writeU16(local, 12, 0);
      writeU32(local, 14, crc);
      writeU32(local, 18, payload.length);
      writeU32(local, 22, data.length);
      writeU16(local, 26, nameBytes.length);
      writeU16(local, 28, 0);
      local.set(nameBytes, 30);
      local.set(payload, 30 + nameBytes.length);
      locals.push(local);

      var cen = new Uint8Array(46 + nameBytes.length);
      writeU32(cen, 0, 0x02014b50);
      writeU16(cen, 4, 20);
      writeU16(cen, 6, 20);
      writeU16(cen, 8, 0);
      writeU16(cen, 10, method);
      writeU16(cen, 12, 0);
      writeU16(cen, 14, 0);
      writeU32(cen, 16, crc);
      writeU32(cen, 20, payload.length);
      writeU32(cen, 24, data.length);
      writeU16(cen, 28, nameBytes.length);
      writeU16(cen, 30, 0);
      writeU16(cen, 32, 0);
      writeU16(cen, 34, 0);
      writeU16(cen, 36, 0);
      writeU32(cen, 38, 0);
      writeU32(cen, 42, offset);
      cen.set(nameBytes, 46);
      central.push(cen);
      offset += local.length;
    }
    var centralSize = 0;
    for (var c = 0; c < central.length; c++) centralSize += central[c].length;
    var end = new Uint8Array(22);
    writeU32(end, 0, 0x06054b50);
    writeU16(end, 4, 0);
    writeU16(end, 6, 0);
    writeU16(end, 8, names.length);
    writeU16(end, 10, names.length);
    writeU32(end, 12, centralSize);
    writeU32(end, 16, offset);
    writeU16(end, 20, 0);
    return new Blob(locals.concat(central).concat([end]), { type: 'application/zip' });
  }

  function mimeFromName(name) {
    var n = name.toLowerCase();
    if (/\.png$/i.test(n)) return 'image/png';
    if (/\.jpe?g$/i.test(n)) return 'image/jpeg';
    if (/\.gif$/i.test(n)) return 'image/gif';
    if (/\.webp$/i.test(n)) return 'image/webp';
    if (/\.svg$/i.test(n)) return 'image/svg+xml';
    if (/\.bmp$/i.test(n)) return 'image/bmp';
    if (/\.emf$/i.test(n) || /\.wmf$/i.test(n)) return 'image/emf';
    if (/\.mp4$/i.test(n)) return 'video/mp4';
    if (/\.webm$/i.test(n)) return 'video/webm';
    if (/\.mov$/i.test(n)) return 'video/quicktime';
    if (/\.avi$/i.test(n)) return 'video/x-msvideo';
    if (/\.wmv$/i.test(n)) return 'video/x-ms-wmv';
    if (/\.m4v$/i.test(n)) return 'video/x-m4v';
    if (/\.mp3$/i.test(n)) return 'audio/mpeg';
    if (/\.wav$/i.test(n)) return 'audio/wav';
    if (/\.m4a$/i.test(n)) return 'audio/mp4';
    return 'application/octet-stream';
  }

  function toBlobUrl(bytes, mime) {
    return URL.createObjectURL(new Blob([bytes], { type: mime || 'application/octet-stream' }));
  }

  function bytesToBase64(bytes) {
    var chunk = 0x8000;
    var binary = '';
    for (var i = 0; i < bytes.length; i += chunk) {
      binary += String.fromCharCode.apply(null, bytes.subarray(i, i + chunk));
    }
    return btoa(binary);
  }

  global.PptxZip = {
    unzip: unzip,
    zip: zip,
    mimeFromName: mimeFromName,
    toBlobUrl: toBlobUrl,
    bytesToBase64: bytesToBase64,
    decodeText: function (bytes) { return dec.decode(bytes); }
  };
})(window);
