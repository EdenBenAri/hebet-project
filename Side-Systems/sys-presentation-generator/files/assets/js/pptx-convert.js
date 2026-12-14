/**
 * PPTX → HTML slide model converter (client-side, offline).
 * Reads shapes, text, images, videos and basic fills from Office Open XML.
 */
(function (global) {
  'use strict';

  var EMU_PER_PX = 9525; // 96 DPI: 914400/96
  // Most org decks use ADUMA; keep it first so HTML matches PowerPoint on client PCs.
  var DEFAULT_FONT = 'ADUMA';
  var FONT_STACK = 'ADUMA, Aduma, "Segoe UI", Arial, sans-serif';
  var NS = {
    a: 'http://schemas.openxmlformats.org/drawingml/2006/main',
    r: 'http://schemas.openxmlformats.org/officeDocument/2006/relationships',
    p: 'http://schemas.openxmlformats.org/presentationml/2006/main',
    a14: 'http://schemas.microsoft.com/office/drawing/2010/main'
  };

  function parseXml(bytesOrText) {
    var text = typeof bytesOrText === 'string' ? bytesOrText : PptxZip.decodeText(bytesOrText);
    return new DOMParser().parseFromString(text, 'application/xml');
  }

  function attr(el, name, fallback) {
    if (!el) return fallback;
    var v = el.getAttribute(name);
    return v == null || v === '' ? fallback : v;
  }

  function emu(n) {
    var v = parseInt(n, 10);
    return isNaN(v) ? 0 : v;
  }

  function emuToPx(n) {
    return emu(n) / EMU_PER_PX;
  }

  function child(el, local) {
    if (!el) return null;
    for (var i = 0; i < el.children.length; i++) {
      if (el.children[i].localName === local) return el.children[i];
    }
    return null;
  }

  function children(el, local) {
    var out = [];
    if (!el) return out;
    for (var i = 0; i < el.children.length; i++) {
      if (el.children[i].localName === local) out.push(el.children[i]);
    }
    return out;
  }

  function deep(el, path) {
    var cur = el;
    var parts = path.split('/');
    for (var i = 0; i < parts.length; i++) {
      cur = child(cur, parts[i]);
      if (!cur) return null;
    }
    return cur;
  }

  function textContentOf(el) {
    return el ? (el.textContent || '') : '';
  }

  function srgb(hex) {
    if (!hex) return null;
    hex = String(hex).replace(/^#/, '');
    if (hex.length === 6) return '#' + hex.toUpperCase();
    return null;
  }

  function parseColor(el, themeColors) {
    if (!el) return null;
    var solid = child(el, 'solidFill') || (el.localName === 'solidFill' ? el : null);
    if (solid) {
      var srgbEl = child(solid, 'srgbClr');
      if (srgbEl) {
        var c = srgb(attr(srgbEl, 'val'));
        var alpha = child(srgbEl, 'alpha');
        if (alpha && c) {
          var a = emu(attr(alpha, 'val', '100000')) / 100000;
          return hexToRgba(c, a);
        }
        return c;
      }
      var scheme = child(solid, 'schemeClr');
      if (scheme && themeColors) {
        var key = attr(scheme, 'val');
        var mapped = themeColors[key] || themeColors[mapScheme(key)];
        if (mapped) {
          var lumMod = child(scheme, 'lumMod');
          var lumOff = child(scheme, 'lumOff');
          var tint = child(scheme, 'tint');
          var shade = child(scheme, 'shade');
          var col = mapped;
          if (lumMod || lumOff) col = applyLum(col, lumMod && emu(attr(lumMod, 'val')) / 100000, lumOff && emu(attr(lumOff, 'val')) / 100000);
          if (tint) col = applyTint(col, emu(attr(tint, 'val')) / 100000);
          if (shade) col = applyShade(col, emu(attr(shade, 'val')) / 100000);
          var alpha2 = child(scheme, 'alpha');
          if (alpha2) return hexToRgba(col, emu(attr(alpha2, 'val', '100000')) / 100000);
          return col;
        }
      }
    }
    return null;
  }

  function mapScheme(key) {
    var m = {
      dk1: 'dk1', lt1: 'lt1', dk2: 'dk2', lt2: 'lt2',
      accent1: 'accent1', accent2: 'accent2', accent3: 'accent3',
      accent4: 'accent4', accent5: 'accent5', accent6: 'accent6',
      hlink: 'hlink', folHlink: 'folHlink',
      tx1: 'dk1', tx2: 'dk2', bg1: 'lt1', bg2: 'lt2'
    };
    return m[key] || key;
  }

  function hexToRgb(hex) {
    hex = hex.replace('#', '');
    return {
      r: parseInt(hex.slice(0, 2), 16),
      g: parseInt(hex.slice(2, 4), 16),
      b: parseInt(hex.slice(4, 6), 16)
    };
  }

  function rgbToHex(r, g, b) {
    function h(n) { n = Math.max(0, Math.min(255, Math.round(n))); return ('0' + n.toString(16)).slice(-2); }
    return '#' + h(r) + h(g) + h(b);
  }

  function hexToRgba(hex, a) {
    var rgb = hexToRgb(hex);
    return 'rgba(' + rgb.r + ',' + rgb.g + ',' + rgb.b + ',' + a + ')';
  }

  function applyLum(hex, mod, off) {
    var rgb = hexToRgb(hex);
    function ch(v) {
      if (mod != null) v = v * mod;
      if (off != null) v = v + 255 * off;
      return v;
    }
    return rgbToHex(ch(rgb.r), ch(rgb.g), ch(rgb.b));
  }

  function applyTint(hex, t) {
    var rgb = hexToRgb(hex);
    return rgbToHex(rgb.r + (255 - rgb.r) * (1 - t), rgb.g + (255 - rgb.g) * (1 - t), rgb.b + (255 - rgb.b) * (1 - t));
  }

  function applyShade(hex, s) {
    var rgb = hexToRgb(hex);
    return rgbToHex(rgb.r * s, rgb.g * s, rgb.b * s);
  }

  function parseThemeColors(themeDoc) {
    var colors = {
      dk1: '#000000', lt1: '#FFFFFF', dk2: '#1F497D', lt2: '#EEECE1',
      accent1: '#4F81BD', accent2: '#C0504D', accent3: '#9BBB59',
      accent4: '#8064A2', accent5: '#4BACC6', accent6: '#F79646',
      hlink: '#0000FF', folHlink: '#800080'
    };
    if (!themeDoc) return colors;
    var clrScheme = themeDoc.getElementsByTagNameNS(NS.a, 'clrScheme')[0]
      || themeDoc.querySelector('clrScheme');
    if (!clrScheme) return colors;
    for (var i = 0; i < clrScheme.children.length; i++) {
      var node = clrScheme.children[i];
      var name = node.localName;
      var srgbEl = child(node, 'srgbClr') || child(node, 'sysClr');
      if (srgbEl) {
        var val = attr(srgbEl, 'lastClr') || attr(srgbEl, 'val');
        var c = srgb(val);
        if (c) colors[name] = c;
      }
    }
    return colors;
  }

  function typefaceOf(el) {
    return el ? (attr(el, 'typeface', '') || '') : '';
  }

  function parseThemeFonts(themeDoc) {
    // Defaults: Hebrew/complex-script decks → ADUMA
    var fonts = {
      majorLatin: DEFAULT_FONT,
      majorCs: DEFAULT_FONT,
      majorEa: DEFAULT_FONT,
      minorLatin: DEFAULT_FONT,
      minorCs: DEFAULT_FONT,
      minorEa: DEFAULT_FONT
    };
    if (!themeDoc) return fonts;
    var scheme = themeDoc.getElementsByTagNameNS(NS.a, 'fontScheme')[0]
      || themeDoc.querySelector('fontScheme');
    if (!scheme) return fonts;
    var major = child(scheme, 'majorFont');
    var minor = child(scheme, 'minorFont');
    function fill(group, prefix) {
      if (!group) return;
      var latin = typefaceOf(child(group, 'latin'));
      var ea = typefaceOf(child(group, 'ea'));
      var cs = typefaceOf(child(group, 'cs'));
      if (latin) fonts[prefix + 'Latin'] = latin;
      if (ea) fonts[prefix + 'Ea'] = ea;
      if (cs) fonts[prefix + 'Cs'] = cs;
    }
    fill(major, 'major');
    fill(minor, 'minor');
    return fonts;
  }

  function resolveTypeface(raw, themeFonts) {
    var name = (raw || '').trim();
    if (!name) return DEFAULT_FONT;
    // Theme placeholders from OOXML, e.g. +mn-cs / +mj-lt
    var m = name.match(/^\+(mj|mn)-(lt|ea|cs)$/i);
    if (m) {
      var major = m[1].toLowerCase() === 'mj';
      var kind = m[2].toLowerCase();
      var key = (major ? 'major' : 'minor') + (kind === 'lt' ? 'Latin' : kind === 'ea' ? 'Ea' : 'Cs');
      name = (themeFonts && themeFonts[key]) || DEFAULT_FONT;
    }
    // Strip Office junk / empty theme refs
    if (!name || name.charAt(0) === '+' || name === 'minor' || name === 'major') return DEFAULT_FONT;
    // Common aliases
    if (/^aduma$/i.test(name)) return 'ADUMA';
    return name;
  }

  function pickTypefaceFromRPr(rPr, themeFonts) {
    if (!rPr) return DEFAULT_FONT;
    // Hebrew text usually lives on cs; prefer it, then latin, then ea.
    var cs = typefaceOf(child(rPr, 'cs'));
    var latin = typefaceOf(child(rPr, 'latin'));
    var ea = typefaceOf(child(rPr, 'ea'));
    var raw = cs || latin || ea || '';
    return resolveTypeface(raw, themeFonts);
  }

  function cssFontFamily(font) {
    var primary = resolveTypeface(font, null);
    if (!primary || /^aduma$/i.test(primary)) return FONT_STACK;
    return JSON.stringify(primary) + ', ' + FONT_STACK;
  }

  function parseRels(relDoc) {
    var map = Object.create(null);
    if (!relDoc) return map;
    var rels = relDoc.getElementsByTagName('Relationship');
    for (var i = 0; i < rels.length; i++) {
      var id = rels[i].getAttribute('Id');
      var target = (rels[i].getAttribute('Target') || '').replace(/\\/g, '/');
      var type = rels[i].getAttribute('Type') || '';
      map[id] = { target: target, type: type };
    }
    return map;
  }

  function resolveMediaPath(slidePath, target) {
    if (!target) return null;
    if (/^https?:\/\//i.test(target) || /^file:/i.test(target)) return { external: target };
    // slide path like ppt/slides/slide1.xml → join with ../media/image1.png
    var base = slidePath.replace(/[^/]+$/, '');
    var parts = (base + target).split('/');
    var stack = [];
    for (var i = 0; i < parts.length; i++) {
      if (parts[i] === '' || parts[i] === '.') continue;
      if (parts[i] === '..') stack.pop();
      else stack.push(parts[i]);
    }
    return { path: stack.join('/') };
  }

  function parseXfrm(xfrm) {
    if (!xfrm) return null;
    var off = child(xfrm, 'off');
    var ext = child(xfrm, 'ext');
    var chOff = child(xfrm, 'chOff');
    var chExt = child(xfrm, 'chExt');
    return {
      x: emuToPx(attr(off, 'x', 0)),
      y: emuToPx(attr(off, 'y', 0)),
      w: emuToPx(attr(ext, 'cx', 0)),
      h: emuToPx(attr(ext, 'cy', 0)),
      rot: emu(attr(xfrm, 'rot', 0)) / 60000,
      flipH: attr(xfrm, 'flipH') === '1',
      flipV: attr(xfrm, 'flipV') === '1',
      chOff: chOff ? { x: emuToPx(attr(chOff, 'x', 0)), y: emuToPx(attr(chOff, 'y', 0)) } : null,
      chExt: chExt ? { w: emuToPx(attr(chExt, 'cx', 0)), h: emuToPx(attr(chExt, 'cy', 0)) } : null
    };
  }

  function parseTextBody(txBody, themeColors, themeFonts) {
    if (!txBody) return null;
    var bodyPr = child(txBody, 'bodyPr');
    var paragraphs = [];
    var ps = children(txBody, 'p');
    for (var i = 0; i < ps.length; i++) {
      var p = ps[i];
      var pPr = child(p, 'pPr');
      var defRPr = pPr && child(pPr, 'defRPr');
      var endRPr = child(p, 'endParaRPr');
      var align = attr(pPr, 'algn', 'r');
      var alignMap = { l: 'left', r: 'right', ctr: 'center', just: 'justify', dist: 'justify' };
      var baseFont = pickTypefaceFromRPr(defRPr || endRPr, themeFonts);
      var baseSize = defRPr ? emu(attr(defRPr, 'sz', '1800')) / 100 : 18;
      var baseColor = parseColor(defRPr, themeColors) || '#000000';
      var runs = [];
      for (var j = 0; j < p.children.length; j++) {
        var node = p.children[j];
        if (node.localName === 'r') {
          var rPr = child(node, 'rPr');
          var t = child(node, 't');
          var text = textContentOf(t);
          var size = rPr && attr(rPr, 'sz') != null ? emu(attr(rPr, 'sz')) / 100 : baseSize;
          var bold = rPr && attr(rPr, 'b') === '1';
          var italic = rPr && attr(rPr, 'i') === '1';
          var underline = rPr && attr(rPr, 'u') && attr(rPr, 'u') !== 'none';
          var color = parseColor(rPr, themeColors) || baseColor || '#000000';
          var font = rPr ? pickTypefaceFromRPr(rPr, themeFonts) : baseFont;
          // If rPr has no typeface children, keep paragraph default
          if (rPr && !child(rPr, 'cs') && !child(rPr, 'latin') && !child(rPr, 'ea')) font = baseFont;
          runs.push({ text: text, size: size, bold: bold, italic: italic, underline: underline, color: color, font: font || DEFAULT_FONT });
        } else if (node.localName === 'br') {
          runs.push({ text: '\n', break: true });
        } else if (node.localName === 'fld') {
          var ft = child(node, 't');
          var fPr = child(node, 'rPr');
          runs.push({
            text: textContentOf(ft) || '',
            size: fPr && attr(fPr, 'sz') != null ? emu(attr(fPr, 'sz')) / 100 : baseSize,
            color: parseColor(fPr, themeColors) || baseColor || '#000000',
            font: fPr ? pickTypefaceFromRPr(fPr, themeFonts) : baseFont
          });
        }
      }
      if (!runs.length) runs.push({ text: '', size: baseSize, color: baseColor, font: baseFont });
      var bullet = false;
      if (pPr && (child(pPr, 'buChar') || child(pPr, 'buAutoNum') || child(pPr, 'buFont'))) bullet = true;
      if (pPr && child(pPr, 'buNone')) bullet = false;
      paragraphs.push({
        align: alignMap[align] || 'right',
        level: emu(attr(pPr, 'lvl', 0)),
        bullet: bullet,
        runs: runs
      });
    }
    var anchor = attr(bodyPr, 'anchor', 't');
    var anchorMap = { t: 'flex-start', ctr: 'center', b: 'flex-end' };
    return {
      paragraphs: paragraphs,
      valign: anchorMap[anchor] || 'flex-start',
      autoFit: bodyPr && !!child(bodyPr, 'normAutofit'),
      lIns: bodyPr ? emuToPx(attr(bodyPr, 'lIns', 91440)) : 10,
      rIns: bodyPr ? emuToPx(attr(bodyPr, 'rIns', 91440)) : 10,
      tIns: bodyPr ? emuToPx(attr(bodyPr, 'tIns', 45720)) : 5,
      bIns: bodyPr ? emuToPx(attr(bodyPr, 'bIns', 45720)) : 5
    };
  }

  function parseFill(spPr, themeColors) {
    if (!spPr) return { type: 'none' };
    if (child(spPr, 'noFill')) return { type: 'none' };
    var solid = parseColor(spPr, themeColors);
    if (solid) return { type: 'solid', color: solid };
    var grad = child(spPr, 'gradFill');
    if (grad) {
      var stops = [];
      var gsLst = child(grad, 'gsLst');
      if (gsLst) {
        var gs = children(gsLst, 'gs');
        for (var i = 0; i < gs.length; i++) {
          var pos = emu(attr(gs[i], 'pos', 0)) / 1000;
          var col = parseColor(gs[i], themeColors) || '#FFFFFF';
          stops.push({ pos: pos, color: col });
        }
      }
      var lin = child(grad, 'lin');
      var angle = lin ? emu(attr(lin, 'ang', 0)) / 60000 : 90;
      return { type: 'gradient', stops: stops, angle: angle };
    }
    return { type: 'none' };
  }

  function parseLine(spPr, themeColors) {
    if (!spPr) return null;
    var ln = child(spPr, 'ln');
    if (!ln || child(ln, 'noFill')) return null;
    var color = parseColor(ln, themeColors) || '#000000';
    var w = emuToPx(attr(ln, 'w', 12700));
    return { color: color, width: Math.max(1, w) };
  }

  function shapeGeom(spPr) {
    if (!spPr) return 'rect';
    var prst = child(spPr, 'prstGeom');
    if (!prst) return 'rect';
    return attr(prst, 'prst', 'rect');
  }

  function radiusForGeom(geom, w, h) {
    if (geom === 'ellipse' || geom === 'circle') return '50%';
    if (geom === 'roundRect') return Math.min(w, h) * 0.1 + 'px';
    return '0';
  }

  function findVideoRel(nvPr, rels) {
    if (!nvPr) return null;
    // p:nvPr > a:videoFile / p:extLst
    for (var i = 0; i < nvPr.children.length; i++) {
      var n = nvPr.children[i];
      if (n.localName === 'videoFile' || n.localName === 'audioFile') {
        var rid = n.getAttributeNS(NS.r, 'link') || n.getAttribute('r:link') || attr(n, 'link');
        // also try r:embed style
        if (!rid) {
          for (var a = 0; a < n.attributes.length; a++) {
            if (/link|embed/i.test(n.attributes[a].localName)) rid = n.attributes[a].value;
          }
        }
        if (rid && rels[rid]) return { rid: rid, kind: n.localName === 'audioFile' ? 'audio' : 'video' };
      }
    }
    // extLst > p14:media / as:videoFile
    var extLst = child(nvPr, 'extLst');
    if (extLst) {
      var xml = extLst.innerHTML || '';
      var m = xml.match(/r:(?:embed|link)="(rId\d+)"/i) || xml.match(/embed="(rId\d+)"/i);
      if (m && rels[m[1]]) return { rid: m[1], kind: 'video' };
    }
    return null;
  }

  function findMediaFromPic(pic, rels) {
    var blip = deep(pic, 'blipFill/blip');
    if (!blip) return null;
    var embed = blip.getAttributeNS(NS.r, 'embed') || blip.getAttribute('r:embed');
    var link = blip.getAttributeNS(NS.r, 'link') || blip.getAttribute('r:link');
    var rid = embed || link;
    if (rid && rels[rid]) return rid;
    return null;
  }

  function parseShapeTree(spTree, rels, slidePath, themeColors, themeFonts, mediaIndex, groupOffset) {
    var elements = [];
    if (!spTree) return elements;
    groupOffset = groupOffset || { x: 0, y: 0 };

    function pushEl(el) {
      if (!el) return;
      el.x += groupOffset.x;
      el.y += groupOffset.y;
      elements.push(el);
    }

    for (var i = 0; i < spTree.children.length; i++) {
      var node = spTree.children[i];
      var name = node.localName;

      if (name === 'nvGrpSpPr' || name === 'grpSpPr') continue;

      if (name === 'sp' || name === 'cxnSp') {
        var nvSpPr = child(node, 'nvSpPr') || child(node, 'nvCxnSpPr');
        var cNvPr = nvSpPr && child(nvSpPr, 'cNvPr');
        var nvPr = nvSpPr && child(nvSpPr, 'nvPr');
        var spPr = child(node, 'spPr');
        var xfrm = spPr && child(spPr, 'xfrm');
        var box = parseXfrm(xfrm);
        if (!box) continue;
        var txBody = child(node, 'txBody');
        var text = parseTextBody(txBody, themeColors, themeFonts);
        var fill = parseFill(spPr, themeColors);
        var line = parseLine(spPr, themeColors);
        var geom = shapeGeom(spPr);
        var videoInfo = findVideoRel(nvPr, rels);

        if (videoInfo) {
          var vRel = rels[videoInfo.rid];
          var vRes = resolveMediaPath(slidePath, vRel.target);
          var vKey = vRes && vRes.path ? mediaIndex[vRes.path] : null;
          pushEl({
            type: videoInfo.kind || 'video',
            name: attr(cNvPr, 'name', ''),
            x: box.x, y: box.y, w: box.w, h: box.h, rot: box.rot,
            media: vKey,
            external: vRes && vRes.external,
            poster: null
          });
        } else {
          pushEl({
            type: 'shape',
            name: attr(cNvPr, 'name', ''),
            x: box.x, y: box.y, w: box.w, h: box.h, rot: box.rot,
            flipH: box.flipH, flipV: box.flipV,
            geom: geom,
            radius: radiusForGeom(geom, box.w, box.h),
            fill: fill,
            line: line,
            text: text
          });
        }
      } else if (name === 'pic') {
        var nvPicPr = child(node, 'nvPicPr');
        var cNvPr2 = nvPicPr && child(nvPicPr, 'cNvPr');
        var nvPr2 = nvPicPr && child(nvPicPr, 'nvPr');
        var spPr2 = child(node, 'spPr');
        var box2 = parseXfrm(spPr2 && child(spPr2, 'xfrm'));
        if (!box2) continue;
        var videoInfo2 = findVideoRel(nvPr2, rels);
        var blipRid = findMediaFromPic(node, rels);
        var posterKey = null;
        if (blipRid && rels[blipRid]) {
          var pRes = resolveMediaPath(slidePath, rels[blipRid].target);
          if (pRes && pRes.path) posterKey = mediaIndex[pRes.path];
        }
        if (videoInfo2) {
          var vRel2 = rels[videoInfo2.rid];
          var vRes2 = resolveMediaPath(slidePath, vRel2.target);
          pushEl({
            type: videoInfo2.kind || 'video',
            name: attr(cNvPr2, 'name', ''),
            x: box2.x, y: box2.y, w: box2.w, h: box2.h, rot: box2.rot,
            media: vRes2 && vRes2.path ? mediaIndex[vRes2.path] : null,
            external: vRes2 && vRes2.external,
            poster: posterKey
          });
        } else {
          pushEl({
            type: 'image',
            name: attr(cNvPr2, 'name', ''),
            x: box2.x, y: box2.y, w: box2.w, h: box2.h, rot: box2.rot,
            media: posterKey,
            external: null
          });
        }
      } else if (name === 'graphicFrame') {
        var xfrmGf = deep(node, 'xfrm') || (child(node, 'xfrm'));
        // graphicFrame xfrm is direct child sometimes under p:xfrm
        var gfXfrm = null;
        for (var g = 0; g < node.children.length; g++) {
          if (node.children[g].localName === 'xfrm') gfXfrm = node.children[g];
        }
        var box3 = parseXfrm(gfXfrm);
        if (!box3) continue;
        // Try to extract table as simple HTML table text
        var graphic = child(node, 'graphic');
        var graphicData = graphic && child(graphic, 'graphicData');
        var table = graphicData && (child(graphicData, 'tbl') || null);
        if (!table && graphicData) {
          for (var t = 0; t < graphicData.children.length; t++) {
            if (graphicData.children[t].localName === 'tbl') table = graphicData.children[t];
          }
        }
        if (table) {
          pushEl({
            type: 'table',
            x: box3.x, y: box3.y, w: box3.w, h: box3.h,
            rows: parseTable(table, themeColors, themeFonts)
          });
        } else {
          pushEl({
            type: 'shape',
            x: box3.x, y: box3.y, w: box3.w, h: box3.h,
            geom: 'rect',
            fill: { type: 'solid', color: 'rgba(0,0,0,0.04)' },
            line: { color: '#ccc', width: 1 },
            text: {
              paragraphs: [{ align: 'center', level: 0, bullet: false, runs: [{ text: '[תרשים / אובייקט]', size: 14, color: '#666' }] }],
              valign: 'center', lIns: 8, rIns: 8, tIns: 8, bIns: 8
            }
          });
        }
      } else if (name === 'grpSp') {
        var grpSpPr = child(node, 'grpSpPr');
        var gXfrm = grpSpPr && child(grpSpPr, 'xfrm');
        var gBox = parseXfrm(gXfrm);
        var nested = parseShapeTree(node, rels, slidePath, themeColors, themeFonts, mediaIndex, {
          x: groupOffset.x + (gBox ? gBox.x - (gBox.chOff ? gBox.chOff.x : 0) : 0),
          y: groupOffset.y + (gBox ? gBox.y - (gBox.chOff ? gBox.chOff.y : 0) : 0)
        });
        for (var n = 0; n < nested.length; n++) elements.push(nested[n]);
      }
    }
    return elements;
  }

  function parseTable(tbl, themeColors, themeFonts) {
    var rows = [];
    var trs = children(tbl, 'tr');
    for (var i = 0; i < trs.length; i++) {
      var cells = [];
      var tcs = children(trs[i], 'tc');
      for (var j = 0; j < tcs.length; j++) {
        var txBody = child(tcs[j], 'txBody');
        var text = parseTextBody(txBody, themeColors, themeFonts);
        var plain = '';
        if (text) {
          plain = text.paragraphs.map(function (p) {
            return p.runs.map(function (r) { return r.text; }).join('');
          }).join('\n');
        }
        cells.push({ text: plain, body: text });
      }
      rows.push(cells);
    }
    return rows;
  }

  function parseSlideBg(cSld, themeColors) {
    var bg = child(cSld, 'bg');
    if (!bg) return { type: 'solid', color: '#FFFFFF' };
    var bgPr = child(bg, 'bgPr');
    if (bgPr) {
      var fill = parseFill(bgPr, themeColors);
      if (fill.type !== 'none') return fill;
    }
    var bgRef = child(bg, 'bgRef');
    if (bgRef) {
      var c = parseColor(bgRef, themeColors);
      if (c) return { type: 'solid', color: c };
    }
    return { type: 'solid', color: '#FFFFFF' };
  }

  function listSlidePaths(files, presentationDoc) {
    var relPath = 'ppt/_rels/presentation.xml.rels';
    var relBytes = files[relPath];
    var rels = parseRels(relBytes ? parseXml(relBytes) : null);
    var sldIdLst = presentationDoc.getElementsByTagNameNS(NS.p, 'sldIdLst')[0]
      || presentationDoc.querySelector('sldIdLst');
    var paths = [];
    if (!sldIdLst) {
      // fallback: any ppt/slides/slide*.xml sorted
      Object.keys(files).filter(function (k) {
        return /^ppt\/slides\/slide\d+\.xml$/i.test(k);
      }).sort(function (a, b) {
        return parseInt(a.match(/\d+/)[0], 10) - parseInt(b.match(/\d+/)[0], 10);
      }).forEach(function (p) { paths.push(p); });
      return paths;
    }
    var ids = sldIdLst.getElementsByTagNameNS(NS.p, 'sldId');
    if (!ids.length) ids = sldIdLst.getElementsByTagName('sldId');
    for (var i = 0; i < ids.length; i++) {
      var rid = ids[i].getAttributeNS(NS.r, 'id') || ids[i].getAttribute('r:id');
      if (rid && rels[rid]) {
        var t = rels[rid].target.replace(/^\//, '');
        var path = t.indexOf('ppt/') === 0 ? t : 'ppt/' + t.replace(/^\.\.\//, '');
        // presentation rels targets are like "slides/slide1.xml"
        if (t.indexOf('slides/') === 0) path = 'ppt/' + t;
        else if (t.indexOf('../') === 0) path = resolveMediaPath('ppt/presentation.xml', t).path;
        else if (t.indexOf('ppt/') !== 0) path = 'ppt/' + t;
        paths.push(path);
      }
    }
    return paths;
  }

  function buildMediaIndex(files) {
    var index = Object.create(null);
    var list = [];
    Object.keys(files).forEach(function (path) {
      if (!/^ppt\/media\//i.test(path)) return;
      var bytes = files[path];
      var mime = PptxZip.mimeFromName(path);
      var id = 'm' + list.length;
      var url = PptxZip.toBlobUrl(bytes, mime);
      var entry = {
        id: id,
        path: path,
        name: path.split('/').pop(),
        mime: mime,
        bytes: bytes,
        url: url,
        isVideo: /^video\//.test(mime),
        isAudio: /^audio\//.test(mime),
        isImage: /^image\//.test(mime)
      };
      list.push(entry);
      index[path] = id;
      // also index without ppt/ prefix variants
      index[path.replace(/^ppt\//, '')] = id;
    });
    return { index: index, list: list };
  }

  /**
   * @param {File|ArrayBuffer} input
   * @param {{onProgress?: function}} opts
   */
  async function convertPptx(input, opts) {
    opts = opts || {};
    var progress = opts.onProgress || function () {};
    progress(0.05, 'קורא את קובץ ה-PowerPoint...');

    var buffer = input instanceof ArrayBuffer ? input : await input.arrayBuffer();
    progress(0.15, 'פורס את המצגת...');
    var files = await PptxZip.unzip(buffer);

    var presBytes = files['ppt/presentation.xml'];
    if (!presBytes) throw new Error('זה לא נראה כמו קובץ PowerPoint תקין (חסר presentation.xml)');

    var presDoc = parseXml(presBytes);
    var sldSz = presDoc.getElementsByTagNameNS(NS.p, 'sldSz')[0] || presDoc.querySelector('sldSz');
    var width = sldSz ? emuToPx(attr(sldSz, 'cx', 12192000)) : 1280;
    var height = sldSz ? emuToPx(attr(sldSz, 'cy', 6858000)) : 720;

    var themeBytes = files['ppt/theme/theme1.xml'];
    var themeDoc = themeBytes ? parseXml(themeBytes) : null;
    var themeColors = parseThemeColors(themeDoc);
    var themeFonts = parseThemeFonts(themeDoc);

    progress(0.3, 'מחלץ מדיה (תמונות וסרטונים)...');
    var media = buildMediaIndex(files);

    var slidePaths = listSlidePaths(files, presDoc);
    if (!slidePaths.length) throw new Error('לא נמצאו שקפים במצגת');

    var slides = [];
    for (var i = 0; i < slidePaths.length; i++) {
      progress(0.3 + 0.6 * ((i + 1) / slidePaths.length), 'מעבד שקף ' + (i + 1) + ' מתוך ' + slidePaths.length + '...');
      var path = slidePaths[i];
      var slideBytes = files[path];
      if (!slideBytes) continue;
      var slideDoc = parseXml(slideBytes);
      var relPath = path.replace(/slides\/([^/]+)$/, 'slides/_rels/$1.rels');
      var relBytes = files[relPath];
      var rels = parseRels(relBytes ? parseXml(relBytes) : null);

      // Also map video relationships that point into media
      Object.keys(rels).forEach(function (rid) {
        var t = rels[rid].target;
        var resolved = resolveMediaPath(path, t);
        if (resolved && resolved.path && files[resolved.path] && !media.index[resolved.path]) {
          // media outside ppt/media (rare) — register
          var bytes = files[resolved.path];
          var mime = PptxZip.mimeFromName(resolved.path);
          var id = 'm' + media.list.length;
          media.list.push({
            id: id, path: resolved.path, name: resolved.path.split('/').pop(),
            mime: mime, bytes: bytes, url: PptxZip.toBlobUrl(bytes, mime),
            isVideo: /^video\//.test(mime), isAudio: /^audio\//.test(mime), isImage: /^image\//.test(mime)
          });
          media.index[resolved.path] = id;
        }
      });

      var cSld = slideDoc.getElementsByTagNameNS(NS.p, 'cSld')[0] || slideDoc.querySelector('cSld');
      var bg = parseSlideBg(cSld, themeColors);
      var spTree = cSld && (child(cSld, 'spTree'));
      var elements = parseShapeTree(spTree, rels, path, themeColors, themeFonts, media.index, { x: 0, y: 0 });

      slides.push({
        index: i,
        background: bg,
        elements: elements
      });
    }

    progress(1, 'מוכן');
    return {
      title: (opts.fileName || 'מצגת').replace(/\.pptx$/i, ''),
      width: width,
      height: height,
      slides: slides,
      media: media.list,
      themeFonts: themeFonts,
      defaultFont: DEFAULT_FONT,
      createdAt: new Date().toISOString()
    };
  }

  function esc(s) {
    return String(s == null ? '' : s)
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;');
  }

  function fillCss(fill) {
    if (!fill || fill.type === 'none') return 'transparent';
    if (fill.type === 'solid') return fill.color;
    if (fill.type === 'gradient' && fill.stops && fill.stops.length) {
      var stops = fill.stops.map(function (s) { return s.color + ' ' + s.pos + '%'; }).join(', ');
      return 'linear-gradient(' + (fill.angle || 90) + 'deg, ' + stops + ')';
    }
    return '#fff';
  }

  function renderTextHtml(text) {
    if (!text || !text.paragraphs) return '';
    return text.paragraphs.map(function (p) {
      var style = 'text-align:' + p.align + ';margin:0 0 0.25em;';
      if (p.level) style += 'padding-inline-start:' + (p.level * 1.2) + 'em;';
      var inner = p.runs.map(function (r) {
        if (r.break) return '<br>';
        var rs = 'font-size:' + r.size + 'pt;color:' + r.color + ';';
        if (r.bold) rs += 'font-weight:700;';
        if (r.italic) rs += 'font-style:italic;';
        if (r.underline) rs += 'text-decoration:underline;';
        rs += 'font-family:' + cssFontFamily(r.font || DEFAULT_FONT) + ';';
        return '<span style="' + rs + '">' + esc(r.text).replace(/\n/g, '<br>') + '</span>';
      }).join('');
      if (p.bullet && inner.trim()) inner = '<span style="margin-inline-end:.45em">•</span>' + inner;
      return '<p style="' + style + '">' + (inner || '&nbsp;') + '</p>';
    }).join('');
  }

  function renderElement(el, mediaMap, mediaPrefix) {
    mediaPrefix = mediaPrefix || '';
    var style = [
      'position:absolute',
      'left:' + el.x + 'px',
      'top:' + el.y + 'px',
      'width:' + el.w + 'px',
      'height:' + el.h + 'px',
      'box-sizing:border-box',
      'overflow:hidden'
    ];
    if (el.rot) style.push('transform:rotate(' + el.rot + 'deg)');
    if (el.flipH || el.flipV) {
      style.push('transform:' + (el.rot ? 'rotate(' + el.rot + 'deg) ' : '') + 'scale(' + (el.flipH ? -1 : 1) + ',' + (el.flipV ? -1 : 1) + ')');
    }

    if (el.type === 'image') {
      var img = el.media && mediaMap[el.media];
      var src = '';
      if (img) {
        if (mediaPrefix) src = mediaPrefix + img.fileName;
        else src = img.dataUrl || img.url || '';
      }
      return '<div class="el image" style="' + style.join(';') + '">' +
        (src ? '<img src="' + esc(src) + '" alt="' + esc(el.name || '') + '" style="width:100%;height:100%;object-fit:fill;display:block">' : '') +
        '</div>';
    }

    if (el.type === 'video' || el.type === 'audio') {
      var med = el.media && mediaMap[el.media];
      var msrc = el.external || '';
      if (med) {
        if (mediaPrefix) msrc = mediaPrefix + med.fileName;
        else msrc = med.dataUrl || med.url || msrc;
      }
      var poster = '';
      if (el.poster && mediaMap[el.poster]) {
        var p = mediaMap[el.poster];
        poster = mediaPrefix ? (mediaPrefix + p.fileName) : (p.dataUrl || p.url || '');
      }
      if (el.type === 'audio') {
        return '<div class="el audio" style="' + style.join(';') + 'display:flex;align-items:center;justify-content:center;background:rgba(0,0,0,.06);border-radius:12px">' +
          (msrc ? '<audio controls src="' + esc(msrc) + '" style="width:90%"></audio>' : '<span>אודיו חסר</span>') +
          '</div>';
      }
      return '<div class="el video" style="' + style.join(';') + 'background:#000">' +
        (msrc
          ? '<video controls' + (poster ? ' poster="' + esc(poster) + '"' : '') + ' src="' + esc(msrc) + '" style="width:100%;height:100%;object-fit:contain;display:block"></video>'
          : '<div style="color:#fff;display:flex;height:100%;align-items:center;justify-content:center">סרטון לא זמין</div>') +
        '</div>';
    }

    if (el.type === 'table') {
      var rows = (el.rows || []).map(function (row) {
        return '<tr>' + row.map(function (cell) {
          return '<td style="border:1px solid #ccc;padding:6px 8px;vertical-align:top;font-size:14px">' +
            (cell.body ? renderTextHtml(cell.body) : esc(cell.text || '')) + '</td>';
        }).join('') + '</tr>';
      }).join('');
      return '<div class="el table" style="' + style.join(';') + '">' +
        '<table style="width:100%;height:100%;border-collapse:collapse;table-layout:fixed;background:#fff">' + rows + '</table></div>';
    }

    // shape
    var bg = fillCss(el.fill);
    style.push('background:' + bg);
    if (el.radius) style.push('border-radius:' + el.radius);
    if (el.line) style.push('border:' + el.line.width + 'px solid ' + el.line.color);
    if (el.geom === 'ellipse' || el.geom === 'circle') style.push('border-radius:50%');
    var textWrap = '';
    if (el.text) {
      var pad = 'padding:' + (el.text.tIns || 4) + 'px ' + (el.text.rIns || 8) + 'px ' + (el.text.bIns || 4) + 'px ' + (el.text.lIns || 8) + 'px';
      textWrap = '<div style="width:100%;height:100%;display:flex;flex-direction:column;justify-content:' +
        (el.text.valign || 'flex-start') + ';' + pad + ';box-sizing:border-box">' +
        renderTextHtml(el.text) + '</div>';
    }
    return '<div class="el shape" style="' + style.join(';') + '">' + textWrap + '</div>';
  }

  function renderSlideHtml(slide, mediaMap, mediaPrefix, width, height) {
    var bg = fillCss(slide.background);
    var els = (slide.elements || []).map(function (el) {
      return renderElement(el, mediaMap, mediaPrefix);
    }).join('');
    return '<section class="slide" data-slide="' + slide.index + '" style="position:relative;width:' + width +
      'px;height:' + height + 'px;background:' + bg + ';overflow:hidden;flex-shrink:0">' + els + '</section>';
  }

  function buildMediaMap(mediaList, mode) {
    // mode: 'blob' | 'data' | 'file'
    var map = Object.create(null);
    for (var i = 0; i < mediaList.length; i++) {
      var m = mediaList[i];
      var ext = (m.name && m.name.indexOf('.') >= 0) ? m.name.split('.').pop() : 'bin';
      var fileName = m.id + '.' + ext;
      var entry = { fileName: fileName, mime: m.mime, url: m.url };
      if (mode === 'data' && m.bytes) {
        entry.dataUrl = 'data:' + m.mime + ';base64,' + PptxZip.bytesToBase64(m.bytes);
      }
      map[m.id] = entry;
    }
    return map;
  }

  function playerShell(title, width, height, slidesHtml, opts) {
    opts = opts || {};
    var dir = opts.dir || 'rtl';
    return '<!DOCTYPE html>\n<html lang="he" dir="' + dir + '">\n<head>\n<meta charset="UTF-8">\n' +
      '<meta name="viewport" content="width=device-width, initial-scale=1">\n' +
      '<title>' + esc(title) + '</title>\n<style>\n' +
      '*{box-sizing:border-box}html,body{margin:0;height:100%;background:#111;color:#fff;font-family:' + FONT_STACK + ';overflow:hidden}\n' +
      '.stage-wrap{position:fixed;inset:0;display:flex;align-items:center;justify-content:center;background:#0d0d10}\n' +
      '.stage{position:relative;transform-origin:center center;box-shadow:0 20px 60px rgba(0,0,0,.45)}\n' +
      '.slides{position:relative;width:' + width + 'px;height:' + height + 'px;font-family:' + FONT_STACK + '}\n' +
      '.slide{position:absolute;inset:0;opacity:0;pointer-events:none;transition:opacity .25s ease;font-family:' + FONT_STACK + '}\n' +
      '.slide.active{opacity:1;pointer-events:auto;z-index:1}\n' +
      '.slide .el,.slide span,.slide p{font-family:inherit}\n' +
      '.bar{position:fixed;left:0;right:0;bottom:0;display:flex;gap:10px;align-items:center;justify-content:center;padding:14px 18px;background:linear-gradient(transparent,rgba(0,0,0,.75));z-index:5}\n' +
      '.bar button{appearance:none;border:0;background:#f4f4f2;color:#111;font:inherit;font-weight:700;padding:10px 16px;border-radius:999px;cursor:pointer}\n' +
      '.bar button:hover{background:#fff}\n' +
      '.bar .count{min-width:72px;text-align:center;font-variant-numeric:tabular-nums;opacity:.9}\n' +
      '.hint{position:fixed;top:14px;inset-inline-end:14px;font-size:13px;opacity:.55;z-index:5}\n' +
      '</style>\n</head>\n<body>\n' +
      '<div class="hint">חצים / רווח לניווט · F למסך מלא · Esc ליציאה</div>\n' +
      '<div class="stage-wrap"><div class="stage" id="stage"><div class="slides" id="slides">' + slidesHtml + '</div></div></div>\n' +
      '<div class="bar">\n' +
      '<button type="button" id="prev" aria-label="הקודם">הקודם</button>\n' +
      '<span class="count" id="count">1 / 1</span>\n' +
      '<button type="button" id="next" aria-label="הבא">הבא</button>\n' +
      '<button type="button" id="fs" aria-label="מסך מלא">מסך מלא</button>\n' +
      '</div>\n<script>\n' +
      '(function(){\n' +
      'var slides=[].slice.call(document.querySelectorAll(".slide"));\n' +
      'var i=0,W=' + width + ',H=' + height + ';\n' +
      'function fit(){var sw=window.innerWidth,sh=window.innerHeight-64;var s=Math.min(sw/W,sh/H)*0.96;var st=document.getElementById("stage");st.style.transform="scale("+s+")";}\n' +
      'function show(n){i=(n+slides.length)%slides.length;slides.forEach(function(s,idx){s.classList.toggle("active",idx===i);var vids=s.querySelectorAll("video,audio");vids.forEach(function(v){if(idx!==i){try{v.pause()}catch(e){}}});});document.getElementById("count").textContent=(i+1)+" / "+slides.length;}\n' +
      'document.getElementById("prev").onclick=function(){show(i-1)};\n' +
      'document.getElementById("next").onclick=function(){show(i+1)};\n' +
      'document.getElementById("fs").onclick=function(){var el=document.documentElement;if(!document.fullscreenElement)el.requestFullscreen&&el.requestFullscreen();else document.exitFullscreen&&document.exitFullscreen();};\n' +
      'document.addEventListener("keydown",function(e){if(e.key==="ArrowLeft"||e.key==="ArrowRight"||e.key===" "||e.key==="PageDown"||e.key==="PageUp"){e.preventDefault();if(e.key==="ArrowRight"||e.key==="ArrowLeft"){var rtl=document.dir==="rtl";if((e.key==="ArrowLeft"&&rtl)||(e.key==="ArrowRight"&&!rtl)||e.key==="PageUp")show(i-1);else show(i+1);}else if(e.key===" "||e.key==="PageDown")show(i+1);}if(e.key==="f"||e.key==="F")document.getElementById("fs").click();if(e.key==="Home")show(0);if(e.key==="End")show(slides.length-1);});\n' +
      'window.addEventListener("resize",fit);show(0);fit();\n' +
      '})();\n</script>\n</body>\n</html>';
  }

  /**
   * Build a self-contained HTML string (media as data URLs — good for small decks).
   */
  function toStandaloneHtml(deck) {
    var mediaMap = buildMediaMap(deck.media, 'data');
    var slidesHtml = deck.slides.map(function (s) {
      return renderSlideHtml(s, mediaMap, '', deck.width, deck.height);
    }).join('');
    // In standalone, slides are siblings; player expects absolute stacking — rewrite class usage
    // renderSlideHtml already creates sections; playerShell CSS stacks them.
    return playerShell(deck.title, deck.width, deck.height, slidesHtml, { dir: 'rtl' });
  }

  /**
   * Build a ZIP: index.html + media/*
   */
  async function toHtmlPackage(deck) {
    var mediaMap = buildMediaMap(deck.media, 'file');
    var slidesHtml = deck.slides.map(function (s) {
      return renderSlideHtml(s, mediaMap, 'media/', deck.width, deck.height);
    }).join('');
    var html = playerShell(deck.title, deck.width, deck.height, slidesHtml, { dir: 'rtl' });
    var entries = { 'index.html': html };
    for (var i = 0; i < deck.media.length; i++) {
      var m = deck.media[i];
      var ext = (m.name && m.name.indexOf('.') >= 0) ? m.name.split('.').pop() : 'bin';
      entries['media/' + m.id + '.' + ext] = m.bytes;
    }
    return PptxZip.zip(entries);
  }

  function revokeDeck(deck) {
    if (!deck || !deck.media) return;
    deck.media.forEach(function (m) {
      if (m.url) try { URL.revokeObjectURL(m.url); } catch (e) {}
    });
  }

  global.PptxConvert = {
    convert: convertPptx,
    toStandaloneHtml: toStandaloneHtml,
    toHtmlPackage: toHtmlPackage,
    renderSlideHtml: renderSlideHtml,
    buildMediaMap: buildMediaMap,
    renderElement: renderElement,
    fillCss: fillCss,
    revoke: revokeDeck
  };
})(window);
