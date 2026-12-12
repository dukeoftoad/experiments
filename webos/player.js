/* Mornye Music - ES5 runtime for webOS TV 4.x / Chromium 53 */
(function () {
  'use strict';
  var $ = function (id) { return document.getElementById(id); };
  var DRIVE = 'https://www.googleapis.com/drive/v3/files';
  var PHONE_HELPER_DEFAULT = 'http://192.168.1.20:8788';
  var DEVICE_CODE = 'https://oauth2.googleapis.com/device/code';
  var TOKEN_URL = 'https://oauth2.googleapis.com/token';
  var DEVICE_GRANT = 'urn:ietf:params:oauth:grant-type:device_code';
  var DRIVE_FILE_SCOPE = 'https://www.googleapis.com/auth/drive.file';
  var AUDIO_MIME = 'audio/mpeg,audio/mp4,audio/aac,audio/flac,audio/wav,audio/x-wav,audio/ogg,audio/opus,audio/webm,audio/x-ms-wma,audio/aiff,audio/x-aiff,audio/alac,audio/amr,audio/3gpp,audio/midi';
  var EXT = /\.(mp3|m4a|m4b|m4p|aac|flac|wav|wave|ogg|oga|opus|weba|webm|wma|aif|aiff|alac|ape|wv|amr|3gp|mp4|mid|midi)$/i;
  var FOLDER_ART = /^(cover|folder|front|album|artwork)\.(jpe?g|png)$/i;
  var queue = [], current = -1, seeking = false, accessToken = '', refreshToken = '';
  var favorites = [], recent = [], page = 'home', shuffleOn = false, repeatMode = 0;
  var libraryFolderFilter = '', libraryFilterName = '';
  var expiresAt = 0, clientId = '', tvClientSecret = '', publicApiKey = '', projectNumber = '';
  var pickerReady = false, pickerLoading = false, pollTimer = null, authDeviceCode = '';
  var phoneSessionToken = '', phoneSessionExpiresAt = 0, phoneSessionUrl = '';
  var audio = $('audio'), retryingPrivate = false, publicFallbackAttempted = false;
  var currentCoverDataUrl = '', currentLyrics = '', currentLyricsSource = 'Waiting for a track';
  var currentTimedLyrics = [], lastActiveLyric = -1, metadataLoadingKey = '';
  var activeTheme = 'afterhours', navStack = [], sideHideTimer = null, lyricsNodes = [], lyricsBuiltKey = '';
  var coverCache = {}, coverOrder = [], phonePanelOpen = false;
  var publicSources = [], sourceScanning = {}, railMode = 'auto', pointerOnRail = false;
  var listSignatures = {}, favoritesVersion = 0, coverVersion = 0;
  var sleepMinutes = 0, sleepAt = 0, sleepTimerId = null, sleepBaseVolume = 0.8;
  var lyricsSize = 'm';

  function say(message, error) {
    $('status').textContent = message;
    $('status').className = error ? 'status error' : 'status';
  }
  function updateHomeClock() {
    var now = new Date(), h = now.getHours(), m = now.getMinutes();
    var days = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];
    var months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    $('home-clock').textContent = (h < 10 ? '0' : '') + h + ':' + (m < 10 ? '0' : '') + m;
    $('home-clock-date').textContent = days[now.getDay()] + ' · ' + months[now.getMonth()] + ' ' + now.getDate() + ' · MADE OF YOUR DRIVE LIBRARY';
  }
  function formEncode(obj) {
    var parts = [], k;
    for (k in obj) if (obj.hasOwnProperty(k)) {
      parts.push(encodeURIComponent(k) + '=' + encodeURIComponent(obj[k]));
    }
    return parts.join('&');
  }
  function request(method, url, data, callback, headers) {
    var xhr = new XMLHttpRequest(), key, hasContentType = false, completed = false;
    function finish(status, body) {
      if (completed) return;
      completed = true;
      if (typeof callback === 'function') callback(status, body || {}, xhr);
    }
    try {
      xhr.open(method, url, true);
      xhr.timeout = 30000;
      if (headers) for (key in headers) if (headers.hasOwnProperty(key)) {
        if (key.toLowerCase() === 'content-type') hasContentType = true;
        xhr.setRequestHeader(key, headers[key]);
      }
      if (method === 'POST' && !hasContentType) xhr.setRequestHeader('Content-Type', 'application/x-www-form-urlencoded');
      xhr.onreadystatechange = function () {
        if (xhr.readyState === 4) {
          var body = {};
          try { body = JSON.parse(xhr.responseText || '{}'); } catch (e) {}
          finish(xhr.status, body);
        }
      };
      xhr.onerror = function () { finish(0, { error: 'network_error' }); };
      xhr.ontimeout = function () { finish(0, { error: 'timeout' }); };
      xhr.onabort = function () { finish(0, { error: 'aborted' }); };
      xhr.send(data || null);
    } catch (e) {
      finish(0, { error: 'request_failed', error_description: e && e.message ? e.message : 'Could not start the network request.' });
    }
    return xhr;
  }
  function loadSettings() {
    try {
      clientId = localStorage.getItem('mornye.drive.client_id') || '';
      publicApiKey = localStorage.getItem('mornye.webos.public_api_key') || '';
      tvClientSecret = localStorage.getItem('mornye.drive.tv_client_secret') || '';
      localStorage.removeItem('mornye.drive.api_key');
      projectNumber = localStorage.getItem('mornye.drive.project_number') || '';
      accessToken = localStorage.getItem('mornye.drive.access_token') || '';
      refreshToken = localStorage.getItem('mornye.drive.refresh_token') || '';
      expiresAt = parseInt(localStorage.getItem('mornye.drive.expires_at') || '0', 10);
      queue = JSON.parse(localStorage.getItem('mornye.webos.queue') || '[]');
      favorites = JSON.parse(localStorage.getItem('mornye.webos.favorites') || '[]');
      recent = JSON.parse(localStorage.getItem('mornye.webos.recent') || '[]');
      shuffleOn = localStorage.getItem('mornye.webos.shuffle') === '1';
      repeatMode = parseInt(localStorage.getItem('mornye.webos.repeat') || '0', 10);
      if (!queue || !queue.length) queue = [];
      if (!favorites || !favorites.length) favorites = [];
      if (!recent || !recent.length) recent = [];
      var cleanIndex;
      for (cleanIndex = queue.length - 1; cleanIndex >= 0; cleanIndex--) if (queue[cleanIndex] && queue[cleanIndex].remote) queue.splice(cleanIndex, 1);
      for (cleanIndex = favorites.length - 1; cleanIndex >= 0; cleanIndex--) if (favorites[cleanIndex] && favorites[cleanIndex].remote) favorites.splice(cleanIndex, 1);
      for (cleanIndex = recent.length - 1; cleanIndex >= 0; cleanIndex--) if (recent[cleanIndex] && recent[cleanIndex].remote) recent.splice(cleanIndex, 1);
      localStorage.removeItem('mornye.link.base');
      localStorage.removeItem('mornye.link.tv_token');
      if (repeatMode < 0 || repeatMode > 2) repeatMode = 0;
    } catch (e) { queue = []; favorites = []; recent = []; }
    $('api-key').value = publicApiKey;
    $('client-id').value = clientId;
    $('tv-client-secret').value = tvClientSecret;
    $('project-number').value = projectNumber;
    $('api-key').value = publicApiKey;
    $('folder-url').value = localStorage.getItem('mornye.webos.folder') || '';
    $('phone-helper-url').value = localStorage.getItem('mornye.setup.phone_url') || PHONE_HELPER_DEFAULT;
    loadCoverCache();
    loadPublicSources();
    applyTheme(localStorage.getItem('mornye.webos.theme') || 'afterhours', false);
    setRailMode(localStorage.getItem('mornye.webos.rail_mode') || 'auto');
    setLyricsSize(localStorage.getItem('mornye.webos.lyrics_size') || 'm', false);
    updatePhoneHelperQr();
    updateAuthUi();
  }
  function saveSettings() {
    clientId = $('client-id').value.replace(/^\s+|\s+$/g, '');
    tvClientSecret = $('tv-client-secret').value.replace(/^\s+|\s+$/g, '');
    projectNumber = $('project-number').value.replace(/^\s+|\s+$/g, '');
    try {
      localStorage.setItem('mornye.drive.client_id', clientId);
      localStorage.setItem('mornye.drive.tv_client_secret', tvClientSecret);
      localStorage.setItem('mornye.drive.project_number', projectNumber);
      publicApiKey = $('api-key').value.replace(/^\s+|\s+$/g, '');
      localStorage.setItem('mornye.webos.public_api_key', publicApiKey);
    } catch (e) {}
  }
  function setLyricsSize(size, save) {
    lyricsSize = size === 's' || size === 'l' ? size : 'm';
    var stage = document.querySelector('.lyrics-stage'), button = $('lyrics-size');
    if (stage) stage.className = 'lyrics-stage size-' + lyricsSize;
    if (button) button.textContent = 'TEXT · ' + lyricsSize.toUpperCase();
    if (save !== false) { try { localStorage.setItem('mornye.webos.lyrics_size', lyricsSize); } catch (e) {} }
  }
  function parseLrcBlock(raw) {
    /* Robust LRC parsing: [mm:ss.xx] / [mm:ss,xx] / [m:ss] / >3 fraction digits,
       multiple timestamps per line, metadata tags with [offset:], and enhanced
       <mm:ss.xx> word tags. Files without valid timestamps return clean plain text. */
    var lines = String(raw || '').split(/\r?\n/), timed = [], plain = [], i, line, m, text, times, offset = 0, k, frac, seconds, stamp, wordStamps;
    for (i = 0; i < lines.length; i++) {
      line = lines[i].replace(/^\s+|\s+$/g, '');
      if (!line) { plain.push(''); continue; }
      times = [];
      text = line;
      while (true) {
        m = /^\[([^\]]*)\]\s?/.exec(text);
        if (!m) break;
        if (/^\d{1,3}:\d{1,2}(?:[.,]\d{1,5})?$/.test(m[1])) {
          times.push(m[1]);
          text = text.substring(m[0].length);
        } else if (/^(ti|ar|al|by|offset|length|re|ve|au|encoding|tool|hash|qq|kana):/i.test(m[1])) {
          if (/^offset:/i.test(m[1])) {
            k = m[1].substring(7).replace(/^\s+|\s+$/g, '');
            if (/^[+-]?\d+$/.test(k)) offset += parseInt(k, 10);
          }
          text = text.substring(m[0].length);
        } else if (/^v\d{1,2}$/i.test(m[1])) {
          /* Voice / part markers like [v1] are not lyrics. */
          text = text.substring(m[0].length);
        } else if (/^\d{1,3}:/.test(m[1]) || /^[\s\d.,:+-]+$/.test(m[1])) {
          /* Timestamp-shaped junk that failed the strict format is dropped too. */
          text = text.substring(m[0].length);
        } else break;
      }
      text = text.replace(/^v\d{1,2}\s*:\s*/i, '');
      /* Word-level timings carry per-word stamps; the first one times the whole line. */
      wordStamps = text.match(/<\d{1,3}:\d{1,2}(?:[.,]\d{1,5})?>/g);
      text = text.replace(/<\d{1,3}:\d{1,2}(?:[.,]\d{1,5})?>/g, '').replace(/^\s+|\s+$/g, '');
      if (!times.length && wordStamps && wordStamps.length) {
        stamp = /^<(\d{1,3}:\d{1,2}(?:[.,]\d{1,5})?)>$/.exec(wordStamps[0]);
        if (stamp) times.push(stamp[1]);
      }
      if (times.length) {
        for (k = 0; k < times.length; k++) {
          stamp = /^(\d{1,3}):(\d{1,2})(?:[.,](\d{1,5}))?$/.exec(times[k]);
          if (!stamp) continue;
          frac = stamp[3] ? parseFloat('0.' + stamp[3]) : 0;
          seconds = (parseInt(stamp[1], 10) * 60) + parseInt(stamp[2], 10) + frac + (offset / 1000);
          timed.push({ time: seconds, text: text });
        }
      } else if (text) {
        plain.push(text);
      }
    }
    if (timed.length) {
      timed.sort(function (a, b) { return a.time - b.time; });
      return { timed: timed, plain: '' };
    }
    return { timed: [], plain: plain.join('\n').replace(/\n{3,}/g, '\n\n').replace(/^\n+|\n+$/g, '') };
  }
  function applyTheme(name, save) {
    activeTheme = (name === 'sleek' || name === 'verdant') ? name : 'afterhours';
    syncBodyClass();
    updateThemeButtons();
    if (save !== false) { try { localStorage.setItem('mornye.webos.theme', activeTheme); } catch (e) {} }
    try {
      var meta = document.querySelector('meta[name=theme-color]');
      if (meta) meta.setAttribute('content', activeTheme === 'sleek' ? '#0b1016' : (activeTheme === 'verdant' ? '#090e12' : '#111116'));
    } catch (e) {}
  }
  function updateThemeButtons() {
    var map = { afterhours: 'theme-afterhours', sleek: 'theme-sleek', verdant: 'theme-verdant' }, key;
    for (key in map) if (map.hasOwnProperty(key)) {
      var node = $(map[key]);
      if (node) node.className = 'theme-option' + (activeTheme === key ? ' active' : '');
    }
  }
  function syncBodyClass() {
    var cls = (activeTheme === 'afterhours' ? '' : 'theme-' + activeTheme) + ' page-' + page;
    if (audio && !audio.paused && audio.src) cls += ' is-playing';
    document.body.className = cls;
  }
  function loadCoverCache() {
    try {
      coverCache = JSON.parse(localStorage.getItem('mornye.webos.covers') || '{}') || {};
      coverOrder = JSON.parse(localStorage.getItem('mornye.webos.cover_order') || '[]') || [];
    } catch (e) { coverCache = {}; coverOrder = []; }
  }
  function saveCoverCache() {
    try {
      localStorage.setItem('mornye.webos.covers', JSON.stringify(coverCache));
      localStorage.setItem('mornye.webos.cover_order', JSON.stringify(coverOrder));
    } catch (e) {}
  }
  function cacheCover(key, dataUrl) {
    if (!key || !dataUrl) return;
    coverCache[key] = dataUrl;
    coverVersion++;
    if (coverOrder.indexOf(key) === -1) coverOrder.push(key);
    var size = 0, k, i;
    for (k in coverCache) if (coverCache.hasOwnProperty(k)) size += coverCache[k].length;
    while (coverOrder.length > 1 && size > 1200000) {
      var oldest = coverOrder.shift();
      size -= (coverCache[oldest] || '').length;
      delete coverCache[oldest];
    }
    saveCoverCache();
  }
  function rememberCover(key, dataUrl) {
    if (!key || !dataUrl || coverCache[key]) return;
    var img = new Image();
    img.onload = function () {
      try {
        var max = 176, w = img.width, h = img.height, scale, cw, ch, cv, ctx, small;
        if (!w || !h) return;
        scale = Math.min(1, max / (w > h ? w : h));
        cw = Math.max(1, Math.round(w * scale));
        ch = Math.max(1, Math.round(h * scale));
        cv = document.createElement('canvas');
        cv.width = cw; cv.height = ch;
        ctx = cv.getContext('2d');
        if (!ctx) return;
        ctx.drawImage(img, 0, 0, cw, ch);
        small = cv.toDataURL('image/jpeg', 0.78);
        if (small && small.length < dataUrl.length) cacheCover(key, small);
        else if (dataUrl.length <= 240000) cacheCover(key, dataUrl);
        render();
      } catch (e) {}
    };
    img.onerror = function () {};
    img.src = dataUrl;
  }
  function loadPublicSources() {
    var raw = [], i;
    try { raw = JSON.parse(localStorage.getItem('mornye.webos.public_sources') || '[]') || []; } catch (e) { raw = []; }
    publicSources = [];
    for (i = 0; i < raw.length; i++) {
      if (!raw[i] || !raw[i].id) continue;
      publicSources.push({
        id: String(raw[i].id),
        type: raw[i].type === 'file' ? 'file' : 'folder',
        label: raw[i].label || raw[i].name || '',
        resourceKey: raw[i].resourceKey || '',
        lastScan: Number(raw[i].lastScan) || 0,
        trackCount: Number(raw[i].trackCount) || 0,
        lastError: raw[i].lastError || ''
      });
    }
  }
  function savePublicSources() {
    try { localStorage.setItem('mornye.webos.public_sources', JSON.stringify(publicSources)); } catch (e) {}
  }
  function sourceLabel(source) {
    return source.label || ('Shared ' + (source.type === 'file' ? 'file ' : 'folder ') + String(source.id).substring(0, 8));
  }
  function sourceTimeAgo(at) {
    var minutes;
    if (!at) return 'not scanned yet';
    minutes = Math.max(0, Math.round((Date.now() - at) / 60000));
    if (minutes < 1) return 'scanned just now';
    if (minutes < 60) return 'scanned ' + minutes + ' min ago';
    if (minutes < 1440) return 'scanned ' + Math.round(minutes / 60) + ' h ago';
    return 'scanned ' + Math.round(minutes / 1440) + ' d ago';
  }
  function registerPublicSource(id, type, label, resourceKey, trackCount, keepError) {
    var i, entry = null;
    for (i = 0; i < publicSources.length; i++) if (publicSources[i].id === id) { entry = publicSources[i]; break; }
    if (!entry) {
      entry = { id: String(id), type: type === 'file' ? 'file' : 'folder', label: '', resourceKey: '', lastScan: 0, trackCount: 0, lastError: '' };
      publicSources.push(entry);
    }
    entry.type = type === 'file' ? 'file' : 'folder';
    if (label && (!entry.label || entry.label.indexOf('Shared ') === 0)) entry.label = label;
    if (resourceKey) entry.resourceKey = resourceKey;
    entry.lastScan = Date.now();
    if (typeof trackCount === 'number') entry.trackCount = trackCount;
    if (!keepError) entry.lastError = '';
    savePublicSources();
    renderPublicSources();
    renderLibraryFilters();
    return entry;
  }
  function removePublicSource(source) {
    var i, name = sourceLabel(source);
    for (i = publicSources.length - 1; i >= 0; i--) if (publicSources[i].id === source.id) publicSources.splice(i, 1);
    savePublicSources();
    renderPublicSources();
    renderLibraryFilters();
    say('Removed ' + name + ' from saved sources. Its tracks stay in your queue.');
  }
  function renamePublicSource(source, label) {
    source.label = String(label || '').replace(/^\s+|\s+$/g, '').substring(0, 60);
    if (!source.label) source.label = 'Shared source';
    savePublicSources();
    renderPublicSources();
    renderLibraryFilters();
    say('Renamed the source to ' + source.label + '.');
  }
  function scanSource(source, manual, done) {
    var info = { id: source.id, resourceKey: source.resourceKey || '', label: sourceLabel(source) };
    if (sourceScanning[source.id]) { if (done) done(0, null); return; }
    sourceScanning[source.id] = true;
    function finish(added, error) {
      sourceScanning[source.id] = false;
      if (done) done(added || 0, error || null);
    }
    function absorb(error, tracks) {
      var added = 0;
      if (error) {
        source.lastError = String(error).substring(0, 90);
        savePublicSources(); renderPublicSources();
        finish(0, { network: error.indexOf('could not reach') !== -1 || error.indexOf('timed out') !== -1, message: error });
        return;
      }
      added = mergeTracks(tracks);
      source.lastScan = Date.now();
      source.trackCount = tracks.length;
      source.lastError = '';
      savePublicSources(); renderPublicSources(); renderLibraryFilters();
      if (added) render();
      finish(added, null);
    }
    if (source.type === 'file') {
      addPublicFile(info, function (error, track) {
        if (error || !track) { absorb(error || 'The public file could not be loaded.', []); return; }
        absorb(null, [track]);
      });
    } else {
      listFolder(info, absorb);
    }
  }
  function rescanSource(source) {
    if (!publicApiKey) {
      say('Add your Google API key in Settings first, then rescan.', true);
      setPage('settings');
      window.setTimeout(function () { $('api-key').focus(); }, 60);
      return;
    }
    say('Rescanning ' + sourceLabel(source) + '…');
    scanSource(source, true, function (added, error) {
      if (error && error.message) { say(error.message, true); return; }
      say(added ? sourceLabel(source) + ' refreshed · ' + added + ' new track' + (added === 1 ? '' : 's') + '.' : sourceLabel(source) + ' is up to date.');
    });
  }
  function rescanPublicSourcesAtStartup() {
    var list = [], i;
    if (!publicSources.length) return;
    if (!publicApiKey) return;
    for (i = 0; i < publicSources.length; i++) if (!sourceScanning[publicSources[i].id]) list.push(publicSources[i]);
    if (!list.length) return;
    say('Refreshing ' + list.length + ' saved public source' + (list.length === 1 ? '' : 's') + '…');
    staggeredScan(list, 0, 0, Date.now());
  }
  function staggeredScan(list, index, added, startedAt) {
    var source, elapsed;
    if (index >= list.length) {
      elapsed = Math.round((Date.now() - startedAt) / 1000);
      if (added) say('Library refreshed · ' + added + ' new track' + (added === 1 ? '' : 's') + ' from saved sources.');
      else if (elapsed > 4) say('Saved sources checked in ' + elapsed + ' s · no new tracks.');
      return;
    }
    source = list[index];
    window.setTimeout(function () {
      scanSource(source, false, function (newTracks, error) {
        if (error && error.network) {
          /* Offline or blocked: stop quietly, the saved queue keeps working. */
          return;
        }
        staggeredScan(list, index + 1, added + (newTracks || 0), startedAt);
      });
    }, index === 0 ? 600 : 1200);
  }
  function renderPublicSources() {
    var root = $('public-source-list'), i, source, row, copy, label, meta, actions, button, empty;
    if (!root) return;
    while (root.firstChild) root.removeChild(root.firstChild);
    if (!publicSources.length) {
      empty = document.createElement('div');
      empty.className = 'empty-state';
      empty.textContent = 'No saved public sources yet. Add an Anyone with the link Drive folder above or in Your Library.';
      root.appendChild(empty);
      return;
    }
    for (i = 0; i < publicSources.length; i++) {
      source = publicSources[i];
      row = document.createElement('div');
      row.className = 'public-source-item';
      row.setAttribute('data-source-id', source.id);
      copy = document.createElement('div');
      copy.className = 'public-source-copy';
      label = document.createElement('span');
      label.className = 'public-source-name';
      label.textContent = sourceLabel(source) + (source.type === 'file' ? ' · single file' : ' · folder');
      meta = document.createElement('span');
      meta.className = 'public-source-meta' + (source.lastError ? ' error' : '');
      meta.textContent = source.lastError ? ('Attention · ' + source.lastError) :
        ((source.trackCount ? source.trackCount + (source.trackCount === 1 ? ' track · ' : ' tracks · ') : '') + sourceTimeAgo(source.lastScan));
      copy.appendChild(label); copy.appendChild(meta);
      actions = document.createElement('div');
      actions.className = 'public-source-actions';
      button = document.createElement('button');
      button.type = 'button'; button.className = 'button button-quiet'; button.textContent = 'Rescan';
      button.setAttribute('aria-label', 'Rescan ' + sourceLabel(source));
      button.addEventListener('click', (function (item) { return function () { rescanSource(item); }; }(source)));
      actions.appendChild(button);
      button = document.createElement('button');
      button.type = 'button'; button.className = 'button button-quiet'; button.textContent = 'Rename';
      button.setAttribute('aria-label', 'Rename ' + sourceLabel(source));
      button.addEventListener('click', (function (item) { return function () { editPublicSource(item); }; }(source)));
      actions.appendChild(button);
      button = document.createElement('button');
      button.type = 'button'; button.className = 'button button-quiet'; button.textContent = 'Remove';
      button.setAttribute('aria-label', 'Remove ' + sourceLabel(source));
      button.addEventListener('click', (function (item) { return function () { removePublicSource(item); }; }(source)));
      actions.appendChild(button);
      row.appendChild(copy); row.appendChild(actions);
      root.appendChild(row);
    }
  }
  function editPublicSource(source) {
    var root = $('public-source-list'), row = null, i, copy, input, actions, save, cancel;
    if (!root) return;
    for (i = 0; i < root.childNodes.length; i++) {
      if (root.childNodes[i].getAttribute && root.childNodes[i].getAttribute('data-source-id') === source.id) { row = root.childNodes[i]; break; }
    }
    if (!row) return;
    row.className = 'public-source-item editing';
    while (row.firstChild) row.removeChild(row.firstChild);
    copy = document.createElement('div');
    copy.className = 'public-source-copy';
    input = document.createElement('input');
    input.type = 'text'; input.className = 'public-source-rename'; input.maxLength = 60;
    input.value = sourceLabel(source);
    copy.appendChild(input);
    actions = document.createElement('div');
    actions.className = 'public-source-actions';
    save = document.createElement('button');
    save.type = 'button'; save.className = 'button button-primary'; save.textContent = 'Save name';
    save.addEventListener('click', (function (item, field) { return function () { renamePublicSource(item, field.value); }; }(source, input)));
    cancel = document.createElement('button');
    cancel.type = 'button'; cancel.className = 'button button-quiet'; cancel.textContent = 'Cancel';
    cancel.addEventListener('click', function () { renderPublicSources(); });
    actions.appendChild(save); actions.appendChild(cancel);
    row.appendChild(copy); row.appendChild(actions);
    input.addEventListener('keydown', function (e) {
      if (e.keyCode === 13) { renamePublicSource(source, input.value); }
      if (e.keyCode === 27) { renderPublicSources(); }
    });
    window.setTimeout(function () { input.focus(); }, 30);
  }
  function focusInside(container) {
    var node = document.activeElement;
    while (node) { if (node === container) return true; node = node.parentNode; }
    return false;
  }
  function wakeSidebar() {
    var sb = document.querySelector('.sidebar');
    if (sb && sb.className.indexOf('rail') !== -1) sb.className = 'sidebar';
    scheduleSidebarRail();
  }
  function scheduleSidebarRail() {
    if (sideHideTimer) clearTimeout(sideHideTimer);
    if (railMode !== 'auto') return;
    sideHideTimer = window.setTimeout(function () {
      var sb = document.querySelector('.sidebar');
      if (!sb) return;
      /* Keep the full rail while the remote focus or the pointer is inside it. */
      if (focusInside(sb) || pointerOnRail) { scheduleSidebarRail(); return; }
      sb.className = 'sidebar rail';
    }, 6000);
  }
  function setRailMode(mode) {
    var sb = document.querySelector('.sidebar'), button = $('rail-mode');
    railMode = mode === 'always' ? 'always' : 'auto';
    try { localStorage.setItem('mornye.webos.rail_mode', railMode); } catch (e) {}
    if (railMode === 'always' && sb && sb.className.indexOf('rail') !== -1) sb.className = 'sidebar';
    if (railMode === 'auto') scheduleSidebarRail(); else if (sideHideTimer) { clearTimeout(sideHideTimer); sideHideTimer = null; }
    if (button) button.textContent = railMode === 'auto' ? 'Side rail · Auto-collapse' : 'Side rail · Always expanded';
  }
  function initSidebarRail() {
    var sb = document.querySelector('.sidebar');
    if (!sb) return;
    scheduleSidebarRail();
    sb.onmouseover = function () { pointerOnRail = true; wakeSidebar(); };
    sb.onmouseout = function () { pointerOnRail = false; scheduleSidebarRail(); };
    document.addEventListener('keydown', function () {
      if (focusInside(sb)) wakeSidebar();
      else scheduleSidebarRail();
    }, true);
    document.addEventListener('click', function () { scheduleSidebarRail(); }, true);
    document.addEventListener('focusin', function () {
      if (focusInside(sb)) wakeSidebar();
      else scheduleSidebarRail();
    }, true);
  }
  function updatePhoneHelperQr() {
    var value = $('phone-helper-url').value.replace(/^\s+|\s+$/g, '').replace(/\/+$/, '');
    var layout = $('phone-helper-qr-layout'), image = $('phone-helper-qr');
    if (!/^http:\/\/[A-Za-z0-9.-]+(?::[0-9]{1,5})?$/.test(value)) {
      layout.style.display = 'none';
      image.removeAttribute('src');
      $('phone-helper-qr-url').textContent = '';
      return;
    }
    layout.style.display = 'flex';
    image.alt = 'QR code for ' + value;
    image.src = 'https://api.qrserver.com/v1/create-qr-code/?size=220x220&margin=4&data=' + encodeURIComponent(value);
    image.onerror = function () {
      $('phone-helper-qr-url').textContent = value + ' (QR image unavailable)';
    };
    $('phone-helper-qr-url').textContent = value;
    try { localStorage.setItem('mornye.setup.phone_url', value); } catch (e) {}
  }

  function connectPhoneLibrary() {
    function done(message, isError) {
      $('phone-library-connect').disabled = false;
      $('phone-config-status').textContent = message;
      $('phone-config-status').className = isError ? 'auth-note error' : 'auth-note';
      if (isError) say(message, true);
    }
    $('phone-library-connect').disabled = true;
    $('phone-config-status').textContent = 'Pairing with the phone music helper…';
    $('phone-config-status').className = 'auth-note';
    pairPhoneHelper(function (pairError, baseUrl, token) {
      if (pairError) { done(pairError, true); return; }
      request('GET', baseUrl + '/api/library', null, function (libraryStatus, library) {
        if (libraryStatus === 401) {
          pairPhoneHelper(function (retryError, retryUrl, retryToken) {
            if (retryError) { done(retryError, true); return; }
            request('GET', retryUrl + '/api/library', null, receiveLibrary, { 'Authorization': 'Bearer ' + retryToken });
          }, true);
          return;
        }
        receiveLibrary(libraryStatus, library);
      }, { 'Authorization': 'Bearer ' + token });
      function receiveLibrary(libraryStatus, library) {
        if (libraryStatus < 200 || libraryStatus >= 300) {
          done((library.error && (library.error.message || library.error)) || 'Could not read selected phone music (' + libraryStatus + ').', true);
          return;
        }
        var items = library.tracks || [], picked = [], i, item;
        for (i = 0; i < items.length; i++) {
          item = items[i];
          if (!item.id || !item.name) continue;
          picked.push({
            id: item.id,
            name: item.name,
            private: false,
            phoneRemote: true,
            phoneUrl: phoneSessionUrl,
            phoneToken: phoneSessionToken,
            mimeType: item.mimeType || 'audio/*',
            folderPath: item.folderPath || '',
            rootFolder: item.rootFolder || '',
            rootFolderId: item.rootFolderId || ''
          });
        }
        if (!picked.length) {
          done('No music tracks were found. Open Mornye Setup and choose Drive folders or individual audio files first.', true);
          return;
        }
        addTracks(picked);
        done('Connected. Added ' + picked.length + ' phone-library track(s). Folder names are shown under each track; keep Mornye Setup running while playing.', false);
        say('Phone music library connected.');
      }
    });
  }

  function testPhoneHelper() {
    var baseUrl = $('phone-helper-url').value.replace(/^\s+|\s+$/g, '').replace(/\/+$/, '');
    $('phone-test').disabled = true;
    $('phone-config-status').className = 'auth-note';
    $('phone-config-status').textContent = 'Checking the phone/PC companion…';
    if (!/^http:\/\/[A-Za-z0-9.-]+(?::[0-9]{1,5})?$/.test(baseUrl)) {
      $('phone-test').disabled = false;
      $('phone-config-status').className = 'auth-note error';
      $('phone-config-status').textContent = 'The companion URL is invalid. Enter the phone or PC helper URL.';
      return;
    }
    request('GET', baseUrl + '/api/state', null, function (status, data) {
      $('phone-test').disabled = false;
      if (status >= 200 && status < 300 && data.status === 'running') {
        try { localStorage.setItem('mornye.setup.phone_url', baseUrl); } catch (e) {}
        $('phone-config-status').className = 'auth-note';
        $('phone-config-status').textContent = 'Companion is online at ' + baseUrl + '. Enter the 8-digit code shown in Mornye Setup to pair.';
        say('Phone/PC companion is online.');
      } else {
        var message = data.error || (status === 0 ?
          'No response from the phone. Start Mornye Setup helper, check the phone address and confirm both devices share the same home network.' :
          'Phone helper check failed (' + status + ').');
        $('phone-config-status').className = 'auth-note error';
        $('phone-config-status').textContent = message;
        say(message, true);
      }
    });
  }

  function pairPhoneHelper(done, force) {
    var baseUrl = $('phone-helper-url').value.replace(/^\s+|\s+$/g, '').replace(/\/+$/, '');
    var pairingCode = $('phone-pair-code').value.replace(/\s+/g, '');
    if (!/^http:\/\/[A-Za-z0-9.-]+(?::[0-9]{1,5})?$/.test(baseUrl)) {
      done('The companion URL is invalid. Enter the phone or PC helper URL.');
      return;
    }
    if (!/^[0-9]{8}$/.test(pairingCode)) {
      done('Enter the 8-digit pairing code shown in the phone or PC companion.');
      return;
    }
    if (!force && phoneSessionToken && phoneSessionUrl === baseUrl && phoneSessionExpiresAt > new Date().getTime() + 30000) {
      done(null, baseUrl, phoneSessionToken);
      return;
    }
    request('POST', baseUrl + '/api/library/pair', JSON.stringify({ code: pairingCode }), function (status, data) {
      if (status < 200 || status >= 300 || !data.token) {
        done(data.error || (status === 0 ? 'Could not reach Mornye Setup. Start the helper and keep both devices on the same home network.' : 'Phone pairing failed (' + status + ').'));
        return;
      }
      phoneSessionUrl = baseUrl;
      phoneSessionToken = data.token;
      phoneSessionExpiresAt = new Date().getTime() + (parseInt(data.expiresIn || '43200', 10) * 1000);
      try { localStorage.setItem('mornye.setup.phone_url', baseUrl); } catch (e) {}
      done(null, baseUrl, phoneSessionToken);
    }, { 'Content-Type': 'application/json' });
  }

  function importPhoneConfig() {
    var baseUrl = $('phone-helper-url').value.replace(/^\s+|\s+$/g, '').replace(/\/+$/, '');
    var pairingCode = $('phone-pair-code').value.replace(/\s+/g, '');
    function done(message, isError) {
      $('phone-import').disabled = false;
      $('phone-config-status').textContent = message;
      $('phone-config-status').className = isError ? 'auth-note error' : 'auth-note';
      if (isError) say(message, true);
    }
    if (!/^http:\/\/[A-Za-z0-9.-]+(?::[0-9]{1,5})?$/.test(baseUrl)) {
      done('Enter the phone helper URL shown in Mornye Setup (for example http://192.168.1.20:8788).', true);
      return;
    }
    if (!/^[0-9]{8}$/.test(pairingCode)) {
      done('Enter the 8-digit pairing code shown in the phone or PC companion.', true);
      return;
    }
    $('phone-import').disabled = true;
    $('phone-config-status').textContent = 'Pairing with the phone/PC companion…';
    $('phone-config-status').className = 'auth-note';
    try { localStorage.setItem('mornye.setup.phone_url', baseUrl); } catch (e) {}
    request('POST', baseUrl + '/api/config/pair', JSON.stringify({ code: pairingCode }), function (status, data) {
      if (status < 200 || status >= 300 || !data.token) {
        done(data.error || (status === 0 ? 'Could not reach the phone. Check the URL and make sure both devices are on the same home network.' : 'Phone pairing failed (' + status + '). Check the code and try again.'), true);
        return;
      }
      request('GET', baseUrl + '/api/config', null, function (configStatus, config) {
        if (configStatus < 200 || configStatus >= 300) {
          done(config.error || 'The phone did not return Google setup values (' + configStatus + ').', true);
          return;
        }
        if (!config.clientId || !config.clientSecret || !config.apiKey || !/^[0-9]+$/.test(String(config.projectNumber || ''))) {
          done('The phone app has incomplete Google setup. Save the TV client ID, client secret, API key and project number on the phone first.', true);
          return;
        }
        $('client-id').value = config.clientId;
        $('tv-client-secret').value = config.clientSecret;
        $('api-key').value = config.apiKey;
        $('project-number').value = String(config.projectNumber);
        saveSettings();
        /* Keep the phone pairing code available for the music-library connection below. */
        done('Google setup imported and saved on this TV. You can now connect your Google Drive account here.', false);
        say('Google setup imported from your Android phone.');
      }, { 'Authorization': 'Bearer ' + data.token });
    }, { 'Content-Type': 'application/json' });
  }
  function saveTokens() {
    try {
      localStorage.setItem('mornye.drive.access_token', accessToken);
      localStorage.setItem('mornye.drive.refresh_token', refreshToken);
      localStorage.setItem('mornye.drive.expires_at', String(expiresAt));
    } catch (e) { say('Could not save Drive session on this TV.', true); }
    updateAuthUi();
  }
  function updateAuthUi() {
    $('private-pick').disabled = !refreshToken && !accessToken;
    $('private-disconnect').disabled = !refreshToken && !accessToken;
    $('private-auth').textContent = refreshToken ? 'Google Drive is connected. Choose tracks to add music to your library.' : 'Connect Google Drive once. Your sign-in is saved on this TV.';
  }
  function mergeTracks(items) {
    var i, j, exists, added = 0;
    for (i = 0; i < items.length && queue.length < 500; i++) {
      exists = false;
      for (j = 0; j < queue.length; j++) if (trackKey(queue[j]) === trackKey(items[i])) { exists = true; break; }
      if (!exists && items[i].id) { queue.push(items[i]); added++; }
    }
    if (added) { saveQueue(); }
    return added;
  }
  function addTracks(items) {
    var added = mergeTracks(items);
    if (added) render();
    say(added ? 'Added ' + added + ' track' + (added === 1 ? '.' : 's.') : 'No new tracks selected.');
  }
  function saveQueue() {
    var copy = [], i, item, key, clean;
    for (i = 0; i < queue.length; i++) {
      item = queue[i];
      /* thumbnailLink URLs are short-lived; keep them in memory only, never persisted. */
      if (item && item.thumbnailLink) {
        clean = {};
        for (key in item) if (item.hasOwnProperty(key) && key !== 'thumbnailLink') clean[key] = item[key];
        copy.push(clean);
      } else copy.push(item);
    }
    try { localStorage.setItem('mornye.webos.queue', JSON.stringify(copy)); } catch (e) {}
  }
  function trackKey(track) {
    if (track && track.phoneRemote) return 'phone:' + (track.id || '');
    return (track && track.private ? 'private:' : 'public:') + (track ? track.id : '');
  }
  function trackArtUrl(track) {
    /* Locked fallback chain for a track's artwork: Drive thumbnailLink, then folder cover art. */
    if (!track) return '';
    if (track.thumbnailLink) return track.thumbnailLink;
    if (track.folderArtId) {
      return 'https://drive.google.com/uc?export=download&id=' + encodeURIComponent(track.folderArtId) +
        (track.folderArtKey ? '&resourcekey=' + encodeURIComponent(track.folderArtKey) : '');
    }
    return '';
  }
  function resolvedArt(track) {
    if (!track) return '';
    if (current >= 0 && queue[current] && trackKey(track) === trackKey(queue[current]) && currentCoverDataUrl) return currentCoverDataUrl;
    return coverCache[trackKey(track)] || trackArtUrl(track);
  }
  function savedTrackReference(track) {
    return {
      id: track.id,
      name: track.name || 'Untitled',
      private: !!track.private,
      phoneRemote: !!track.phoneRemote,
      phoneRelay: !!track.phoneRelay,
      phoneUrl: track.phoneUrl || '',
      phoneToken: track.phoneToken || '',
      apiKey: track.apiKey || '',
      resourceKey: track.resourceKey || '',
      mimeType: track.mimeType || '',
      webContentLink: track.webContentLink || '',
      folderPath: track.folderPath || '',
      rootFolder: track.rootFolder || '',
      rootFolderId: track.rootFolderId || '',
      folderArtId: track.folderArtId || '',
      folderArtKey: track.folderArtKey || ''
    };
  }
  function findQueuedIndex(track) {
    var i, key = trackKey(track);
    for (i = 0; i < queue.length; i++) if (trackKey(queue[i]) === key) return i;
    return -1;
  }
  function saveCollections() {
    try {
      localStorage.setItem('mornye.webos.favorites', JSON.stringify(favorites));
      localStorage.setItem('mornye.webos.recent', JSON.stringify(recent));
      localStorage.setItem('mornye.webos.shuffle', shuffleOn ? '1' : '0');
      localStorage.setItem('mornye.webos.repeat', String(repeatMode));
    } catch (e) {}
  }
  function isFavorite(track) {
    var i, key = trackKey(track);
    for (i = 0; i < favorites.length; i++) if (trackKey(favorites[i]) === key) return true;
    return false;
  }
  function toggleFavorite(track) {
    var i, key = trackKey(track), found = false;
    for (i = favorites.length - 1; i >= 0; i--) if (trackKey(favorites[i]) === key) { favorites.splice(i, 1); found = true; }
    if (!found) favorites.unshift(savedTrackReference(track));
    favoritesVersion++;
    saveCollections(); render(); say(found ? 'Removed from favorites.' : 'Added to favorites.');
  }
  function coverTone(track) {
    var value = String(track && (track.name || track.id) || 'mornye'), hash = 0, i;
    for (i = 0; i < value.length; i++) hash = (hash * 31 + value.charCodeAt(i)) % 997;
    return hash % 5;
  }
  function coverInitials(track) {
    var name = String(track && track.name || 'MO').replace(/\.[a-z0-9]{2,5}$/i, '').replace(/[._-]+/g, ' ').replace(/^\s+|\s+$/g, '');
    var words = name.split(/\s+/), result;
    if (words.length > 1) result = words[0].charAt(0) + words[1].charAt(0);
    else result = name.substring(0, 2);
    return (result || 'MO').toUpperCase();
  }
  function updateListActive(targetId, items) {
    /* Surgical refresh when only the playing position moved: toggle the active
       row class and swap its cover instead of rebuilding hundreds of rows. */
    var root = $(targetId), rows, i, row, item, at, cover, art, wasActive;
    var indexByKey = {}, key;
    if (!root) return;
    rows = root.children;
    for (i = 0; i < queue.length; i++) {
      key = trackKey(queue[i]);
      if (indexByKey[key] === undefined) indexByKey[key] = i;
    }
    for (i = 0; i < rows.length; i++) {
      row = rows[i];
      item = items[i];
      if (!item || row.className.indexOf('track-item') === -1) continue;
      key = trackKey(item);
      at = indexByKey[key] === undefined ? -1 : indexByKey[key];
      wasActive = row.className.indexOf(' active') !== -1;
      if (wasActive !== (at === current)) {
        row.className = wasActive ? row.className.replace(' active', '') : row.className + ' active';
        cover = row.querySelector('.track-cover');
        if (cover) {
          art = at === current ? resolvedArt(item) : (coverCache[key] || '');
          cover.className = 'track-cover sleeve-art sleeve-tone-' + coverTone(item) + (art ? ' has-embedded-cover' : '');
          cover.style.backgroundImage = art ? "url('" + art + "')" : '';
          cover.textContent = art ? '' : coverInitials(item);
        }
      }
    }
  }
  function renderTrackList(targetId, items) {
    var root = $(targetId), i, track, row, main, index, cover, copy, name, source, like, queuedIndex, cachedCover;
    var compact = targetId === 'home-favorites';
    var next, remove, up, down;
    if (!root) return;
    /* Rebuilding long lists is the TV's biggest lag source; skip when nothing
       visible changed, and surgically update rows when only playback moved. */
    var sigKeys = [];
    for (i = 0; i < items.length; i++) sigKeys.push(trackKey(items[i]));
    var sig = { keys: sigKeys.join(','), fav: favoritesVersion, cov: coverVersion, art: currentCoverDataUrl ? 'A' : '', cur: current };
    var prev = listSignatures[targetId];
    if (prev && prev.keys === sig.keys && prev.fav === sig.fav && prev.cov === sig.cov && prev.art === sig.art) {
      if (prev.cur !== sig.cur) { updateListActive(targetId, items); prev.cur = sig.cur; }
      return;
    }
    listSignatures[targetId] = sig;
    while (root.firstChild) root.removeChild(root.firstChild);
    if (!items || !items.length) {
      var empty = document.createElement('div');
      empty.className = 'empty-state';
      empty.textContent = targetId === 'favorite-list' || targetId === 'home-favorites' ? 'Tap the heart on a track to save it here.' : 'No tracks to show yet.';
      root.appendChild(empty); return;
    }
    for (i = 0; i < items.length; i++) {
      track = items[i]; queuedIndex = findQueuedIndex(track);
      row = document.createElement('div');
      row.className = 'track-item' + (queuedIndex === current && queuedIndex >= 0 ? ' active' : '');
      main = document.createElement('button'); main.className = 'track-main';
      main.setAttribute('aria-label', 'Play ' + (track.name || 'Untitled'));
      index = document.createElement('span'); index.className = 'track-index';
      index.textContent = queuedIndex === current && queuedIndex >= 0 ? '♫' : (i + 1 < 10 ? '0' : '') + (i + 1);
      cachedCover = queuedIndex === current ? resolvedArt(track) : (coverCache[trackKey(track)] || '');
      cover = document.createElement('span');
      cover.className = 'track-cover sleeve-art sleeve-tone-' + coverTone(track) + (cachedCover ? ' has-embedded-cover' : '');
      cover.style.backgroundImage = cachedCover ? "url('" + cachedCover + "')" : '';
      if (!cachedCover) cover.textContent = coverInitials(track);
      copy = document.createElement('span'); copy.className = 'track-copy';
      name = document.createElement('span'); name.className = 'track-name'; name.textContent = track.name || 'Untitled';
      source = document.createElement('span'); source.className = 'track-sub';
      source.textContent = track.phoneRemote ?
        (track.folderPath ? 'PHONE LIBRARY · ' + track.folderPath : 'ANDROID PHONE · GOOGLE DRIVE') :
        (track.phoneRelay ? 'Public Drive · phone helper' : (track.private ? 'Private Google Drive' : 'Google Drive'));
      copy.appendChild(name); copy.appendChild(source); main.appendChild(index); main.appendChild(cover); main.appendChild(copy);
      main.addEventListener('click', (function (item) { return function () {
        var at = findQueuedIndex(item);
        if (at < 0) { queue.push(item); saveQueue(); at = queue.length - 1; }
        play(at);
      }; }(track)));
      like = document.createElement('button');
      like.className = 'track-action' + (isFavorite(track) ? ' liked' : '');
      like.textContent = isFavorite(track) ? '♥' : '♡';
      like.setAttribute('aria-label', isFavorite(track) ? 'Remove from favorites' : 'Add to favorites');
      like.addEventListener('click', (function (item) { return function () { toggleFavorite(item); }; }(track)));
      row.appendChild(main); row.appendChild(like);
      if (!compact) {
        next = document.createElement('button');
        next.className = 'track-action play-next';
        next.textContent = '+▶';
        next.title = 'Play next';
        next.setAttribute('aria-label', 'Play next');
        next.addEventListener('click', (function (item) { return function () { playNextTrack(item); }; }(track)));
        row.appendChild(next);
      }
      if (targetId === 'queue') {
        row.setAttribute('data-qindex', i);
        up = document.createElement('button');
        up.className = 'track-action move';
        up.textContent = '↑';
        up.title = 'Move up in queue';
        up.setAttribute('aria-label', 'Move up in queue');
        up.disabled = i === 0;
        up.addEventListener('click', (function (at) { return function () { moveQueueTrack(at, -1); }; }(i)));
        down = document.createElement('button');
        down.className = 'track-action move';
        down.textContent = '↓';
        down.title = 'Move down in queue';
        down.setAttribute('aria-label', 'Move down in queue');
        down.disabled = i === items.length - 1;
        down.addEventListener('click', (function (at) { return function () { moveQueueTrack(at, 1); }; }(i)));
        remove = document.createElement('button');
        remove.className = 'track-action'; remove.textContent = '×';
        remove.setAttribute('aria-label', 'Remove from queue');
        remove.addEventListener('click', (function (at) { return function () { removeQueueTrack(at); }; }(i)));
        row.appendChild(up); row.appendChild(down); row.appendChild(remove);
      }
      root.appendChild(row);
    }
  }
  function playNextTrack(track) {
    if (!track) return;
    var at = findQueuedIndex(track), moving;
    if (at === current) { say('This track is already playing.'); return; }
    if (at < 0) {
      queue.splice(current + 1, 0, track);
    } else {
      moving = queue.splice(at, 1)[0];
      if (at < current) current--;
      queue.splice(current + 1, 0, moving);
    }
    saveQueue(); render();
    say('Coming up next: ' + (track.name || 'Untitled') + '.');
  }
  function moveQueueTrack(at, direction) {
    var to = at + direction, moving, row, moves, upNode;
    if (at < 0 || at >= queue.length || to < 0 || to >= queue.length) return;
    moving = queue.splice(at, 1)[0];
    queue.splice(to, 0, moving);
    if (at === current) current = to;
    else if (at < current && to >= current) current--;
    else if (at > current && to <= current) current++;
    saveQueue(); render();
    say('Moved ' + (moving.name || 'the track') + (direction < 0 ? ' up' : ' down') + ' in the queue.');
    /* Keep Magic Remote focus on the moved row so arrow presses keep walking it up or down. */
    if (page === 'queue') {
      row = document.querySelector('#queue .track-item[data-qindex="' + to + '"]');
      if (row) {
        moves = row.querySelectorAll('.move');
        if (moves.length) moves[direction < 0 ? 0 : 1].focus();
      }
    } else if (to > current) {
      /* On Now Playing the moved track is only visible while it stays in the Up Next panel. */
      upNode = document.querySelector('#up-next-list .up-next-row[data-qindex="' + to + '"]');
      if (upNode) {
        moves = upNode.querySelectorAll('.move');
        if (moves.length) moves[direction < 0 ? 0 : 1].focus();
      }
    }
  }
  function jumpToCurrentTrack() {
    var row = document.querySelector('#queue .track-item.active'), host = document.querySelector('.page-host');
    if (!row) { say('Nothing is playing right now.'); return; }
    if (host) {
      host.scrollTop += row.getBoundingClientRect().top - host.getBoundingClientRect().top - host.clientHeight / 2 + 40;
    }
    if (row.className.indexOf('jump-flash') === -1) row.className += ' jump-flash';
    window.setTimeout(function () {
      row.className = row.className.replace(' jump-flash', '').replace('jump-flash', '');
    }, 1800);
    say('Jumped to the playing track.');
  }
  function startSleepTimer(minutes) {
    sleepMinutes = minutes;
    sleepAt = Date.now() + minutes * 60000;
    sleepBaseVolume = Number($('full-volume').value) || 0.8;
    if (sleepTimerId) clearInterval(sleepTimerId);
    sleepTimerId = window.setInterval(tickSleepTimer, 1000);
    updatePlayerUi();
    say('Sleep timer set for ' + minutes + ' minutes. Playback fades out near the end.');
  }
  function cancelSleepTimer(message) {
    if (sleepTimerId) { clearInterval(sleepTimerId); sleepTimerId = null; }
    sleepMinutes = 0; sleepAt = 0;
    audio.volume = Number($('full-volume').value) || 0.8;
    updatePlayerUi();
    if (message !== false) say('Sleep timer cancelled.');
  }
  function tickSleepTimer() {
    var remaining = sleepAt - Date.now(), fade, chip;
    if (remaining <= 0) {
      audio.pause();
      cancelSleepTimer(false);
      say('Sleep timer ended. Playback paused.');
      return;
    }
    fade = Math.min(1, remaining / 20000);
    audio.volume = Math.max(0, sleepBaseVolume * fade);
    chip = $('sleep-chip');
    if (chip) chip.textContent = 'SLEEP ' + formatTime(remaining / 1000);
  }
  function removeQueueTrack(index) {
    if (index < 0 || index >= queue.length) return;
    var wasCurrent = index === current;
    queue.splice(index, 1);
    if (wasCurrent) {
      audio.pause(); audio.removeAttribute('src'); audio.load(); current = -1;
      if (queue.length) { current = Math.min(index, queue.length - 1); }
    } else if (index < current) current--;
    saveQueue(); render();
    if (wasCurrent && current >= 0) play(current);
    else say('Removed track from queue.');
  }
  function renderQueueNowCard() {
    var root = $('queue-now-card'), track = current >= 0 ? queue[current] : null, art, copy, name, meta, btn;
    if (!root) return;
    while (root.firstChild) root.removeChild(root.firstChild);
    if (!track || queue.length > 5) { root.style.display = 'none'; return; }
    root.style.display = '';
    art = document.createElement('div');
    art.className = 'queue-now-art sleeve-art sleeve-tone-' + coverTone(track) + (resolvedArt(track) ? ' has-embedded-cover' : '');
    if (resolvedArt(track)) art.style.backgroundImage = "url('" + resolvedArt(track) + "')";
    else art.textContent = coverInitials(track);
    copy = document.createElement('div'); copy.className = 'queue-now-copy';
    name = document.createElement('strong'); name.textContent = 'NOW PLAYING · ' + (track.name || 'Untitled');
    meta = document.createElement('span');
    meta.textContent = (track.phoneRemote ? 'Phone library' : (track.private ? 'Private Google Drive' : 'Shared Google Drive')) +
      (sleepMinutes ? ' · Sleep in ' + sleepMinutes + ' min' : '');
    copy.appendChild(name); copy.appendChild(meta);
    btn = document.createElement('button'); btn.className = 'button button-quiet'; btn.textContent = 'Open Now Playing';
    btn.addEventListener('click', function () { setPage('player'); });
    root.appendChild(art); root.appendChild(copy); root.appendChild(btn);
  }
  function renderQueue() {
    renderTrackList('queue', queue);
    $('clear-queue').disabled = !queue.length;
    $('queue-summary').textContent = queue.length + (queue.length === 1 ? ' track in your listening queue.' : ' tracks in your listening queue.');
    renderQueueNowCard();
  }
  function phoneFolderName(track) {
    if (track && track.rootFolder) return String(track.rootFolder);
    var path = String(track && track.folderPath || '');
    return path ? path.split('/')[0] : '';
  }
  function phoneFolderKey(track) {
    return String(track && (track.rootFolderId || track.rootFolder) || phoneFolderName(track));
  }
  function renderLibraryFilters() {
    var root = $('library-folder-filters'), folders = {}, order = [], counts = {}, i, k, track, name, key, button, hadFocus;
    var entries = [], activeButton = null, src, count;
    if (!root) return;
    hadFocus = document.activeElement && document.activeElement.className &&
      String(document.activeElement.className).indexOf('folder-filter-button') !== -1;
    while (root.firstChild) root.removeChild(root.firstChild);
    /* Phone companion folders */
    for (i = 0; i < queue.length; i++) {
      track = queue[i];
      if (!track.phoneRemote) continue;
      name = phoneFolderName(track);
      key = '$' + phoneFolderKey(track);
      if (!name) continue;
      if (!folders[key]) { folders[key] = true; order.push({ value: phoneFolderKey(track), label: name }); counts[key] = 0; }
      counts[key]++;
    }
    for (i = 0; i < order.length; i++) entries.push({ label: order[i].label, value: order[i].value, count: counts['$' + order[i].value] });
    /* Saved public sources */
    for (i = 0; i < publicSources.length; i++) {
      src = publicSources[i];
      count = 0;
      for (k = 0; k < queue.length; k++) if (!queue[k].phoneRemote && queue[k].rootFolderId === src.id) count++;
      entries.push({ label: sourceLabel(src), value: 'pub:' + src.id, count: count });
    }
    if (!entries.length) {
      var heading = $('library-phone-heading');
      if (heading) heading.style.display = 'none';
      root.style.display = 'none';
      libraryFolderFilter = '';
      libraryFilterName = '';
      return;
    }
    var headingRow = $('library-phone-heading');
    if (headingRow) headingRow.style.display = '';
    root.style.display = '';
    function addFilter(label, value, filterCount) {
      var item = document.createElement('button');
      item.type = 'button';
      item.className = 'folder-filter-button' + (libraryFolderFilter === value ? ' active' : '');
      item.textContent = label + (typeof filterCount === 'number' ? ' · ' + filterCount : '');
      item.setAttribute('aria-pressed', libraryFolderFilter === value ? 'true' : 'false');
      item.addEventListener('click', function () {
        libraryFolderFilter = value;
        renderCollections();
      });
      root.appendChild(item);
      return item;
    }
    activeButton = addFilter('All sources', '', null);
    for (i = 0; i < entries.length; i++) {
      button = addFilter(entries[i].label, entries[i].value, entries[i].count);
      if (libraryFolderFilter === entries[i].value) { activeButton = button; libraryFilterName = entries[i].label; }
    }
    if (!libraryFolderFilter) libraryFilterName = '';
    if (hadFocus && activeButton && typeof activeButton.focus === 'function') activeButton.focus();
  }
  function renderCollections() {
    var libraryItems = [], i, track, folderName, pubId;
    $('home-library-count').innerHTML = queue.length + ' <span>TRACKS</span>';
    $('home-stat-favorites').textContent = String(favorites.length);
    $('home-stat-sources').textContent = String(publicSources.length);
    $('home-stat-queue').textContent = String(queue.length);
    $('favorite-summary').textContent = favorites.length + (favorites.length === 1 ? ' saved track.' : ' saved tracks.');
    renderLibraryFilters();
    pubId = libraryFolderFilter.indexOf('pub:') === 0 ? libraryFolderFilter.substring(4) : '';
    for (i = 0; i < queue.length; i++) {
      track = queue[i];
      folderName = track.phoneRemote ? phoneFolderKey(track) : '';
      if (!libraryFolderFilter ||
          (pubId ? (!track.phoneRemote && String(track.rootFolderId || '') === pubId) : folderName === libraryFolderFilter)) {
        libraryItems.push(track);
      }
    }
    $('library-summary').textContent = libraryItems.length + (libraryItems.length === 1 ? ' track' : ' tracks') +
      (libraryFilterName ? ' in ' + libraryFilterName + '.' : ' in your library.');
    renderTrackList('library-list', libraryItems);
    renderTrackList('favorite-list', favorites);
    renderTrackList('home-favorites', favorites.slice(0, 3));
    renderTrackList('home-recent', recent.slice(0, 6));
    $('favorites-play-all').disabled = !favorites.length;
  }
  function renderSearch() {
    var input = $('search-input'), term, results = [], seen = {}, source = queue.concat(favorites), i, key;
    if (!input) return;
    term = input.value.replace(/^\s+|\s+$/g, '').toLowerCase();
    for (i = 0; i < source.length; i++) {
      key = trackKey(source[i]); if (seen[key]) continue; seen[key] = true;
      if (!term || String(source[i].name || '').toLowerCase().indexOf(term) !== -1) results.push(source[i]);
    }
    $('search-hint').textContent = term ? results.length + (results.length === 1 ? ' matching track' : ' matching tracks') : 'Showing music already added to your library or favorites.';
    renderTrackList('search-results', results);
  }
  function trackFormat(track) {
    var mime = String(track && track.mimeType || '').toLowerCase(), m;
    if (mime === 'audio/mpeg' || mime === 'audio/mp3') return 'MP3';
    if (mime === 'audio/mp4' || mime === 'audio/x-m4a') return 'M4A';
    if (mime === 'audio/flac') return 'FLAC';
    if (mime === 'audio/ogg') return 'OGG';
    if (mime === 'audio/opus') return 'OPUS';
    if (mime === 'audio/x-ms-wma') return 'WMA';
    if (mime === 'audio/wav' || mime === 'audio/x-wav') return 'WAV';
    if (mime === 'audio/aiff' || mime === 'audio/x-aiff') return 'AIFF';
    m = String(track && track.name || '').toLowerCase().match(/\.(mp3|m4a|m4b|aac|flac|wav|ogg|oga|opus|wma|aif|aiff|alac|weba|webm|mp4)$/);
    return m ? m[1].replace('aif', 'aiff').substring(0, 4).toUpperCase() : '';
  }
  function updateNpLyricsStrip() {
    var parts = [], i, start, node;
    if (currentTimedLyrics.length) {
      start = lastActiveLyric >= 0 ? lastActiveLyric : 0;
      for (i = 0; i < 3; i++) parts.push(currentTimedLyrics[start + i] ? currentTimedLyrics[start + i].text : '');
    } else if (currentLyrics) {
      parts = ['Lyrics available — open the full view', '', ''];
    } else if (current >= 0 && queue[current]) {
      parts = [currentLyricsSource.indexOf('Reading') === 0 ? 'Reading embedded lyrics…' : 'No embedded lyrics in this file', '', ''];
    } else {
      parts = ['Open the full lyrics view', '', ''];
    }
    for (i = 0; i < 3; i++) {
      node = document.getElementById('np-lyrics-line-' + i);
      if (node) node.textContent = parts[i] || '';
    }
  }
  function updatePlayerUi() {
    var track = current >= 0 && current < queue.length ? queue[current] : null;
    var featured = track || recent[0] || queue[0] || null;
    var title = track ? (track.name || 'Untitled') : 'Nothing playing';
    var subtitle = track ? ((track.phoneRemote || track.phoneRelay) ? 'Phone helper · Google Drive' : (track.private ? 'Private Google Drive' : 'Shared Google Drive')) : 'Choose a track from your library';
    var playText = audio && !audio.paused ? 'Ⅱ' : '▶';
    var liked = track ? isFavorite(track) : false;
    var tone = featured ? coverTone(featured) : 0;
    var initials = featured ? coverInitials(featured) : 'MO';
    var featureTitle = featured ? (featured.name || 'Untitled recording') : 'A room for your music.';
    var featureSubtitle = featured ? (track ? 'Ready when you are. Continue your listening session.' : 'Last in rotation · ' + ((featured.phoneRemote || featured.phoneRelay) ? 'Phone library' : (featured.private ? 'Private Drive' : 'Shared Drive'))) : 'Your Google Drive collection, gathered into one quiet place. Add a track to begin.';
    var art = resolvedArt(track || featured);
    var homeLabel = current >= 0 ? '▶  Resume playback' : '▶  Start listening';
    if ($('home-play').textContent !== homeLabel) $('home-play').textContent = homeLabel;
    $('mini-title').textContent = title; $('mini-subtitle').textContent = subtitle;
    $('now-title').textContent = track ? title : 'Choose your music';
    $('now-subtitle').textContent = track ? subtitle : 'Add a track or connect a library to start listening.';
    $('home-feature-title').textContent = featureTitle;
    $('home-feature-subtitle').textContent = featureSubtitle;
    $('now-art').className = 'player-screen-art sleeve-art sleeve-tone-' + tone + (art ? ' has-embedded-cover' : '');
    $('now-art').style.backgroundImage = art ? "url('" + art + "')" : '';
    $('now-art-mark').textContent = art ? '' : initials;
    $('home-feature-sleeve').className = 'feature-sleeve sleeve-art sleeve-tone-' + tone + (art ? ' has-embedded-cover' : '');
    $('home-feature-sleeve').style.backgroundImage = art ? "url('" + art + "')" : '';
    $('home-feature-mark').textContent = art ? '' : initials;
    $('mini-open').querySelector('.mini-art').className = 'mini-art sleeve-art sleeve-tone-' + tone + (art ? ' has-embedded-cover' : '');
    $('mini-open').querySelector('.mini-art').style.backgroundImage = art ? "url('" + art + "')" : '';
    $('mini-open').querySelector('.mini-art').textContent = art ? '' : initials;
    $('lyrics-track-title').textContent = track ? title : 'Choose a track to view its embedded lyrics.';
    $('lyrics-source').textContent = currentLyricsSource;
    $('lyrics-art').className = 'lyrics-art sleeve-art sleeve-tone-' + tone + (art ? ' has-embedded-cover' : '');
    $('lyrics-art').style.backgroundImage = art ? "url('" + art + "')" : '';
    $('lyrics-art-mark').textContent = art ? '' : initials;
    updateNpLyricsStrip();
    renderLyrics();
    $('now-source').textContent = track ? ((track.phoneRemote || track.phoneRelay) ? 'PHONE GOOGLE DRIVE' : (track.private ? 'PRIVATE GOOGLE DRIVE' : 'SHARED GOOGLE DRIVE')) : 'YOUR DRIVE LIBRARY';
    var fmt = track ? trackFormat(track) : '', fmtNode = $('now-format');
    if (fmtNode) {
      if (fmt) { fmtNode.style.display = ''; fmtNode.textContent = fmt; }
      else fmtNode.style.display = 'none';
    }
    $('play-pause').textContent = playText; $('full-play-pause').textContent = playText;
    $('play-pause').setAttribute('aria-label', audio && !audio.paused ? 'Pause' : 'Play');
    $('full-play-pause').setAttribute('aria-label', audio && !audio.paused ? 'Pause' : 'Play');
    $('mini-like').textContent = liked ? '♥' : '♡';
    $('mini-like').className = 'icon-button' + (liked ? ' liked' : '');
    $('full-like').textContent = liked ? '♥  Remove from favorites' : '♡  Add to favorites';
    $('shuffle-queue').textContent = shuffleOn ? 'SHUFFLE ON' : 'SHUFFLE';
    $('full-shuffle').textContent = shuffleOn ? 'Shuffle on' : 'Shuffle off';
    $('repeat-queue').textContent = repeatMode === 1 ? 'REPEAT ALL' : (repeatMode === 2 ? 'REPEAT ONE' : 'REPEAT OFF');
    $('full-repeat').textContent = repeatMode === 1 ? 'Repeat all' : (repeatMode === 2 ? 'Repeat one' : 'Repeat off');
    $('full-sleep').textContent = sleepMinutes ? ('Sleep · ' + sleepMinutes + ' min') : 'Sleep off';
    $('sleep-chip').style.display = sleepMinutes ? '' : 'none';
    $('mini-shuffle').textContent = shuffleOn ? 'SHF ON' : 'SHF';
    $('mini-repeat').textContent = repeatMode === 1 ? 'RPT ALL' : (repeatMode === 2 ? 'RPT ONE' : 'RPT');
    $('mini-sleep').textContent = sleepMinutes ? ('SLP ' + sleepMinutes) : 'SLP';
    updateAmbientBackdrop(track);
    syncBodyClass();
  }
  function updateAmbientBackdrop(track) {
    /* Spotify-style scene: blurred cover art when the file has it, otherwise a
       cinematic per-song gradient scene seeded from the track's sleeve tone. */
    var backdrop = $('now-ambient'), artLayer = $('now-ambient-art'), glowLayer = $('now-ambient-glow');
    var art, tone;
    if (!backdrop || !glowLayer) return;
    art = track ? resolvedArt(track) : '';
    tone = coverTone(track || { name: 'mornye' });
    glowLayer.className = 'ambient-glow ambient-tone-' + tone;
    if (art) {
      if (artLayer.getAttribute('data-src') !== art) {
        artLayer.style.backgroundImage = "url('" + art + "')";
        artLayer.setAttribute('data-src', art);
      }
      backdrop.className = 'ambient-backdrop has-art';
    } else {
      artLayer.style.backgroundImage = '';
      artLayer.removeAttribute('data-src');
      backdrop.className = 'ambient-backdrop';
    }
  }
  function renderUpNext() {
    var root = $('up-next-list'), start = current >= 0 ? current + 1 : 0, count = 0, i, row, button, index, copy, name, source, item, art, cachedCover, action;
    if (!root) return;
    while (root.firstChild) root.removeChild(root.firstChild);
    for (i = start; i < queue.length && count < 6; i++) {
      item = queue[i]; count++;
      row = document.createElement('div');
      row.className = 'up-next-row';
      row.setAttribute('data-qindex', i);
      button = document.createElement('button'); button.className = 'up-next-item';
      index = document.createElement('span'); index.className = 'up-next-index'; index.textContent = (count < 10 ? '0' : '') + count;
      cachedCover = coverCache[trackKey(item)] || trackArtUrl(item);
      art = document.createElement('span');
      art.className = 'up-next-art sleeve-art sleeve-tone-' + coverTone(item) + (cachedCover ? ' has-embedded-cover' : '');
      art.style.backgroundImage = cachedCover ? "url('" + cachedCover + "')" : '';
      if (!cachedCover) art.textContent = coverInitials(item);
      copy = document.createElement('span'); copy.className = 'up-next-copy';
      name = document.createElement('span'); name.className = 'up-next-name'; name.textContent = item.name || 'Untitled';
      source = document.createElement('span'); source.className = 'up-next-source';
      source.textContent = item.phoneRemote ? 'PHONE LIBRARY' : (item.private ? 'PRIVATE DRIVE' : 'SHARED DRIVE');
      copy.appendChild(name); copy.appendChild(source); button.appendChild(index); button.appendChild(art); button.appendChild(copy);
      button.addEventListener('click', (function (at) { return function () { play(at); }; }(i)));
      row.appendChild(button);
      action = document.createElement('button');
      action.type = 'button'; action.className = 'up-next-action play-next'; action.textContent = '+▶';
      action.title = 'Play next'; action.setAttribute('aria-label', 'Play next');
      action.addEventListener('click', (function (at) { return function () { playNextTrack(queue[at]); }; }(i)));
      row.appendChild(action);
      action = document.createElement('button');
      action.type = 'button'; action.className = 'up-next-action move'; action.textContent = '↑';
      action.title = 'Move up in queue'; action.setAttribute('aria-label', 'Move up in queue');
      action.addEventListener('click', (function (at) { return function () { moveQueueTrack(at, -1); }; }(i)));
      row.appendChild(action);
      action = document.createElement('button');
      action.type = 'button'; action.className = 'up-next-action move'; action.textContent = '↓';
      action.title = 'Move down in queue'; action.setAttribute('aria-label', 'Move down in queue');
      action.addEventListener('click', (function (at) { return function () { moveQueueTrack(at, 1); }; }(i)));
      row.appendChild(action);
      root.appendChild(row);
    }
    $('up-next-count').textContent = count + (count === 1 ? ' track after this' : ' tracks after this');
    if (!count) {
      var empty = document.createElement('div'); empty.className = 'empty-state';
      empty.textContent = queue.length ? 'You are at the end of the queue.' : 'Add tracks to your queue.';
      root.appendChild(empty);
    }
  }
  function render() { renderQueue(); renderCollections(); renderSearch(); renderUpNext(); updatePlayerUi(); }
  function setPage(nextPage, skipStack) {
    var pages = document.querySelectorAll('.page'), navs = document.querySelectorAll('.nav-button'), i, base;
    var mini = document.querySelector('.mini-player'), node = document.activeElement, focusInMini = false;
    while (node) { if (node === mini) { focusInMini = true; break; } node = node.parentNode; }
    if (!skipStack && nextPage !== page) navStack.push(page);
    if (navStack.length > 30) navStack.shift();
    page = nextPage;
    for (i = 0; i < pages.length; i++) pages[i].className = pages[i].id === 'page-' + page ? 'page active' : 'page';
    for (i = 0; i < navs.length; i++) {
      base = 'nav-button' + (navs[i].className.indexOf('nav-settings') !== -1 ? ' nav-settings' : '');
      navs[i].className = navs[i].getAttribute('data-page') === page ? base + ' active' : base;
    }
    var titles = { home: 'Home', search: 'Search', library: 'Your Library', favorites: 'Favorites', queue: 'Play Queue', player: 'Now Playing', lyrics: 'Lyrics', settings: 'Settings' };
    $('page-title').textContent = titles[page] || 'Mornye Music';
    $('page-eyebrow').textContent = page === 'home' ? 'YOUR MUSIC SPACE' : (page === 'settings' ? 'PREFERENCES & CONNECTIONS' : (page === 'lyrics' ? 'LISTEN WITH THE WORDS' : 'MORNYE MUSIC'));
    syncBodyClass();
    if (page === 'search') window.setTimeout(function () { $('search-input').focus(); }, 40);
    if (page === 'player' && focusInMini) window.setTimeout(function () { if ($('full-play-pause')) $('full-play-pause').focus(); }, 60);
    if (page === 'lyrics') highlightActiveLyric(true);
  }
  function driveLinkInfo(value) {
    var s = String(value || '').replace(/^\s+|\s+$/g, ''), m, resource = '';
    m = s.match(/[?&]resourcekey=([^&#]+)/i);
    if (m) resource = decodeURIComponent(m[1].replace(/\+/g, '%20'));
    if (/^[A-Za-z0-9_-]{10,}$/.test(s)) return { id: s, resourceKey: resource };
    m = s.match(/\/(?:file\/d|folders|d)\/([A-Za-z0-9_-]+)/);
    if (!m) m = s.match(/[?&]id=([A-Za-z0-9_-]+)/);
    return m ? { id: m[1], resourceKey: resource, type: /\/folders\//i.test(s) ? 'folder' : 'file', url: s } : null;
  }
  function idFrom(value) {
    var info = driveLinkInfo(value);
    return info ? info.id : null;
  }
  function addPublicFile(info, done) {
    var id = info.id, headers = {}, fallbackName = info.name || ('Drive track ' + id.substring(0, 8));
    if (info.resourceKey) headers['X-Goog-Drive-Resource-Keys'] = id + '/' + info.resourceKey;
    if (!publicApiKey) {
      done(null, { id: id, name: fallbackName, private: false, resourceKey: info.resourceKey || '' });
      return;
    }
    var url = 'https://www.googleapis.com/drive/v3/files/' + encodeURIComponent(id) +
      '?fields=' + encodeURIComponent('id,name,mimeType,resourceKey,webContentLink,thumbnailLink') + '&key=' + encodeURIComponent(publicApiKey);
    request('GET', url, null, function (status, data) {
      if (status >= 200 && status < 300 && data && data.id) {
        done(null, {
          id: id, name: data.name || fallbackName, private: false,
          resourceKey: data.resourceKey || info.resourceKey || '', mimeType: data.mimeType || '',
          webContentLink: data.webContentLink || '', thumbnailLink: data.thumbnailLink || ''
        });
        return;
      }
      var reason = (data && (data.error_description || (data.error && (data.error.message || data.error)))) ||
        (status === 0 ? 'The TV browser could not reach Google Drive directly. Check network access and CORS/resource-key support on this firmware.' : 'Google Drive rejected this public file link.');
      done('Drive metadata lookup failed (HTTP ' + status + '): ' + reason, null);
    }, headers);
  }
  function addPublicOne() {
    var info = driveLinkInfo($('file-url').value);
    if (!info) { say('Paste a valid Google Drive file link.', true); return; }
    publicApiKey = $('api-key').value.replace(/^\s+|\s+$/g, '');
    try { localStorage.setItem('mornye.webos.public_api_key', publicApiKey); } catch (e) {}
    addPublicFile(info, function (error, track) {
      if (error) say(error, true);
      if (track) {
        addTracks([track]);
        registerPublicSource(track.id, 'file', track.name || '', info.resourceKey || '', 1);
      }
      $('file-url').value = '';
    });
  }
  function listFolder(folderInfo, done) {
    var pending = [folderInfo], visited = {}, tracks = [], count = 0;
    var scannedFiles = 0, finished = false, activeRequest = null, scanTimer, folderArt = {};
    function finish(error) {
      var t, art;
      if (finished) return;
      finished = true;
      if (scanTimer) clearTimeout(scanTimer);
      if (!error) {
        for (t = 0; t < tracks.length; t++) {
          art = folderArt[tracks[t].folderId] || folderArt[folderInfo.id];
          if (art) { tracks[t].folderArtId = art.id; tracks[t].folderArtKey = art.resourceKey || ''; }
        }
      }
      done(error, tracks);
    }
    scanTimer = window.setTimeout(function () {
      finish('The public folder scan timed out after two minutes. Check Google Drive sharing and the TV network connection.');
      if (activeRequest) activeRequest.abort();
    }, 120000);
    function nextFolder() {
      if (finished) return;
      if (!pending.length || tracks.length >= 500 || count >= 40) { finish(null); return; }
      var folder = pending.shift(), pageToken = '', seenPageTokens = {};
      if (visited[folder.id]) { nextFolder(); return; }
      visited[folder.id] = true; count++;
      say('Scanning public Drive directly… folder ' + count + ' · ' + tracks.length + ' audio tracks found');
      nextPage(folder);
      function nextPage(currentFolder) {
        if (finished) return;
        var query = "'" + currentFolder.id + "' in parents and trashed = false";
        var url = 'https://www.googleapis.com/drive/v3/files?q=' + encodeURIComponent(query) +
          '&fields=' + encodeURIComponent('nextPageToken,files(id,name,mimeType,resourceKey,webContentLink,thumbnailLink)') +
          '&pageSize=100&spaces=drive&supportsAllDrives=true&includeItemsFromAllDrives=true&key=' + encodeURIComponent(publicApiKey);
        var headers = {};
        if (currentFolder.resourceKey) headers['X-Goog-Drive-Resource-Keys'] = currentFolder.id + '/' + currentFolder.resourceKey;
        if (pageToken) url += '&pageToken=' + encodeURIComponent(pageToken);
        activeRequest = request('GET', url, null, function (status, data) {
          var i, item, message, listed;
          if (finished) return;
          if (status < 200 || status >= 300) {
            message = data && (data.error_description || (data.error && (data.error.message || data.error)));
            finish('Google Drive folder request failed (HTTP ' + status + '): ' +
              (message || (status === 0 ? 'The TV browser could not reach Google Drive. This firmware may block the required CORS/resource-key request.' : 'Check the API key, folder sharing and resource key.')));
            return;
          }
          listed = data.files || [];
          scannedFiles += listed.length;
          for (i = 0; i < listed.length; i++) {
            item = listed[i];
            if (item.mimeType === 'application/vnd.google-apps.folder') {
              pending.push({ id: item.id, resourceKey: item.resourceKey || '' });
            } else if ((item.mimeType && item.mimeType.indexOf('audio/') === 0) || EXT.test(item.name || '')) {
              tracks.push({
                id: item.id, name: item.name || 'Untitled', private: false,
                resourceKey: item.resourceKey || '', mimeType: item.mimeType || '',
                webContentLink: item.webContentLink || '', thumbnailLink: item.thumbnailLink || '',
                folderId: currentFolder.id,
                rootFolderId: folderInfo.id || '', rootFolder: folderInfo.label || ''
              });
            } else if (item.mimeType && item.mimeType.indexOf('image/') === 0 &&
              FOLDER_ART.test(item.name || '') && !folderArt[currentFolder.id]) {
              folderArt[currentFolder.id] = { id: item.id, resourceKey: item.resourceKey || '' };
            }
          }
          pageToken = data.nextPageToken || '';
          if (pageToken && tracks.length < 500) {
            if (seenPageTokens[pageToken]) { finish('Google Drive returned a repeated page token. Please retry the folder scan.'); return; }
            seenPageTokens[pageToken] = true;
            say('Scanning public Drive directly… ' + scannedFiles + ' files checked · ' + tracks.length + ' audio tracks found');
            nextPage(currentFolder);
          } else nextFolder();
        }, headers);
      }
    }
    if (!publicApiKey) { finish('Enter the Google Drive API key in Settings before loading public folders.'); return; }
    nextFolder();
  }
  function connectPublicFolder() {
    var folderInfo = driveLinkInfo($('folder-url').value);
    publicApiKey = $('api-key').value.replace(/^\s+|\s+$/g, '');
    if (!folderInfo) { say('Paste a public Google Drive folder link first.', true); return; }
    if (!publicApiKey) {
      say('Add your Google API key in Settings first, then load the folder.', true);
      setPage('settings');
      window.setTimeout(function () { $('api-key').focus(); }, 60);
      return;
    }
    try {
      localStorage.setItem('mornye.webos.public_api_key', publicApiKey);
      localStorage.setItem('mornye.webos.folder', $('folder-url').value);
    } catch (e) {}
    $('connect').disabled = true;
    say('Scanning the public Google Drive folder directly from this TV…');
    listFolder(folderInfo, function (error, tracks) {
      $('connect').disabled = false;
      if (error) {
        registerPublicSource(folderInfo.id, 'folder', folderInfo.label || '', folderInfo.resourceKey || '', 0, true);
        say(error, true); return;
      }
      if (!tracks.length) {
        registerPublicSource(folderInfo.id, 'folder', folderInfo.label || '', folderInfo.resourceKey || '', 0);
        say('Folder scan finished, but no supported audio files were found. Supported types include FLAC, MP3, M4A/AAC, WAV, OGG/Opus, WMA and AIFF.', true);
        return;
      }
      registerPublicSource(folderInfo.id, 'folder', folderInfo.label || '', folderInfo.resourceKey || '', tracks.length);
      fetchDriveName(folderInfo.id, folderInfo.resourceKey || '', function (name) { applySourceLabel(folderInfo.id, name); });
      addTracks(tracks);
      say('Loaded ' + tracks.length + ' public audio tracks. The folder is saved and refreshed on startup.');
    });
  }
  function fetchDriveName(id, resourceKey, done) {
    if (!publicApiKey || !id) { done(''); return; }
    var headers = {};
    if (resourceKey) headers['X-Goog-Drive-Resource-Keys'] = id + '/' + resourceKey;
    request('GET', 'https://www.googleapis.com/drive/v3/files/' + encodeURIComponent(id) +
      '?fields=name&key=' + encodeURIComponent(publicApiKey), null, function (status, data) {
        done(status >= 200 && status < 300 && data && data.name ? String(data.name) : '');
      }, headers);
  }
  function applySourceLabel(id, label) {
    var i;
    if (!id || !label) return;
    for (i = 0; i < publicSources.length; i++) if (publicSources[i].id === id) {
      if (!publicSources[i].label || publicSources[i].label.indexOf('Shared ') === 0) {
        publicSources[i].label = String(label).substring(0, 60);
        savePublicSources(); renderPublicSources(); renderLibraryFilters();
      }
      return;
    }
  }
  function importPublicSources() {
    var button = $('phone-public-import');
    if (button) button.disabled = true;
    $('phone-config-status').className = 'auth-note';
    $('phone-config-status').textContent = 'Pairing to import public file and folder links…';
    pairPhoneHelper(function (pairError, baseUrl, token) {
      if (pairError) {
        if (button) button.disabled = false;
        $('phone-config-status').className = 'auth-note error';
        $('phone-config-status').textContent = pairError;
        say(pairError, true);
        return;
      }
      request('GET', baseUrl + '/api/public-sources', null, function (status, data) {
        if (button) button.disabled = false;
        if (status < 200 || status >= 300) {
          var error = (data && (data.error_description || data.error)) || 'Could not read the public source list (' + status + ').';
          $('phone-config-status').className = 'auth-note error';
          $('phone-config-status').textContent = error;
          say(error, true);
          return;
        }
        var sources = data.sources || [], fresh = [], i, entry;
        if (!sources.length) {
          $('phone-config-status').textContent = 'No valid public Drive links were saved in the companion yet. Add one file or folder URL per line and save it there.';
          return;
        }
        if (data.apiKey) {
          publicApiKey = data.apiKey;
          $('api-key').value = publicApiKey;
          saveSettings();
        }
        for (i = 0; i < sources.length; i++) {
          if (!sources[i] || !sources[i].id) continue;
          entry = registerPublicSource(sources[i].id, sources[i].type,
            sources[i].name || sources[i].label || '', sources[i].resourceKey || '', 0, true);
          fresh.push(entry);
        }
        $('phone-config-status').textContent = 'Imported ' + fresh.length + ' public source(s). Scanning them directly from this TV…';
        say('Public source catalog imported. The helper can now be stopped.');
        scanImportedSources(fresh, 0, 0);
      }, { 'Authorization': 'Bearer ' + token });
    });
  }
  function scanImportedSources(list, index, added) {
    if (index >= list.length) {
      $('phone-config-status').className = 'auth-note';
      $('phone-config-status').textContent = 'Public library imported · ' + added + ' audio track' + (added === 1 ? '' : 's') +
        ' loaded. Public browsing and playback now run directly from this TV.';
      say('Public library import finished: ' + added + ' audio track' + (added === 1 ? '' : 's') + ' loaded. The helper is no longer needed.');
      return;
    }
    scanSource(list[index], false, function (newTracks, error) {
      if (error && error.message) {
        $('phone-config-status').className = 'auth-note error';
        $('phone-config-status').textContent = 'Could not load ' + sourceLabel(list[index]) + ': ' + error.message;
      }
      scanImportedSources(list, index + 1, added + (newTracks || 0));
    });
  }

  function addPublicSourceFromSettings() {
    var info = driveLinkInfo($('public-add-url').value), type;
    publicApiKey = $('api-key').value.replace(/^\s+|\s+$/g, '');
    if (!info) { say('Paste a public Google Drive folder or file link.', true); return; }
    if (!publicApiKey) {
      say('Add your Google API key in the Google Drive card first, then add the source.', true);
      window.setTimeout(function () { $('api-key').focus(); }, 60);
      return;
    }
    try { localStorage.setItem('mornye.webos.public_api_key', publicApiKey); } catch (e) {}
    type = info.type === 'folder' ? 'folder' : 'file';
    say('Adding the ' + (type === 'folder' ? 'shared folder' : 'public file') + '…');
    if (type === 'folder') {
      listFolder(info, function (error, tracks) {
        if (error) { registerPublicSource(info.id, 'folder', '', info.resourceKey || '', 0, true); say(error, true); return; }
        registerPublicSource(info.id, 'folder', '', info.resourceKey || '', tracks.length);
        fetchDriveName(info.id, info.resourceKey || '', function (name) { applySourceLabel(info.id, name); });
        if (tracks.length) addTracks(tracks);
        else say('The folder has no supported audio files yet. It stays saved and is rescanned at startup.', true);
        $('public-add-url').value = '';
      });
    } else {
      addPublicFile(info, function (error, track) {
        if (error) { registerPublicSource(info.id, 'file', '', info.resourceKey || '', 0, true); say(error, true); return; }
        registerPublicSource(track.id, 'file', track.name || '', info.resourceKey || '', 1);
        addTracks([track]);
        $('public-add-url').value = '';
      });
    }
  }
  function showDeviceSignIn(verify, userCode) {
    var root = $('private-auth'), layout, qrFrame, qr, copy, heading, instruction, code, url, note;
    root.className = 'auth-note signin-active';
    while (root.firstChild) root.removeChild(root.firstChild);
    layout = document.createElement('div'); layout.className = 'signin-layout';
    qrFrame = document.createElement('div'); qrFrame.className = 'signin-qr-frame';
    qr = document.createElement('img');
    qr.alt = 'QR code to open Google device sign-in on another device';
    qr.src = 'https://api.qrserver.com/v1/create-qr-code/?size=220x220&margin=4&data=' + encodeURIComponent(verify);
    qr.onerror = function () {
      qrFrame.className = 'signin-qr-frame signin-qr-error';
      qrFrame.textContent = 'QR unavailable. Open the Google URL shown beside this panel.';
    };
    qrFrame.appendChild(qr);
    copy = document.createElement('div'); copy.className = 'signin-copy';
    heading = document.createElement('strong'); heading.className = 'signin-heading';
    heading.textContent = 'Finish sign-in on another device';
    instruction = document.createElement('p'); instruction.className = 'signin-instruction';
    instruction.textContent = 'Open the Google verification page on any phone or computer, enter the code below and approve access. This TV connects directly to Google; no Mornye phone helper is needed.';
    code = document.createElement('div'); code.className = 'signin-code'; code.textContent = userCode || 'Code unavailable';
    url = document.createElement('div'); url.className = 'signin-url'; url.textContent = verify;
    note = document.createElement('div'); note.className = 'signin-note';
    note.textContent = 'Keep this TV on. It will connect automatically after Google approves the request.';
    copy.appendChild(heading); copy.appendChild(instruction); copy.appendChild(code); copy.appendChild(url); copy.appendChild(note);
    layout.appendChild(qrFrame); layout.appendChild(copy); root.appendChild(layout);
  }
  function showDeviceSignInMessage(message) {
    var root = $('private-auth');
    root.className = 'auth-note';
    root.textContent = message;
  }

  function googleErrorMessage(stage, status, data) {
    var code = data && data.error ? String(data.error) : 'network_error';
    var detail = data && data.error_description ? String(data.error_description) : '';
    var message;
    if (status === 0) {
      return 'This TV could not reach Google OAuth directly (network, TLS or browser CORS error). Check the TV date/time and network. Sign-in no longer requires a phone helper; the helper remains an optional workaround for older firmware.';
    }
    message = 'Google ' + stage + ' failed (HTTP ' + status + ', ' + code + ')' + (detail ? ': ' + detail : '.');
    if (code === 'invalid_client' || code === 'unauthorized_client') {
      message += ' Use an OAuth client whose application type is “TVs and Limited Input devices”. Check that the client ID and secret belong to the same client.';
    } else if (code === 'invalid_request') {
      message += stage.indexOf('device-code') >= 0 ?
        ' The TV sent client_id and scope. Check that the client ID is complete and that the requested scope is https://www.googleapis.com/auth/drive.file.' :
        ' Check client_id, client_secret, device_code and grant_type. Request a fresh device code and do not reuse an expired code.';
    } else if (code === 'invalid_scope') {
      message += ' Device sign-in only supports approved limited-input scopes; Mornye requests drive.file.';
    } else if (code === 'expired_token' || code === 'access_denied' || code === 'invalid_grant') {
      message += ' Request a new device code and approve it before it expires.';
    } else if (code === 'admin_policy_enforced' || code === 'org_internal') {
      message += ' Check your Google account or Workspace administrator policies for this OAuth app.';
    }
    return message;
  }

  function needsHelperRePair(status, data) {
    var message = data && data.error ? String(data.error).toLowerCase() : '';
    return status === 401 && (
      message.indexOf('pair the tv with the phone helper first') >= 0 ||
      message.indexOf('pair the tv with the current phone') >= 0
    );
  }

  function connectPrivateDrive() {
    saveSettings();
    if (!/^[^\s@]+@?[^\s]*\.apps\.googleusercontent\.com$/.test(clientId)) {
      say('Enter the complete Google OAuth client ID ending in .apps.googleusercontent.com.', true);
      showDeviceSignInMessage('The TV OAuth client ID is missing or incomplete. Use a “TVs and Limited Input devices” client.');
      return;
    }
    if (!tvClientSecret) {
      say('Enter the client secret that belongs to this TV OAuth client.', true);
      showDeviceSignInMessage('The TV OAuth client secret is required when polling Google for the sign-in token.');
      return;
    }
    if (pollTimer) { clearTimeout(pollTimer); pollTimer = null; }
    authDeviceCode = '';
    say('Requesting a Google sign-in code directly from this TV…');
    showDeviceSignInMessage('Connecting directly to Google. No phone or PC helper is required.');
    request('POST', DEVICE_CODE,
      formEncode({ client_id: clientId, scope: DRIVE_FILE_SCOPE }),
      function (status, data) {
        if (status < 200 || status >= 300 || !data.device_code) {
          var reason = googleErrorMessage('device-code request', status, data);
          showDeviceSignInMessage(reason);
          say(reason, true);
          return;
        }
        authDeviceCode = data.device_code;
        var verify = data.verification_url || data.verification_uri || 'https://www.google.com/device';
        showDeviceSignIn(verify, data.user_code || '');
        say('Waiting for Google approval…');
        pollToken(data.interval || 5, data.expires_in || 1800);
      });
  }

  function pollToken(interval, remaining) {
    if (pollTimer) clearTimeout(pollTimer);
    if (remaining <= 0) {
      showDeviceSignInMessage('This Google sign-in code expired. Select Connect Google Drive to request a fresh code.');
      say('Google sign-in code expired. Connect again.', true);
      return;
    }
    pollTimer = setTimeout(function () {
      pollTimer = null;
      request('POST', TOKEN_URL, formEncode({
        client_id: clientId,
        client_secret: tvClientSecret,
        device_code: authDeviceCode,
        grant_type: DEVICE_GRANT
      }), function (status, data) {
        if (data.access_token) {
          accessToken = data.access_token;
          refreshToken = data.refresh_token || '';
          expiresAt = new Date().getTime() + (parseInt(data.expires_in || '3600', 10) * 1000);
          saveTokens();
          showDeviceSignInMessage('Google account connected. Choose audio files from your private Drive. This TV is signed in directly.');
          say('Private Google Drive connected.');
          return;
        }
        if (data.error === 'authorization_pending') { pollToken(interval, remaining - interval); return; }
        if (data.error === 'slow_down') { pollToken(interval + 5, remaining - interval - 5); return; }
        if (status === 0 || status >= 500) {
          say('Temporary network issue while checking Google sign-in. Retrying…');
          pollToken(interval + 2, remaining - interval);
          return;
        }
        var reason = googleErrorMessage('device-token polling', status, data);
        showDeviceSignInMessage(reason);
        say(reason, true);
      });
    }, interval * 1000);
  }
  function withToken(done) {
    if (accessToken && expiresAt > new Date().getTime() + 60000) {
      done(null, accessToken);
      return;
    }
    if (!refreshToken) {
      done('Connect your private Google Drive account first.');
      return;
    }
    request('POST', TOKEN_URL, formEncode({
      client_id: clientId,
      client_secret: tvClientSecret,
      refresh_token: refreshToken,
      grant_type: 'refresh_token'
    }), function (status, data) {
      if (status >= 200 && status < 300 && data.access_token) {
        accessToken = data.access_token;
        expiresAt = new Date().getTime() + (parseInt(data.expires_in || '3600', 10) * 1000);
        saveTokens();
        done(null, accessToken);
      } else {
        var refreshError = googleErrorMessage('refresh-token request', status, data);
        if (data && (data.error === 'invalid_grant' || data.error === 'invalid_token')) {
          accessToken = '';
          refreshToken = '';
          expiresAt = 0;
          saveTokens();
        }
        done(refreshError);
      }
    });
  }

  function loadPicker(done) {
    if (pickerReady && window.google && window.google.picker) { done(); return; }
    if (pickerLoading) { setTimeout(function () { loadPicker(done); }, 500); return; }
    pickerLoading = true;
    var script = document.createElement('script');
    script.type = 'text/javascript';
    script.src = 'https://apis.google.com/js/api.js';
    script.onload = function () {
      if (!window.gapi || !window.gapi.load) { pickerLoading = false; done('Google Picker library did not load.'); return; }
      window.gapi.load('picker', { callback: function () {
        pickerReady = !!(window.google && window.google.picker);
        pickerLoading = false;
        done(pickerReady ? null : 'Google Picker is not supported by this TV browser.');
      }});
    };
    script.onerror = function () { pickerLoading = false; done('Could not load Google Picker. Check TV internet access.'); };
    document.getElementsByTagName('head')[0].appendChild(script);
  }
  function openPrivatePicker() {
    saveSettings();
    if (!publicApiKey || !projectNumber) { say('Add the Google API key and Cloud project number in Settings first.', true); return; }
    withToken(function (error, token) {
      if (error) { say(error, true); return; }
      loadPicker(function (loadError) {
        if (loadError) { say(loadError, true); return; }
        try {
          var picker = new google.picker.PickerBuilder();
          var view = new google.picker.DocsView(google.picker.ViewId.DOCS);
          view.setMimeTypes(AUDIO_MIME);
          view.setIncludeFolders(false);
          view.setMode(google.picker.DocsViewMode.LIST);
          picker.addView(view);
          picker.enableFeature(google.picker.Feature.MULTISELECT_ENABLED);
          picker.setOAuthToken(token);
          picker.setDeveloperKey(publicApiKey);
          picker.setAppId(projectNumber);
          picker.setTitle('Choose music from Google Drive');
          picker.setCallback(function (data) {
            var action = data[google.picker.Response.ACTION];
            var docs = data[google.picker.Response.DOCUMENTS] || [];
            var picked = [], i, doc;
            if (action !== google.picker.Action.PICKED) return;
            for (i = 0; i < docs.length; i++) {
              doc = docs[i];
              picked.push({ id: doc[google.picker.Document.ID], name: doc[google.picker.Document.NAME] || 'Drive audio', private: true });
            }
            addTracks(picked);
          });
          picker.build().setVisible(true);
        } catch (e) { say('Could not open Google Picker: ' + e.message, true); }
      });
    });
  }
  function signOut() {
    if (pollTimer) { clearTimeout(pollTimer); pollTimer = null; }
    authDeviceCode = '';
    if ((accessToken || refreshToken) && phoneSessionToken && phoneSessionUrl) {
      request('POST', phoneSessionUrl + '/api/google/revoke', formEncode({ token: refreshToken || accessToken }), null, { 'Authorization': 'Bearer ' + phoneSessionToken });
    }
    accessToken = ''; refreshToken = ''; expiresAt = 0;
    var kept = [], qi;
    for (qi = 0; qi < queue.length; qi++) if (!queue[qi].private) kept.push(queue[qi]);
    queue = kept; saveQueue(); render();
    try {
      localStorage.removeItem('mornye.drive.access_token');
      localStorage.removeItem('mornye.drive.refresh_token');
      localStorage.removeItem('mornye.drive.expires_at');
    } catch (e) {}
    updateAuthUi();
    say('Private Drive disconnected.');
  }
  function formatTime(value) {
    if (!isFinite(value) || value < 0) value = 0;
    return Math.floor(value / 60) + ':' + ('0' + Math.floor(value % 60)).slice(-2);
  }
  function play(index) {
    if (index < 0 || index >= queue.length) return;
    current = index;
    var track = queue[index], i, key = trackKey(track);
    currentCoverDataUrl = ''; currentLyrics = ''; currentLyricsSource = 'Reading embedded audio tags…';
    currentTimedLyrics = []; lastActiveLyric = -1; metadataLoadingKey = key;
    renderLyrics();
    for (i = recent.length - 1; i >= 0; i--) if (trackKey(recent[i]) === key) recent.splice(i, 1);
    recent.unshift(savedTrackReference(track));
    if (recent.length > 30) recent.length = 30;
    saveCollections();
    render();
    retryingPrivate = false;
    publicFallbackAttempted = false;
    if (!track.private && !track.phoneRemote && !track.phoneRelay) loadEmbeddedMetadata(track);

    if (track.phoneRemote) {
      pairPhoneHelper(function (pairError, baseUrl, token) {
        if (pairError) { say(pairError, true); return; }
        var streamUrl;
        track.phoneUrl = baseUrl;
        track.phoneToken = token;
        saveQueue();
        if (track.phoneRelay) {
          streamUrl = baseUrl + '/api/drive/public/audio/' + encodeURIComponent(track.id) +
            '?session=' + encodeURIComponent(token) + '&key=' + encodeURIComponent(track.apiKey);
          if (track.resourceKey) streamUrl += '&resourcekey=' + encodeURIComponent(track.resourceKey);
        } else {
          streamUrl = baseUrl + '/api/audio/' + encodeURIComponent(track.id) +
            '?session=' + encodeURIComponent(token);
        }
        startAudio(track, streamUrl);
        readPhoneEmbedded(track, streamUrl);
      });
    } else if (track.private) {
      withToken(function (error, token) {
        if (error) { say(error, true); return; }
        readEmbeddedBytes(track, token);
        startAudio(track, 'https://www.googleapis.com/drive/v3/files/' +
          encodeURIComponent(track.id) + '?alt=media&access_token=' + encodeURIComponent(token));
      });
    } else {
      playPublicTrack(track);
    }
    /* Warm the up-next cover quietly so artwork is ready on legacy TVs without extra UI churn. */
    window.setTimeout(function () {
      if (current >= 0 && queue[current] && trackKey(queue[current]) === key) prefetchUpNextCover();
    }, 1800);
  }

  function playPublicTrack(track) {
    var legacyUrl = 'https://drive.google.com/uc?export=download&id=' + encodeURIComponent(track.id);
    if (track.resourceKey) legacyUrl += '&resourcekey=' + encodeURIComponent(track.resourceKey);

    /*
     * Keep the original, previously working Drive URL as the primary route.
     * Only try webContentLink after the TV reports that the first stream failed.
     */
    publicFallbackAttempted = false;
    startAudio(track, legacyUrl);
  }

  function getPublicWebContentLink(track, done) {
    if (track.webContentLink) { done(null, track.webContentLink); return; }
    if (!publicApiKey) {
      done('No Drive API key is saved for the alternate stream lookup.', null);
      return;
    }
    var headers = {};
    if (track.resourceKey) headers['X-Goog-Drive-Resource-Keys'] = track.id + '/' + track.resourceKey;
    var url = 'https://www.googleapis.com/drive/v3/files/' + encodeURIComponent(track.id) +
      '?fields=' + encodeURIComponent('id,webContentLink,resourceKey') + '&key=' + encodeURIComponent(publicApiKey);
    request('GET', url, null, function (status, data) {
      if (status >= 200 && status < 300 && data && data.webContentLink) {
        track.webContentLink = data.webContentLink;
        track.resourceKey = data.resourceKey || track.resourceKey || '';
        saveQueue();
        done(null, track.webContentLink);
      } else {
        var detail = data && (data.error_description || (data.error && (data.error.message || data.error)));
        done('HTTP ' + status + ': ' + (detail || 'Google did not return a browser download URL.'), null);
      }
    }, headers);
  }

  function readU32BE(bytes, at) {
    return (((bytes[at] << 24) >>> 0) + (bytes[at + 1] << 16) + (bytes[at + 2] << 8) + bytes[at + 3]) >>> 0;
  }
  function readU32LE(bytes, at) {
    return (((bytes[at + 3] << 24) >>> 0) + (bytes[at + 2] << 16) + (bytes[at + 1] << 8) + bytes[at]) >>> 0;
  }
  function readSynchsafe(bytes, at) {
    return ((bytes[at] & 127) << 21) | ((bytes[at + 1] & 127) << 14) | ((bytes[at + 2] & 127) << 7) | (bytes[at + 3] & 127);
  }
  function decodeUtf8(bytes, start, length) {
    var out = '', i = start, end = Math.min(bytes.length, start + length), a, b, c, d, cp;
    while (i < end) {
      a = bytes[i++];
      if (a < 128) { out += String.fromCharCode(a); continue; }
      if ((a & 224) === 192 && i < end) { b = bytes[i++]; out += String.fromCharCode(((a & 31) << 6) | (b & 63)); continue; }
      if ((a & 240) === 224 && i + 1 < end) { b = bytes[i++]; c = bytes[i++]; out += String.fromCharCode(((a & 15) << 12) | ((b & 63) << 6) | (c & 63)); continue; }
      if ((a & 248) === 240 && i + 2 < end) {
        b = bytes[i++]; c = bytes[i++]; d = bytes[i++];
        cp = (((a & 7) << 18) | ((b & 63) << 12) | ((c & 63) << 6) | (d & 63)) - 65536;
        out += String.fromCharCode(55296 + (cp >> 10), 56320 + (cp & 1023));
      }
    }
    return out;
  }
  function decodeTagText(bytes, start, length, encoding) {
    var end = Math.min(bytes.length, start + length), out = '', i, a, b, little = encoding === 1;
    if (encoding === 1 && end - start >= 2) {
      if (bytes[start] === 254 && bytes[start + 1] === 255) little = false;
      if (bytes[start] === 255 && bytes[start + 1] === 254) little = true;
      if (bytes[start] === 254 || bytes[start] === 255) start += 2;
    }
    if (encoding === 1 || encoding === 2) {
      for (i = start; i + 1 < end; i += 2) { a = bytes[i]; b = bytes[i + 1]; out += String.fromCharCode(little ? (b << 8) | a : (a << 8) | b); }
      return out.replace(/\u0000/g, '').replace(/^\s+|\s+$/g, '');
    }
    if (encoding === 0) {
      for (i = start; i < end; i++) out += String.fromCharCode(bytes[i]);
      return out.replace(/\u0000/g, '').replace(/^\s+|\s+$/g, '');
    }
    return decodeUtf8(bytes, start, end - start).replace(/\u0000/g, '').replace(/^\s+|\s+$/g, '');
  }
  function dataUrlFromBytes(bytes, start, length, mime) {
    if (!window.btoa || !length || length > 1600000) return '';
    var binary = '', end = Math.min(bytes.length, start + length), i, chunk = 24576;
    for (i = start; i < end; i += chunk) binary += String.fromCharCode.apply(null, bytes.subarray(i, Math.min(end, i + chunk)));
    try { return 'data:' + (mime || 'image/jpeg') + ';base64,' + window.btoa(binary); } catch (e) { return ''; }
  }
  function parseID3(bytes, result) {
    if (bytes.length < 10 || bytes[0] !== 73 || bytes[1] !== 68 || bytes[2] !== 51) return;
    var version = bytes[3], flags = bytes[5], end = Math.min(bytes.length, 10 + readSynchsafe(bytes, 6));
    var pos = 10, id, size, frameEnd, encoding, mimeEnd, descStart, descEnd, imageStart, mime, textStart, desc;
    if ((flags & 64) && pos + 4 < end) {
      /* v2.4 extended-header size covers the whole header; v2.3 size excludes the size field. */
      pos += (version === 4 ? readSynchsafe(bytes, pos) : 4 + readU32BE(bytes, pos));
    }
    if (version === 2) { parseID3v22(bytes, pos, end, result); return; }
    while (pos + 10 <= end) {
      id = String.fromCharCode(bytes[pos], bytes[pos + 1], bytes[pos + 2], bytes[pos + 3]);
      if (!id || id === '\u0000\u0000\u0000\u0000') break;
      size = version === 4 ? readSynchsafe(bytes, pos + 4) : readU32BE(bytes, pos + 4);
      if (!size || pos + 10 + size > end) break;
      frameEnd = pos + 10 + size; encoding = bytes[pos + 10] || 0;
      if (id === 'APIC') {
        mimeEnd = pos + 11;
        while (mimeEnd < frameEnd && bytes[mimeEnd] !== 0) mimeEnd++;
        mime = decodeUtf8(bytes, pos + 11, mimeEnd - (pos + 11));
        descStart = mimeEnd + 2;
        if (encoding === 1 || encoding === 2) {
          descEnd = descStart;
          while (descEnd + 1 < frameEnd && !(bytes[descEnd] === 0 && bytes[descEnd + 1] === 0)) descEnd += 2;
          imageStart = Math.min(frameEnd, descEnd + 2);
        } else {
          descEnd = descStart;
          while (descEnd < frameEnd && bytes[descEnd] !== 0) descEnd++;
          imageStart = Math.min(frameEnd, descEnd + 1);
        }
        if (!result.coverDataUrl && imageStart < frameEnd) result.coverDataUrl = dataUrlFromBytes(bytes, imageStart, frameEnd - imageStart, mime || 'image/jpeg');
      } else if (id === 'USLT') {
        textStart = pos + 14;
        if (encoding === 1 || encoding === 2) {
          while (textStart + 1 < frameEnd && !(bytes[textStart] === 0 && bytes[textStart + 1] === 0)) textStart += 2;
          textStart += 2;
        } else {
          while (textStart < frameEnd && bytes[textStart] !== 0) textStart++;
          textStart++;
        }
        if (!result.lyrics && textStart < frameEnd) { result.lyrics = decodeTagText(bytes, textStart, frameEnd - textStart, encoding); result.foundIn = 'MP3 ID3'; }
      } else if (id === 'TXXX') {
        descStart = pos + 11;
        if (encoding === 1 || encoding === 2) {
          descEnd = descStart;
          while (descEnd + 1 < frameEnd && !(bytes[descEnd] === 0 && bytes[descEnd + 1] === 0)) descEnd += 2;
          desc = decodeTagText(bytes, descStart, descEnd - descStart, encoding); textStart = descEnd + 2;
        } else {
          descEnd = descStart;
          while (descEnd < frameEnd && bytes[descEnd] !== 0) descEnd++;
          desc = decodeTagText(bytes, descStart, descEnd - descStart, encoding); textStart = descEnd + 1;
        }
        if (!result.lyrics && /lyrics/i.test(desc)) { result.lyrics = decodeTagText(bytes, textStart, frameEnd - textStart, encoding); result.foundIn = 'MP3 ID3'; }
      }
      pos = frameEnd;
    }
  }
  function parseID3v22(bytes, pos, end, result) {
    var id, size, frameEnd, encoding, mime, descStart, descEnd, imageStart, textStart;
    while (pos + 6 <= end) {
      if (bytes[pos] < 65 || bytes[pos] > 90) break;
      id = String.fromCharCode(bytes[pos], bytes[pos + 1], bytes[pos + 2]);
      size = (bytes[pos + 3] << 16) + (bytes[pos + 4] << 8) + bytes[pos + 5];
      if (!size) break;
      frameEnd = pos + 6 + size;
      if (frameEnd > end) break;
      encoding = bytes[pos + 6] || 0;
      if (id === 'PIC' && !result.coverDataUrl) {
        mime = decodeUtf8(bytes, pos + 7, 3);
        if (/^jpg/i.test(mime)) mime = 'image/jpeg';
        else if (/^png/i.test(mime)) mime = 'image/png';
        descStart = pos + 11;
        if (encoding === 1 || encoding === 2) {
          descEnd = descStart;
          while (descEnd + 1 < frameEnd && !(bytes[descEnd] === 0 && bytes[descEnd + 1] === 0)) descEnd += 2;
          imageStart = Math.min(frameEnd, descEnd + 2);
        } else {
          descEnd = descStart;
          while (descEnd < frameEnd && bytes[descEnd] !== 0) descEnd++;
          imageStart = Math.min(frameEnd, descEnd + 1);
        }
        if (imageStart < frameEnd) result.coverDataUrl = dataUrlFromBytes(bytes, imageStart, frameEnd - imageStart, mime || 'image/jpeg');
      } else if (id === 'SLT' && !result.lyrics) {
        descStart = pos + 12;
        if (encoding === 1 || encoding === 2) {
          descEnd = descStart;
          while (descEnd + 1 < frameEnd && !(bytes[descEnd] === 0 && bytes[descEnd + 1] === 0)) descEnd += 2;
          textStart = Math.min(frameEnd, descEnd + 2);
        } else {
          descEnd = descStart;
          while (descEnd < frameEnd && bytes[descEnd] !== 0) descEnd++;
          textStart = Math.min(frameEnd, descEnd + 1);
        }
        if (textStart < frameEnd) { result.lyrics = decodeTagText(bytes, textStart, frameEnd - textStart, encoding); result.foundIn = 'MP3 ID3'; }
      }
      pos = frameEnd;
    }
  }
  function parseVorbisComments(bytes, start, length, result) {
    var end = Math.min(bytes.length, start + length), pos = start, vendorLength, count, entryLength, entry, equal, key, i;
    if (pos + 8 > end) return;
    vendorLength = readU32LE(bytes, pos); pos += 4 + vendorLength;
    if (pos + 4 > end) return;
    count = readU32LE(bytes, pos); pos += 4;
    for (i = 0; i < count && pos + 4 <= end; i++) {
      entryLength = readU32LE(bytes, pos); pos += 4;
      if (entryLength > end - pos) break;
      entry = decodeUtf8(bytes, pos, entryLength); pos += entryLength;
      equal = entry.indexOf('=');
      if (equal < 0) continue;
      key = entry.substring(0, equal).toUpperCase();
      if (!result.lyrics && (key === 'LYRICS' || key === 'UNSYNCEDLYRICS' || key.indexOf('LYRICS_') === 0)) { result.lyrics = entry.substring(equal + 1); result.foundIn = 'FLAC'; }
    }
  }
  function parseFLAC(bytes, result) {
    if (bytes.length < 8 || String.fromCharCode(bytes[0], bytes[1], bytes[2], bytes[3]) !== 'fLaC') return;
    var pos = 4, header, type, length, end, mimeLength, mime, descriptionLength, dataLength, dataStart;
    while (pos + 4 <= bytes.length) {
      header = bytes[pos]; type = header & 127;
      length = (bytes[pos + 1] << 16) | (bytes[pos + 2] << 8) | bytes[pos + 3];
      pos += 4; end = Math.min(bytes.length, pos + length);
      if (type === 4) parseVorbisComments(bytes, pos, end - pos, result);
      if (type === 6 && !result.coverDataUrl && pos + 32 < end) {
        mimeLength = readU32BE(bytes, pos + 4); mime = decodeUtf8(bytes, pos + 8, mimeLength);
        descriptionLength = readU32BE(bytes, pos + 12 + mimeLength);
        dataLength = readU32BE(bytes, pos + 28 + mimeLength + descriptionLength);
        dataStart = pos + 32 + mimeLength + descriptionLength;
        if (dataLength > 0 && dataStart + dataLength <= end) result.coverDataUrl = dataUrlFromBytes(bytes, dataStart, dataLength, mime || 'image/jpeg');
      }
      pos = end;
      if (header & 128) break;
    }
  }
  function parseMP4Metadata(bytes, result) {
    function atomScan(start, end, depth) {
      var pos = start, size, type, child, atomEnd, dataPos;
      if (depth > 8) return;
      while (pos + 8 <= end) {
        size = readU32BE(bytes, pos);
        type = String.fromCharCode(bytes[pos + 4], bytes[pos + 5], bytes[pos + 6], bytes[pos + 7]);
        if (size === 1) break;
        if (size === 0) size = end - pos;
        if (size < 8 || pos + size > end) break;
        atomEnd = pos + size;
        if (type === 'meta') atomScan(pos + 12, atomEnd, depth + 1);
        else if (type === 'moov' || type === 'udta' || type === 'ilst' || type === 'trak' || type === 'mdia' || type === 'minf') atomScan(pos + 8, atomEnd, depth + 1);
        else if (type === 'covr' && !result.coverDataUrl && pos + 16 < atomEnd) {
          child = pos + 8;
          if (String.fromCharCode(bytes[child + 4], bytes[child + 5], bytes[child + 6], bytes[child + 7]) === 'data') {
            dataPos = child + 16; result.coverDataUrl = dataUrlFromBytes(bytes, dataPos, atomEnd - dataPos, 'image/jpeg');
          }
        } else if (type === '\u00a9lyr' && !result.lyrics) {
          child = pos + 8;
          if (String.fromCharCode(bytes[child + 4], bytes[child + 5], bytes[child + 6], bytes[child + 7]) === 'data') { result.lyrics = decodeUtf8(bytes, child + 16, atomEnd - child - 16); result.foundIn = 'M4A'; }
        }
        pos = atomEnd;
      }
    }
    atomScan(0, bytes.length, 0);
  }
  function scanMp4Pattern(bytes, result) {
    /* Tail fallback: find covr and copyright-lyr atoms directly in the last chunk of the file. */
    var i, limit = bytes.length - 24, flags, mime, start;
    for (i = 0; i <= limit; i++) {
      if (bytes[i] === 99 && bytes[i + 1] === 111 && bytes[i + 2] === 118 && bytes[i + 3] === 114) {
        if (!result.coverDataUrl && bytes[i + 8] === 100 && bytes[i + 9] === 97 && bytes[i + 10] === 116 && bytes[i + 11] === 97) {
          flags = readU32BE(bytes, i + 12);
          mime = (flags & 255) === 14 ? 'image/png' : 'image/jpeg';
          start = i + 20;
          if (start < bytes.length) result.coverDataUrl = dataUrlFromBytes(bytes, start, bytes.length - start, mime);
        }
      } else if (bytes[i] === 169 && bytes[i + 1] === 108 && bytes[i + 2] === 121 && bytes[i + 3] === 114) {
        if (!result.lyrics && bytes[i + 8] === 100 && bytes[i + 9] === 97 && bytes[i + 10] === 116 && bytes[i + 11] === 97) {
          result.lyrics = decodeUtf8(bytes, i + 20, bytes.length - (i + 20)).replace(/\u0000/g, ''); result.foundIn = 'M4A';
        }
      }
    }
  }
  function looksLikeMp4(bytes) {
    return !!bytes && bytes.length > 12 && bytes[4] === 102 && bytes[5] === 116 && bytes[6] === 121 && bytes[7] === 112;
  }
  function renderLyrics() {
    var root = $('lyrics-content'), i, node, key;
    if (!root) return;
    key = (current >= 0 && queue[current] ? trackKey(queue[current]) : 'none') + '|' +
      (currentTimedLyrics.length ? 't' + currentTimedLyrics.length : (currentLyrics ? 'p' + currentLyrics.length : 'e'));
    if (key === lyricsBuiltKey) { highlightActiveLyric(); return; }
    lyricsBuiltKey = key;
    lyricsNodes = [];
    while (root.firstChild) root.removeChild(root.firstChild);
    if (!currentLyrics) {
      var wrap = document.createElement('div'); wrap.className = 'lyrics-empty-rich';
      var head = document.createElement('strong');
      head.textContent = currentLyricsSource.indexOf('Reading') === 0 ? 'Reading embedded tags…' : 'No embedded lyrics in this file';
      var body = document.createElement('p');
      body.textContent = 'Mornye checks MP3 ID3 lyrics, FLAC Vorbis comments and M4A lyric atoms whenever the TV can read the file, and follows word-timed enhanced LRC when a tagger stored it.';
      var hint = document.createElement('p'); hint.className = 'lyrics-empty-hint';
      hint.textContent = 'The listening continues here — open Now Playing for the ambient full-screen view.';
      var actions = document.createElement('div'); actions.className = 'button-row';
      var open = document.createElement('button'); open.className = 'button button-quiet'; open.textContent = 'Open Now Playing';
      open.addEventListener('click', function () { setPage('player'); });
      var browse = document.createElement('button'); browse.className = 'button button-quiet'; browse.textContent = 'Browse library';
      browse.addEventListener('click', function () { setPage('library'); });
      actions.appendChild(open); actions.appendChild(browse);
      wrap.appendChild(head); wrap.appendChild(body); wrap.appendChild(hint); wrap.appendChild(actions);
      root.appendChild(wrap); return;
    }
    if (currentTimedLyrics.length) {
      for (i = 0; i < currentTimedLyrics.length; i++) {
        node = document.createElement('button');
        node.type = 'button';
        node.className = 'lyrics-line';
        node.textContent = currentTimedLyrics[i].text;
        /* OK on a line seeks to its timestamp. */
        node.addEventListener('click', (function (stamp) { return function () {
          try { audio.currentTime = stamp; } catch (e) {}
          lastActiveLyric = -1;
          highlightActiveLyric();
          say('Seeked to ' + formatTime(stamp) + '.');
        }; }(currentTimedLyrics[i].time)));
        root.appendChild(node); lyricsNodes.push(node);
      }
      lastActiveLyric = -1;
      highlightActiveLyric();
    } else {
      node = document.createElement('div'); node.className = 'lyrics-plain'; node.textContent = currentLyrics; root.appendChild(node);
    }
  }
  function highlightActiveLyric(force) {
    var seconds, activeIndex = -1, i, root;
    if (!lyricsNodes.length || !currentTimedLyrics.length) return;
    seconds = audio && isFinite(audio.currentTime) ? audio.currentTime : 0;
    for (i = 0; i < currentTimedLyrics.length; i++) if (currentTimedLyrics[i].time <= seconds) activeIndex = i;
    if (activeIndex === lastActiveLyric && !force) return;
    /* Only the leaving and entering lines change, never the whole column. */
    if (lastActiveLyric >= 0 && lyricsNodes[lastActiveLyric] && lastActiveLyric !== activeIndex) lyricsNodes[lastActiveLyric].className = 'lyrics-line';
    if (activeIndex >= 0 && lyricsNodes[activeIndex]) lyricsNodes[activeIndex].className = 'lyrics-line active';
    lastActiveLyric = activeIndex;
    root = $('lyrics-content');
    if ((force || page === 'lyrics') && activeIndex >= 0 && lyricsNodes[activeIndex] && root) {
      /* Hold the active line centered in the view. */
      root.scrollTop = Math.max(0, lyricsNodes[activeIndex].offsetTop - root.offsetTop - (root.clientHeight / 2) + (lyricsNodes[activeIndex].clientHeight / 2));
    }
    updateNpLyricsStrip();
  }
  function metadataUnavailable(track, message) {
    if (current < 0 || !queue[current] || trackKey(queue[current]) !== trackKey(track)) return;
    currentLyricsSource = message; renderLyrics();
  }
  function applyParsedMetadata(track, parsed) {
    var lrc, suffix = track.private ? ' · Private Drive' : ((track.phoneRemote || track.phoneRelay) ? ' · Phone library' : ' · Shared Drive');
    currentCoverDataUrl = parsed.coverDataUrl || '';
    currentTimedLyrics = [];
    if (parsed.lyrics) {
      lrc = parseLrcBlock(parsed.lyrics);
      currentTimedLyrics = lrc.timed;
      currentLyrics = lrc.timed.length ? parsed.lyrics : lrc.plain;
    } else {
      currentLyrics = '';
    }
    if (currentLyrics) {
      currentLyricsSource = (currentTimedLyrics.length ? 'Synced lyrics' : 'Plain lyrics') + ' · ' + (parsed.foundIn || 'embedded tags') + suffix;
    } else if (currentCoverDataUrl) {
      currentLyricsSource = 'Cover art · ' + (parsed.foundIn || 'embedded tags') + suffix;
    } else {
      currentLyricsSource = 'No embedded lyrics or cover art found in this file';
    }
    lastActiveLyric = -1;
    if (currentCoverDataUrl) rememberCover(trackKey(track), currentCoverDataUrl);
    updatePlayerUi(); renderLyrics();
  }
  function readEmbeddedBytes(track, token, tailOnly, quiet) {
    var xhr = new XMLHttpRequest(), url = DRIVE + '/' + encodeURIComponent(track.id) + '?alt=media';
    if (!track.private) {
      if (!publicApiKey) { if (!quiet) metadataUnavailable(track, 'Embedded tags unavailable · add a Google Drive API key in Settings.'); return; }
      url += '&key=' + encodeURIComponent(publicApiKey);
    }
    try {
      xhr.open('GET', url, true); xhr.responseType = 'arraybuffer'; xhr.timeout = 20000;
      xhr.setRequestHeader('Range', tailOnly ? 'bytes=-1572863' : 'bytes=0-2097151');
      if (track.private && token) xhr.setRequestHeader('Authorization', 'Bearer ' + token);
      if (track.resourceKey) xhr.setRequestHeader('X-Goog-Drive-Resource-Keys', track.id + '/' + track.resourceKey);
      xhr.onload = function () {
        if (!quiet && (current < 0 || !queue[current] || trackKey(queue[current]) !== trackKey(track))) return;
        if (xhr.status >= 200 && xhr.status < 300 && xhr.response) {
          var parsed = { coverDataUrl: '', lyrics: '' }, bytes = null;
          try {
            bytes = new Uint8Array(xhr.response);
            if (tailOnly) scanMp4Pattern(bytes, parsed);
            else {
              parseID3(bytes, parsed); parseFLAC(bytes, parsed);
              if (!parsed.coverDataUrl || !parsed.lyrics) parseMP4Metadata(bytes, parsed);
            }
          } catch (e) { parsed = { coverDataUrl: '', lyrics: '' }; }
          if (!tailOnly && !parsed.coverDataUrl && !parsed.lyrics && looksLikeMp4(bytes)) {
            /* M4A files often keep their metadata moov atom at the very end of the file. */
            readEmbeddedBytes(track, token, true, quiet);
            return;
          }
          if (quiet) { if (parsed.coverDataUrl) rememberCover(trackKey(track), parsed.coverDataUrl); return; }
          applyParsedMetadata(track, parsed);
          return;
        }
        if (!quiet) metadataUnavailable(track, 'Embedded metadata could not be read (Drive HTTP ' + xhr.status + '). Playback is unaffected.');
      };
      xhr.onerror = function () { if (!quiet) metadataUnavailable(track, 'TV browser could not read embedded tags directly. Playback is unaffected.'); };
      xhr.ontimeout = function () { if (!quiet) metadataUnavailable(track, 'Embedded metadata read timed out. Playback is unaffected.'); };
      xhr.send(null);
    } catch (e) { if (!quiet) metadataUnavailable(track, 'Embedded metadata read is not supported by this TV browser.'); }
  }
  function loadEmbeddedMetadata(track) {
    if (!track || !track.id) return;
    currentLyricsSource = 'Reading embedded audio tags…'; renderLyrics();
    readEmbeddedBytes(track, '');
  }
  function readPhoneEmbedded(track, url) {
    /* The helper stream sends CORS allow-all with Range support, so phone-library tracks can be parsed too. */
    var xhr = new XMLHttpRequest();
    try {
      xhr.open('GET', url, true); xhr.responseType = 'arraybuffer'; xhr.timeout = 20000;
      xhr.setRequestHeader('Range', 'bytes=0-2097151');
      xhr.onload = function () {
        var parsed = { coverDataUrl: '', lyrics: '' }, bytes = null;
        if (current < 0 || !queue[current] || trackKey(queue[current]) !== trackKey(track)) return;
        if (xhr.status >= 200 && xhr.status < 300 && xhr.response) {
          try {
            bytes = new Uint8Array(xhr.response);
            parseID3(bytes, parsed); parseFLAC(bytes, parsed);
            if (!parsed.coverDataUrl && !parsed.lyrics) parseMP4Metadata(bytes, parsed);
          } catch (e) { parsed = { coverDataUrl: '', lyrics: '' }; }
          applyParsedMetadata(track, parsed);
        } else {
          metadataUnavailable(track, 'Phone helper metadata read failed (HTTP ' + xhr.status + '). Playback is unaffected.');
        }
      };
      xhr.onerror = function () { metadataUnavailable(track, 'Phone helper metadata could not be read. Playback is unaffected.'); };
      xhr.ontimeout = function () { metadataUnavailable(track, 'Phone helper metadata read timed out. Playback is unaffected.'); };
      xhr.send(null);
    } catch (e) { /* Phone helper metadata is best-effort and never blocks playback. */ }
  }
  function prefetchUpNextCover() {
    var next = queue[current + 1], key;
    if (!next || next.phoneRemote || next.phoneRelay) return;
    key = trackKey(next);
    if (coverCache[key] || sourceScanning[key]) return;
    if (next.thumbnailLink || next.folderArtId) return;
    sourceScanning[key] = true;
    if (next.private) {
      withToken(function (error, token) {
        if (error) { delete sourceScanning[key]; return; }
        readEmbeddedBytes(next, token, false, true);
        delete sourceScanning[key];
      });
    } else {
      readEmbeddedBytes(next, '', false, true);
      delete sourceScanning[key];
    }
  }

  function startAudio(track, url) {
    audio.src = url;
    say('Loading ' + track.name + '…');
    var result = audio.play();
    if (result && result.catch) result.catch(function (e) { say('Playback failed: ' + e.message, true); });
  }
  function toggle() {
    if (!audio.src) { if (queue.length) play(0); return; }
    if (audio.paused) {
      var result = audio.play();
      if (result && result.catch) result.catch(function (e) { say('Could not start playback: ' + e.message, true); });
    } else audio.pause();
  }
  function step(direction) {
    if (!queue.length) return;
    var next;
    if (shuffleOn && direction > 0 && queue.length > 1) {
      next = current; while (next === current) next = Math.floor(Math.random() * queue.length);
    } else {
      next = current < 0 ? (direction > 0 ? 0 : queue.length - 1) : current + direction;
      if (next < 0) next = repeatMode === 1 ? queue.length - 1 : 0;
      if (next >= queue.length) { if (repeatMode === 0) { audio.pause(); return; } next = 0; }
    }
    play(next);
  }
  function toggleShuffle() { shuffleOn = !shuffleOn; saveCollections(); updatePlayerUi(); say(shuffleOn ? 'Shuffle is on.' : 'Shuffle is off.'); }
  function cycleRepeat() { repeatMode = (repeatMode + 1) % 3; saveCollections(); updatePlayerUi(); say(repeatMode === 0 ? 'Repeat is off.' : (repeatMode === 1 ? 'Repeating the queue.' : 'Repeating the current track.')); }
  function syncSeek(value) { var duration = audio.duration; if (isFinite(duration) && duration > 0) audio.currentTime = (Number(value) / 1000) * duration; }
  function playFavorites() {
    var i, item, nextQueue = [], seen = {};
    if (!favorites.length) return;
    for (i = 0; i < favorites.length; i++) {
      item = favorites[i];
      if (!seen[trackKey(item)]) { nextQueue.push(item); seen[trackKey(item)] = true; }
    }
    for (i = 0; i < queue.length; i++) {
      item = queue[i];
      if (!seen[trackKey(item)]) { nextQueue.push(item); seen[trackKey(item)] = true; }
    }
    queue = nextQueue; saveQueue(); render(); play(0);
  }
  function changeVolume() { var v = Number($('full-volume').value); sleepBaseVolume = v; audio.volume = v; }
  var navButtons = document.querySelectorAll('.nav-button'), navIndex;
  for (navIndex = 0; navIndex < navButtons.length; navIndex++) {
    navButtons[navIndex].addEventListener('click', (function (node) { return function () { setPage(node.getAttribute('data-page')); }; }(navButtons[navIndex])));
  }
  $('home-play').addEventListener('click', function () {
    if (!queue.length) { setPage('library'); say('Add music from Google Drive to get started.'); return; }
    play(current >= 0 ? current : 0);
  });
  $('home-browse').addEventListener('click', function () { setPage('library'); });
  $('home-shuffle-all').addEventListener('click', function () {
    if (!queue.length) { setPage('library'); say('Add music from Google Drive to get started.'); return; }
    if (!shuffleOn) toggleShuffle();
    play(Math.floor(Math.random() * queue.length));
  });
  $('home-favorites-radio').addEventListener('click', function () {
    if (!favorites.length) { setPage('favorites'); say('Save a track with the heart to build your favorites radio.', true); return; }
    playFavorites();
  });
  $('home-clear-recent').addEventListener('click', function () {
    recent = [];
    saveCollections(); render();
    say('Recent rotation cleared.');
  });
  $('home-see-recent').addEventListener('click', function () { setPage('library'); });
  $('home-see-favorites').addEventListener('click', function () { setPage('favorites'); });
  $('library-open-settings').addEventListener('click', function () { setPage('settings'); });
  $('mini-open').addEventListener('click', function () {
    setPage('player');
    window.setTimeout(function () { if ($('full-play-pause')) $('full-play-pause').focus(); }, 60);
  });
  $('player-open-queue').addEventListener('click', function () { setPage('queue'); });
  $('up-next-open-queue').addEventListener('click', function () { setPage('queue'); });
  $('player-open-lyrics').addEventListener('click', function () { setPage('lyrics'); });
  $('lyrics-open-player').addEventListener('click', function () { setPage('player'); });
  $('lyrics-size').addEventListener('click', function () {
    setLyricsSize(lyricsSize === 'm' ? 'l' : (lyricsSize === 'l' ? 's' : 'm'));
    say('Lyrics text size ' + lyricsSize.toUpperCase() + '.');
  });
  $('np-lyrics').addEventListener('click', function () { setPage('lyrics'); });
  $('home-add-folder').addEventListener('click', function () { setPage('library'); });
  $('settings-open-library').addEventListener('click', function () { setPage('library'); });
  $('theme-afterhours').addEventListener('click', function () { applyTheme('afterhours'); say('Afterhours theme applied.'); });
  $('theme-sleek').addEventListener('click', function () { applyTheme('sleek'); say('Sleek theme applied.'); });
  $('theme-verdant').addEventListener('click', function () { applyTheme('verdant'); say('Verdant theme applied.'); });
  $('phone-helper-toggle').addEventListener('click', function () {
    phonePanelOpen = !phonePanelOpen;
    $('phone-helper-panel').style.display = phonePanelOpen ? 'block' : 'none';
    $('phone-helper-toggle').textContent = phonePanelOpen ? 'Hide companion options' : 'Show companion options';
  });
  $('rail-mode').addEventListener('click', function () {
    setRailMode(railMode === 'auto' ? 'always' : 'auto');
    say(railMode === 'auto' ? 'Side rail will auto-collapse when idle.' : 'Side rail stays expanded.');
  });
  $('connect').addEventListener('click', connectPublicFolder);
  $('public-add').addEventListener('click', addPublicSourceFromSettings);
  $('public-add-url').addEventListener('keydown', function (e) { if (e.keyCode === 13) addPublicSourceFromSettings(); });
  $('phone-public-import').addEventListener('click', importPublicSources);
  $('add-track').addEventListener('click', addPublicOne);
  $('file-url').addEventListener('keydown', function (e) { if (e.keyCode === 13) addPublicOne(); });
  $('folder-url').addEventListener('keydown', function (e) { if (e.keyCode === 13) connectPublicFolder(); });
  $('phone-helper-url').addEventListener('input', updatePhoneHelperQr);
  $('phone-helper-url').addEventListener('change', updatePhoneHelperQr);
  $('phone-test').addEventListener('click', testPhoneHelper);
  $('phone-import').addEventListener('click', importPhoneConfig);
  $('phone-library-connect').addEventListener('click', connectPhoneLibrary);
  $('phone-pair-code').addEventListener('keydown', function (e) { if (e.keyCode === 13) importPhoneConfig(); });
  $('private-connect').addEventListener('click', connectPrivateDrive);
  $('private-pick').addEventListener('click', openPrivatePicker);
  $('private-disconnect').addEventListener('click', signOut);
  $('save-settings').addEventListener('click', function () { saveSettings(); say('Drive settings saved on this TV.'); });
  $('clear-queue').addEventListener('click', function () {
    queue = []; current = -1; audio.pause(); audio.removeAttribute('src'); audio.load();
    saveQueue(); render(); say('Queue cleared.');
  });
  $('play-pause').addEventListener('click', toggle);
  $('full-play-pause').addEventListener('click', toggle);
  $('next').addEventListener('click', function () { step(1); });
  $('full-next').addEventListener('click', function () { step(1); });
  $('previous').addEventListener('click', function () { step(-1); });
  $('full-previous').addEventListener('click', function () { step(-1); });
  $('seek').addEventListener('input', function () { seeking = true; syncSeek(this.value); $('full-seek').value = this.value; });
  $('full-seek').addEventListener('input', function () { seeking = true; syncSeek(this.value); $('seek').value = this.value; });
  $('seek').addEventListener('change', function () { seeking = false; });
  $('full-seek').addEventListener('change', function () { seeking = false; });
  $('full-volume').addEventListener('input', changeVolume);
  $('mini-volume').addEventListener('click', function () {
    audio.volume = audio.volume > 0.4 ? 0.25 : 0.8;
    $('full-volume').value = String(audio.volume);
    say(audio.volume === 0.25 ? 'Volume lowered.' : 'Volume restored.');
  });
  $('mini-like').addEventListener('click', function () { if (current >= 0) toggleFavorite(queue[current]); });
  $('mini-lyrics').addEventListener('click', function () { setPage('lyrics'); });
  $('mini-shuffle').addEventListener('click', toggleShuffle);
  $('mini-repeat').addEventListener('click', cycleRepeat);
  $('mini-sleep').addEventListener('click', function () {
    if (!sleepMinutes) startSleepTimer(15);
    else if (sleepMinutes === 15) startSleepTimer(30);
    else if (sleepMinutes === 30) startSleepTimer(60);
    else cancelSleepTimer();
  });
  $('full-like').addEventListener('click', function () { if (current >= 0) toggleFavorite(queue[current]); });
  $('shuffle-queue').addEventListener('click', toggleShuffle);
  $('full-shuffle').addEventListener('click', toggleShuffle);
  $('repeat-queue').addEventListener('click', cycleRepeat);
  $('full-repeat').addEventListener('click', cycleRepeat);
  $('jump-current').addEventListener('click', jumpToCurrentTrack);
  $('full-play-next').addEventListener('click', function () {
    if (current < 0 || !queue[current]) { say('Nothing is playing yet.'); return; }
    queue.splice(current + 1, 0, savedTrackReference(queue[current]));
    saveQueue(); render();
    say('Playing again next: ' + (queue[current].name || 'this track') + '.');
  });
  $('full-sleep').addEventListener('click', function () {
    if (!sleepMinutes) startSleepTimer(15);
    else if (sleepMinutes === 15) startSleepTimer(30);
    else if (sleepMinutes === 30) startSleepTimer(60);
    else cancelSleepTimer();
  });
  $('favorites-play-all').addEventListener('click', playFavorites);
  $('search-input').addEventListener('input', renderSearch);
  $('search-input').addEventListener('keydown', function (e) {
    if (e.keyCode === 13) { var first = $('search-results').querySelector('button.track-main'); if (first) first.click(); }
  });
  $('search-clear').addEventListener('click', function () { $('search-input').value = ''; renderSearch(); $('search-input').focus(); });
  audio.volume = 0.8;
  audio.addEventListener('play', function () { updatePlayerUi(); });
  audio.addEventListener('pause', function () { updatePlayerUi(); });
  audio.addEventListener('loadeddata', function () {
    if (current >= 0 && queue[current]) { $('status').className = 'status loaded'; say('Loaded · ' + queue[current].name); }
  });
  audio.addEventListener('canplay', function () {
    if (current >= 0 && queue[current]) { $('status').className = 'status loaded'; say('Loaded · ' + queue[current].name); }
  });
  audio.addEventListener('playing', function () {
    if (current >= 0 && queue[current]) { $('status').className = 'status playing'; say('Playing · ' + queue[current].name); }
    updatePlayerUi();
  });
  audio.addEventListener('waiting', function () {
    if (current >= 0 && queue[current]) say('Buffering · ' + queue[current].name);
  });
  audio.addEventListener('stalled', function () {
    if (current >= 0 && queue[current] && !audio.paused) say('Network paused · waiting for ' + queue[current].name);
  });
  audio.addEventListener('ended', function () {
    if (repeatMode === 2 && current >= 0) { audio.currentTime = 0; toggle(); }
    else step(1);
  });
  audio.addEventListener('timeupdate', function () {
    var progress = isFinite(audio.duration) && audio.duration > 0 ? String(Math.round(audio.currentTime / audio.duration * 1000)) : '0';
    if (!seeking) { $('seek').value = progress; $('full-seek').value = progress; }
    $('current-time').textContent = formatTime(audio.currentTime);
    $('full-current-time').textContent = formatTime(audio.currentTime);
    if (currentTimedLyrics.length) highlightActiveLyric();
    if (page === 'lyrics') {
      $('lyrics-time').textContent = formatTime(audio.currentTime);
      $('lyrics-progress').style.width = (Number(progress) / 10) + '%';
    }
  });
  audio.addEventListener('loadedmetadata', function () {
    $('duration').textContent = formatTime(audio.duration);
    $('full-duration').textContent = formatTime(audio.duration);
    $('lyrics-duration').textContent = formatTime(audio.duration);
  });
  audio.addEventListener('error', function () {
    var mediaCode = audio.error ? audio.error.code : 0;
    var mediaReason = mediaCode === 1 ? 'playback was aborted' :
      (mediaCode === 2 ? 'network/download error' :
      (mediaCode === 3 ? 'the TV could not decode the returned audio stream' :
      (mediaCode === 4 ? 'the URL returned an unsupported format or a non-audio/HTML response' : 'unknown media error')));
    if (current >= 0 && queue[current] && (queue[current].phoneRemote || queue[current].phoneRelay)) {
      say('Phone music stream failed (' + mediaReason + '). Check that Mornye Setup is still running and reconnect the phone library.', true);
    } else if (current >= 0 && queue[current] && queue[current].private && !retryingPrivate) {
      retryingPrivate = true;
      withToken(function (error, token) {
        if (!error) startAudio(queue[current], 'https://www.googleapis.com/drive/v3/files/' + encodeURIComponent(queue[current].id) + '?alt=media&access_token=' + encodeURIComponent(token));
        else say('Private Drive playback failed: ' + error, true);
      });
    } else if (mediaCode !== 1 && current >= 0 && queue[current] &&
        !queue[current].private && !queue[current].phoneRemote && !queue[current].phoneRelay &&
        !publicFallbackAttempted) {
      publicFallbackAttempted = true;
      var failedPublicTrack = queue[current];
      say('The original Drive stream failed. Trying the alternate stream…');
      getPublicWebContentLink(failedPublicTrack, function (lookupError, alternateUrl) {
        if (current < 0 || queue[current] !== failedPublicTrack) return;
        if (alternateUrl) {
          startAudio(failedPublicTrack, alternateUrl);
        } else {
          var fallbackExtra = mediaCode === 3 ?
            ' For FLAC, first test a stereo file at 44.1 or 48 kHz.' :
            (mediaCode === 4 ? ' Google may have returned a confirmation page instead of audio.' : '');
          say('Drive playback failed: ' + mediaReason + '.' + fallbackExtra +
            ' The alternate stream was unavailable (' + lookupError + '). Check the public link and network.', true);
        }
      });
    } else if (audio.src) {
      var extra = mediaCode === 3 ?
        ' For FLAC, first test a stereo file at 44.1 or 48 kHz.' :
        (mediaCode === 4 ? ' Google may have returned a download confirmation page instead of the audio bytes.' : '');
      say('Drive playback failed: ' + mediaReason + '.' + extra + ' Check the public link and TV network connection.', true);
    }
  });
  function moveRemoteFocus(keyCode, event) {
    var active = document.activeElement;
    var horizontal = keyCode === 37 || keyCode === 39;
    var direction = keyCode === 37 ? 'left' : (keyCode === 39 ? 'right' : (keyCode === 38 ? 'up' : 'down'));
    var nodes, i, node, rect, cx, cy, candidateRect, dx, dy, primary, cross, score;
    var best = null, bestScore = 999999;

    /* Leave text caret and range-slider left/right behavior to the TV browser. */
    if (active && active.tagName === 'INPUT' && active.type !== 'range' && horizontal) return;
    if (active && active.tagName === 'INPUT' && active.type === 'range' && horizontal) return;

    nodes = document.querySelectorAll('button:not(:disabled),input:not(:disabled)');
    if (!active || active === document.body || active === document.documentElement) {
      node = $('play-pause');
      if (node && !node.disabled) {
        event.preventDefault();
        node.focus();
        return;
      }
    }

    rect = active && active.getBoundingClientRect ? active.getBoundingClientRect() : null;
    if (!rect) return;
    cx = rect.left + rect.width / 2;
    cy = rect.top + rect.height / 2;

    for (i = 0; i < nodes.length; i++) {
      node = nodes[i];
      if (node === active || node.disabled || !node.offsetWidth || !node.offsetHeight) continue;
      candidateRect = node.getBoundingClientRect();
      dx = candidateRect.left + candidateRect.width / 2 - cx;
      dy = candidateRect.top + candidateRect.height / 2 - cy;
      if (direction === 'left') primary = -dx;
      else if (direction === 'right') primary = dx;
      else if (direction === 'up') primary = -dy;
      else primary = dy;
      if (primary <= 6) continue;
      cross = horizontal ? Math.abs(dy) : Math.abs(dx);
      if (cross > primary * 2.2 + 70) continue;
      score = primary + cross * 2.4 + (cross > primary ? 35 : 0);
      if (score < bestScore) { bestScore = score; best = node; }
    }

    if (best) {
      event.preventDefault();
      best.focus();
      if (best.scrollIntoView) best.scrollIntoView(false);
      return;
    }

    if (!horizontal) {
      node = active;
      while (node && node !== document.body) {
        if (node.scrollHeight > node.clientHeight + 2) {
          node.scrollTop += keyCode === 40 ? 54 : -54;
          event.preventDefault();
          return;
        }
        node = node.parentNode;
      }
    }
  }

  document.addEventListener('keydown', function (e) {
    if (e.keyCode === 461 || e.keyCode === 27) {
      e.preventDefault();
      /* Magic Remote BACK walks back through visited pages, then returns Home. */
      if (navStack.length) setPage(navStack.pop(), true);
      else if (page !== 'home') setPage('home', true);
      return;
    }
    /* LG Magic Remote media keys work regardless of focus. */
    if (e.keyCode === 179 || e.key === 'MediaPlayPause') { e.preventDefault(); toggle(); return; }
    if (e.keyCode === 415 || e.key === 'MediaPlay') {
      e.preventDefault();
      if (!audio.src && queue.length) play(current >= 0 ? current : 0);
      else if (audio.paused) { var playResult = audio.play(); if (playResult && playResult.catch) playResult.catch(function () {}); }
      return;
    }
    if (e.keyCode === 416 || e.keyCode === 19 || e.key === 'MediaPause') { e.preventDefault(); audio.pause(); return; }
    if (e.keyCode === 417 || e.keyCode === 176 || e.key === 'MediaTrackNext') { e.preventDefault(); step(1); return; }
    if (e.keyCode === 412 || e.keyCode === 177 || e.key === 'MediaTrackPrevious') { e.preventDefault(); step(-1); return; }
    if (e.keyCode < 37 || e.keyCode > 40) return;
    moveRemoteFocus(e.keyCode, e);
  });
  loadSettings();
  initSidebarRail();
  setPage('home');
  render();
  renderPublicSources();
  updateHomeClock();
  window.setInterval(updateHomeClock, 15000);
  window.setTimeout(function () { if ($('home-play')) $('home-play').focus(); }, 120);
  window.setTimeout(rescanPublicSourcesAtStartup, 1200);
}());
