(function () {
  'use strict';

  var STORAGE_KEY = 'pg.library.v1';
  var MAX_LIBRARY = 12;
  var currentDeck = null;
  var currentIndex = 0;
  var objectUrls = [];

  var els = {
    drop: document.getElementById('drop'),
    file: document.getElementById('file'),
    progress: document.getElementById('progress'),
    progressBar: document.getElementById('progress-bar'),
    progressText: document.getElementById('progress-text'),
    progressPct: document.getElementById('progress-pct'),
    error: document.getElementById('error'),
    workspace: document.getElementById('workspace'),
    uploadPanel: document.getElementById('upload-panel'),
    deckTitle: document.getElementById('deck-title'),
    deckMeta: document.getElementById('deck-meta'),
    thumbs: document.getElementById('thumbs'),
    stage: document.getElementById('stage'),
    count: document.getElementById('count'),
    libList: document.getElementById('lib-list'),
    libEmpty: document.getElementById('lib-empty')
  };

  function showError(msg) {
    els.error.textContent = msg || 'שגיאה לא ידועה';
    els.error.classList.add('visible');
  }

  function clearError() {
    els.error.textContent = '';
    els.error.classList.remove('visible');
  }

  function setProgress(p, text) {
    els.progress.classList.add('visible');
    els.progressBar.style.width = Math.round(p * 100) + '%';
    els.progressPct.textContent = Math.round(p * 100) + '%';
    if (text) els.progressText.textContent = text;
  }

  function hideProgress() {
    els.progress.classList.remove('visible');
  }

  function revokeAll() {
    objectUrls.forEach(function (u) {
      try { URL.revokeObjectURL(u); } catch (e) {}
    });
    objectUrls = [];
    if (currentDeck) PptxConvert.revoke(currentDeck);
  }

  function fitStage() {
    if (!currentDeck || !els.stage) return;
    var frame = els.stage.parentElement;
    if (!frame) return;
    var pad = 24;
    var sw = frame.clientWidth - pad;
    var sh = frame.clientHeight - pad;
    var s = Math.min(sw / currentDeck.width, sh / currentDeck.height);
    if (!isFinite(s) || s <= 0) s = 0.4;
    els.stage.style.transform = 'scale(' + s + ')';
    els.stage.style.width = currentDeck.width + 'px';
    els.stage.style.height = currentDeck.height + 'px';
  }

  function goTo(index) {
    if (!currentDeck) return;
    var n = currentDeck.slides.length;
    currentIndex = ((index % n) + n) % n;
    var layers = els.stage.querySelectorAll('.slide-layer');
    layers.forEach(function (layer, idx) {
      var on = idx === currentIndex;
      layer.classList.toggle('active', on);
      if (!on) {
        layer.querySelectorAll('video, audio').forEach(function (m) {
          try { m.pause(); } catch (e) {}
        });
      }
    });
    els.thumbs.querySelectorAll('.thumb').forEach(function (t, idx) {
      t.classList.toggle('active', idx === currentIndex);
    });
    els.count.textContent = (currentIndex + 1) + ' / ' + n;
  }

  function renderDeck(deck) {
    currentDeck = deck;
    currentIndex = 0;
    els.uploadPanel.classList.add('hidden');
    els.workspace.classList.add('visible');
    els.deckTitle.textContent = deck.title || 'מצגת';
    var mediaCount = deck.media.length;
    var videoCount = deck.media.filter(function (m) { return m.isVideo; }).length;
    var imgCount = deck.media.filter(function (m) { return m.isImage; }).length;
    els.deckMeta.textContent =
      deck.slides.length + ' שקפים · ' +
      imgCount + ' תמונות · ' +
      videoCount + ' סרטונים · ' +
      Math.round(deck.width) + '×' + Math.round(deck.height);

    var mediaMap = PptxConvert.buildMediaMap(deck.media, 'blob');
    // Prefer live blob URLs from deck.media
    deck.media.forEach(function (m) {
      if (mediaMap[m.id]) mediaMap[m.id].url = m.url;
    });

    els.stage.innerHTML = '';
    els.thumbs.innerHTML = '';

    deck.slides.forEach(function (slide, idx) {
      var layer = document.createElement('div');
      layer.className = 'slide-layer' + (idx === 0 ? ' active' : '');
      layer.style.width = deck.width + 'px';
      layer.style.height = deck.height + 'px';
      layer.style.position = 'absolute';
      layer.style.inset = '0';
      layer.style.background = PptxConvert.fillCss(slide.background);
      layer.innerHTML = (slide.elements || []).map(function (el) {
        return PptxConvert.renderElement(el, mediaMap, '');
      }).join('');
      els.stage.appendChild(layer);

      var thumb = document.createElement('button');
      thumb.type = 'button';
      thumb.className = 'thumb' + (idx === 0 ? ' active' : '');
      thumb.innerHTML =
        '<div class="thumb-preview" style="background:' + PptxConvert.fillCss(slide.background) + '"></div>' +
        '<span>שקף ' + (idx + 1) + '</span>';
      thumb.addEventListener('click', function () { goTo(idx); });
      els.thumbs.appendChild(thumb);
    });

    goTo(0);
    requestAnimationFrame(fitStage);
  }

  async function handleFile(file) {
    if (!file) return;
    var name = file.name || '';
    if (!/\.pptx$/i.test(name) && file.type !== 'application/vnd.openxmlformats-officedocument.presentationml.presentation') {
      showError('יש להעלות קובץ PowerPoint מסוג PPTX בלבד');
      return;
    }
    clearError();
    revokeAll();
    els.workspace.classList.remove('visible');
    els.uploadPanel.classList.remove('hidden');
    setProgress(0.02, 'מתחיל...');

    try {
      var deck = await PptxConvert.convert(file, {
        fileName: name,
        onProgress: setProgress
      });
      hideProgress();
      renderDeck(deck);
      saveToLibraryMeta(deck, file.name);
    } catch (err) {
      console.error(err);
      hideProgress();
      showError(err && err.message ? err.message : String(err));
    }
  }

  function readLibrary() {
    try {
      var raw = localStorage.getItem(STORAGE_KEY);
      var list = raw ? JSON.parse(raw) : [];
      return Array.isArray(list) ? list : [];
    } catch (e) {
      return [];
    }
  }

  function writeLibrary(list) {
    try {
      localStorage.setItem(STORAGE_KEY, JSON.stringify(list.slice(0, MAX_LIBRARY)));
    } catch (e) {
      // storage full — trim harder
      try {
        localStorage.setItem(STORAGE_KEY, JSON.stringify(list.slice(0, 3)));
      } catch (e2) {}
    }
  }

  function saveToLibraryMeta(deck, fileName) {
    // Store metadata only (not media bytes) — re-upload needed to reopen full deck
    var list = readLibrary().filter(function (x) { return x.fileName !== fileName; });
    list.unshift({
      id: Date.now().toString(36),
      title: deck.title,
      fileName: fileName,
      slides: deck.slides.length,
      images: deck.media.filter(function (m) { return m.isImage; }).length,
      videos: deck.media.filter(function (m) { return m.isVideo; }).length,
      width: Math.round(deck.width),
      height: Math.round(deck.height),
      savedAt: new Date().toISOString()
    });
    writeLibrary(list);
    renderLibrary();
  }

  function renderLibrary() {
    var list = readLibrary();
    els.libList.innerHTML = '';
    if (!list.length) {
      els.libEmpty.classList.remove('hidden');
      return;
    }
    els.libEmpty.classList.add('hidden');
    list.forEach(function (item) {
      var card = document.createElement('div');
      card.className = 'lib-card';
      var when = '';
      try {
        when = new Date(item.savedAt).toLocaleString('he-IL');
      } catch (e) { when = item.savedAt || ''; }
      card.innerHTML =
        '<strong>' + escapeHtml(item.title || item.fileName) + '</strong>' +
        '<div class="meta">' + escapeHtml(item.fileName) + '</div>' +
        '<div class="meta">' + item.slides + ' שקפים · ' + item.images + ' תמונות · ' + item.videos + ' סרטונים</div>' +
        '<div class="meta">' + escapeHtml(when) + '</div>' +
        '<div class="lib-actions">' +
        '<button type="button" class="ghost" data-del="' + escapeHtml(item.id) + '">הסר מהרשימה</button>' +
        '</div>';
      els.libList.appendChild(card);
    });
  }

  function escapeHtml(s) {
    return String(s == null ? '' : s)
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;');
  }

  async function downloadStandalone() {
    if (!currentDeck) return;
    var html = PptxConvert.toStandaloneHtml(currentDeck);
    var blob = new Blob([html], { type: 'text/html;charset=utf-8' });
    downloadBlob(blob, sanitizeName(currentDeck.title) + '.html');
  }

  async function downloadPackage() {
    if (!currentDeck) return;
    var btn = document.getElementById('btn-zip');
    if (btn) { btn.disabled = true; btn.textContent = 'מכין חבילה...'; }
    try {
      var blob = await PptxConvert.toHtmlPackage(currentDeck);
      downloadBlob(blob, sanitizeName(currentDeck.title) + '-html.zip');
    } catch (err) {
      showError(err && err.message ? err.message : String(err));
    } finally {
      if (btn) { btn.disabled = false; btn.textContent = 'הורד חבילת HTML (ZIP)'; }
    }
  }

  function sanitizeName(name) {
    return String(name || 'presentation').replace(/[\\/:*?"<>|]+/g, '_').trim() || 'presentation';
  }

  function downloadBlob(blob, fileName) {
    var url = URL.createObjectURL(blob);
    objectUrls.push(url);
    var a = document.createElement('a');
    a.href = url;
    a.download = fileName;
    document.body.appendChild(a);
    a.click();
    a.remove();
  }

  function resetUpload() {
    revokeAll();
    currentDeck = null;
    els.workspace.classList.remove('visible');
    els.uploadPanel.classList.remove('hidden');
    hideProgress();
    clearError();
    els.file.value = '';
  }

  // Drag & drop
  ['dragenter', 'dragover'].forEach(function (ev) {
    els.drop.addEventListener(ev, function (e) {
      e.preventDefault();
      e.stopPropagation();
      els.drop.classList.add('dragover');
    });
  });
  ['dragleave', 'drop'].forEach(function (ev) {
    els.drop.addEventListener(ev, function (e) {
      e.preventDefault();
      e.stopPropagation();
      els.drop.classList.remove('dragover');
    });
  });
  els.drop.addEventListener('drop', function (e) {
    var file = e.dataTransfer && e.dataTransfer.files && e.dataTransfer.files[0];
    if (file) handleFile(file);
  });
  els.file.addEventListener('change', function () {
    if (els.file.files && els.file.files[0]) handleFile(els.file.files[0]);
  });

  document.getElementById('btn-prev').addEventListener('click', function () { goTo(currentIndex - 1); });
  document.getElementById('btn-next').addEventListener('click', function () { goTo(currentIndex + 1); });
  document.getElementById('btn-fs').addEventListener('click', function () {
    var el = document.getElementById('stage-area');
    if (!document.fullscreenElement) el.requestFullscreen && el.requestFullscreen();
    else document.exitFullscreen && document.exitFullscreen();
  });
  document.getElementById('btn-html').addEventListener('click', downloadStandalone);
  document.getElementById('btn-zip').addEventListener('click', downloadPackage);
  document.getElementById('btn-new').addEventListener('click', resetUpload);

  els.libList.addEventListener('click', function (e) {
    var btn = e.target.closest('[data-del]');
    if (!btn) return;
    var id = btn.getAttribute('data-del');
    writeLibrary(readLibrary().filter(function (x) { return x.id !== id; }));
    renderLibrary();
  });

  document.addEventListener('keydown', function (e) {
    if (!currentDeck || !els.workspace.classList.contains('visible')) return;
    var tag = (e.target && e.target.tagName) || '';
    if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT') return;
    if (e.key === 'ArrowLeft' || e.key === 'PageUp') { e.preventDefault(); goTo(currentIndex - 1); }
    if (e.key === 'ArrowRight' || e.key === 'PageDown' || e.key === ' ') { e.preventDefault(); goTo(currentIndex + 1); }
    if (e.key === 'Home') { e.preventDefault(); goTo(0); }
    if (e.key === 'End') { e.preventDefault(); goTo(currentDeck.slides.length - 1); }
    if (e.key === 'f' || e.key === 'F') document.getElementById('btn-fs').click();
  });

  window.addEventListener('resize', fitStage);
  document.addEventListener('fullscreenchange', fitStage);

  renderLibrary();
})();
