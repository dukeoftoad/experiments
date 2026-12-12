/* Mornye Music - ES5 runtime for webOS TV 4.x / Chromium 53 */
(function () {
  'use strict';
  var $ = function (id) { return document.getElementById(id); };
  var DRIVE = 'https://www.googleapis.com/drive/v3/files';
  var DEVICE_CODE = 'https://oauth2.googleapis.com/device/code';
  var TOKEN_URL = 'https://oauth2.googleapis.com/token';
  var DEVICE_GRANT = 'urn:ietf:params:oauth:grant-type:device_code';
  var DRIVE_FILE_SCOPE = 'https://www.googleapis.com/auth/drive.file';
  var AUDIO_MIME = 'audio/mpeg,audio/mp4,audio/aac,audio/flac,audio/wav,audio/ogg,audio/webm,audio/x-ms-wma,audio/aiff';
  var EXT = /\.(mp3|m4a|aac|flac|wav|ogg|oga|opus|wma|aif|aiff)$/i;
  var queue = [], current = -1, seeking = false, accessToken = '', refreshToken = '';
  var expiresAt = 0, clientId = '', clientSecret = '', pickerApiKey = '', publicApiKey = '', projectNumber = '';
  var pickerReady = false, pickerLoading = false, pollTimer = null, authDeviceCode = '';
  var audio = $('audio'), retryingPrivate = false;

  function say(message, error) {
    $('status').textContent = message;
    $('status').className = error ? 'status error' : 'status';
  }
  function formEncode(obj) {
    var parts = [], k;
    for (k in obj) if (obj.hasOwnProperty(k)) {
      parts.push(encodeURIComponent(k) + '=' + encodeURIComponent(obj[k]));
    }
    return parts.join('&');
  }
  function request(method, url, data, callback, headers) {
    var xhr = new XMLHttpRequest(), key;
    xhr.open(method, url, true);
    if (method === 'POST') xhr.setRequestHeader('Content-Type', 'application/x-www-form-urlencoded');
    if (headers) for (key in headers) if (headers.hasOwnProperty(key)) xhr.setRequestHeader(key, headers[key]);
    xhr.onreadystatechange = function () {
      if (xhr.readyState === 4) {
        var body = {};
        try { body = JSON.parse(xhr.responseText || '{}'); } catch (e) {}
        callback(xhr.status, body, xhr);
      }
    };
    xhr.onerror = function () { callback(0, { error: 'network_error' }, xhr); };
    xhr.send(data || null);
  }
  function loadSettings() {
    try {
      clientId = localStorage.getItem('mornye.drive.client_id') || '';
      clientSecret = localStorage.getItem('mornye.drive.client_secret') || '';
      pickerApiKey = localStorage.getItem('mornye.drive.api_key') || '';
      publicApiKey = localStorage.getItem('mornye.webos.public_api_key') || '';
      projectNumber = localStorage.getItem('mornye.drive.project_number') || '';
      accessToken = localStorage.getItem('mornye.drive.access_token') || '';
      refreshToken = localStorage.getItem('mornye.drive.refresh_token') || '';
      expiresAt = parseInt(localStorage.getItem('mornye.drive.expires_at') || '0', 10);
      queue = JSON.parse(localStorage.getItem('mornye.webos.queue') || '[]');
      if (!queue || !queue.length) queue = [];
    } catch (e) { queue = []; }
    $('client-id').value = clientId;
    $('client-secret').value = clientSecret;
    $('picker-key').value = pickerApiKey;
    $('project-number').value = projectNumber;
    $('api-key').value = publicApiKey;
    $('folder-url').value = localStorage.getItem('mornye.webos.folder') || '';
    updateAuthUi();
  }
  function saveSettings() {
    clientId = $('client-id').value.replace(/^\s+|\s+$/g, '');
    clientSecret = $('client-secret').value.replace(/^\s+|\s+$/g, '');
    pickerApiKey = $('picker-key').value.replace(/^\s+|\s+$/g, '');
    projectNumber = $('project-number').value.replace(/^\s+|\s+$/g, '');
    try {
      localStorage.setItem('mornye.drive.client_id', clientId);
      localStorage.setItem('mornye.drive.client_secret', clientSecret);
      localStorage.setItem('mornye.drive.api_key', pickerApiKey);
      localStorage.setItem('mornye.drive.project_number', projectNumber);
    } catch (e) {}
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
    $('private-auth').textContent = refreshToken ? 'Private Drive connected. Use Choose private tracks to select audio.' : 'Not connected. Enter your TV OAuth client details and connect.';
  }
  function addTracks(items) {
    var i, j, exists, added = 0;
    for (i = 0; i < items.length && queue.length < 500; i++) {
      exists = false;
      for (j = 0; j < queue.length; j++) if (queue[j].id === items[i].id) { exists = true; break; }
      if (!exists && items[i].id) { queue.push(items[i]); added++; }
    }
    saveQueue();
    render();
    say(added ? 'Added ' + added + ' track' + (added === 1 ? '.' : 's.') : 'No new tracks selected.');
  }
  function saveQueue() {
    try { localStorage.setItem('mornye.webos.queue', JSON.stringify(queue)); } catch (e) {}
  }
  function render() {
    var root = $('queue'), i, b, num, details, name, source;
    while (root.firstChild) root.removeChild(root.firstChild);
    $('clear-queue').disabled = !queue.length;
    if (!queue.length) {
      var empty = document.createElement('div');
      empty.className = 'empty';
      empty.textContent = 'Your tracks will appear here.';
      root.appendChild(empty);
      return;
    }
    for (i = 0; i < queue.length; i++) {
      b = document.createElement('button');
      b.className = 'track' + (i === current ? ' active' : '');
      b.setAttribute('data-index', String(i));
      num = document.createElement('span');
      num.className = 'num';
      num.textContent = i === current ? '♫' : (i + 1 < 10 ? '0' : '') + (i + 1);
      details = document.createElement('span');
      details.style.minWidth = '0';
      name = document.createElement('span');
      name.className = 'track-name';
      name.textContent = queue[i].name || 'Untitled';
      source = document.createElement('span');
      source.className = 'track-source';
      source.textContent = queue[i].private ? 'Private Google Drive' : 'Public Google Drive';
      details.appendChild(name);
      details.appendChild(source);
      b.appendChild(num);
      b.appendChild(details);
      b.addEventListener('click', (function (index) { return function () { play(index); }; }(i)));
      root.appendChild(b);
    }
  }
  function idFrom(value) {
    var s = String(value || '').replace(/^\s+|\s+$/g, ''), m;
    if (/^[A-Za-z0-9_-]{10,}$/.test(s)) return s;
    m = s.match(/\/(?:file\/d|folders|d)\/([A-Za-z0-9_-]+)/);
    if (m) return m[1];
    m = s.match(/[?&]id=([A-Za-z0-9_-]+)/);
    return m ? m[1] : null;
  }
  function addPublicOne() {
    var id = idFrom($('file-url').value);
    if (!id) { say('Paste a valid Google Drive file link.', true); return; }
    var name = 'Drive track ' + id.substring(0, 8);
    if (publicApiKey) {
      request('GET', DRIVE + '/' + encodeURIComponent(id) + '?fields=id,name,mimeType&key=' + encodeURIComponent(publicApiKey), null, function (status, data) {
        if (status >= 200 && status < 300) name = data.name || name;
        addTracks([{ id: id, name: name, private: false }]);
        $('file-url').value = '';
      });
    } else {
      addTracks([{ id: id, name: name, private: false }]);
      $('file-url').value = '';
    }
  }
  function listFolder(folderId, done) {
    var pending = [folderId], visited = {}, tracks = [], count = 0;
    function nextFolder() {
      if (!pending.length || tracks.length >= 500 || count >= 40) { done(null, tracks); return; }
      var folder = pending.shift(), pageToken = '';
      if (visited[folder]) { nextFolder(); return; }
      visited[folder] = true; count++;
      nextPage(folder);
    }
    function nextPage(folder) {
      var q = "'" + folder + "' in parents and trashed = false";
      var url = DRIVE + '?q=' + encodeURIComponent(q) + '&fields=nextPageToken,files(id,name,mimeType)&pageSize=100&orderBy=name&supportsAllDrives=true&includeItemsFromAllDrives=true&key=' + encodeURIComponent(publicApiKey);
      if (pageToken) url += '&pageToken=' + encodeURIComponent(pageToken);
      request('GET', url, null, function (status, data) {
        var i, f;
        if (status < 200 || status >= 300) { done(data.error && data.error.message ? data.error.message : 'Drive folder request failed (' + status + ')'); return; }
        for (i = 0; data.files && i < data.files.length; i++) {
          f = data.files[i];
          if (f.mimeType === 'application/vnd.google-apps.folder') pending.push(f.id);
          else if ((f.mimeType && f.mimeType.indexOf('audio/') === 0) || EXT.test(f.name || '')) tracks.push({ id: f.id, name: f.name || 'Untitled', private: false });
        }
        pageToken = data.nextPageToken || '';
        if (pageToken && tracks.length < 500) nextPage(folder); else nextFolder();
      });
    }
    nextFolder();
  }
  function connectPublicFolder() {
    var id = idFrom($('folder-url').value);
    publicApiKey = $('api-key').value.replace(/^\s+|\s+$/g, '');
    if (!id || !publicApiKey) { say('Enter a public folder link and Google Drive API key.', true); return; }
    try { localStorage.setItem('mornye.webos.public_api_key', publicApiKey); localStorage.setItem('mornye.webos.folder', $('folder-url').value); } catch (e) {}
    $('connect').disabled = true; say('Scanning public Drive folder…');
    listFolder(id, function (error, tracks) {
      $('connect').disabled = false;
      if (error) { say(error + '. Check folder sharing, API key and Drive API.', true); return; }
      addTracks(tracks);
      say('Loaded ' + tracks.length + ' public audio tracks.');
    });
  }
  function connectPrivateDrive() {
    saveSettings();
    if (!clientId || !clientSecret) { say('Enter a Google TV OAuth Client ID and its client secret.', true); return; }
    say('Requesting a Google device sign-in code…');
    request('POST', DEVICE_CODE, formEncode({ client_id: clientId, scope: DRIVE_FILE_SCOPE }), null, function (status, data) {
      if (status < 200 || status >= 300 || !data.device_code) {
        say('Google device authorization failed: ' + (data.error_description || data.error || status), true);
        return;
      }
      authDeviceCode = data.device_code;
      var verify = data.verification_url || 'https://www.google.com/device';
      $('private-auth').textContent = 'On your phone or computer, open ' + verify + ' and enter this code: ' + data.user_code + '. Leave the TV on this screen.';
      say('Waiting for Google authorization…');
      pollToken(data.interval || 5, data.expires_in || 1800);
    });
  }
  function pollToken(interval, remaining) {
    if (pollTimer) clearTimeout(pollTimer);
    if (remaining <= 0) { say('Google sign-in code expired. Connect again.', true); return; }
    pollTimer = setTimeout(function () {
      request('POST', TOKEN_URL, formEncode({
        client_id: clientId,
        client_secret: clientSecret,
        device_code: authDeviceCode,
        grant_type: DEVICE_GRANT
      }), null, function (status, data) {
        if (data.access_token) {
          accessToken = data.access_token;
          refreshToken = data.refresh_token || '';
          expiresAt = new Date().getTime() + (parseInt(data.expires_in || '3600', 10) * 1000);
          saveTokens();
          say('Private Google Drive connected. Choose tracks to add them.');
          return;
        }
        if (data.error === 'authorization_pending') { pollToken(interval, remaining - interval); return; }
        if (data.error === 'slow_down') { pollToken(interval + 5, remaining - interval - 5); return; }
        say('Google sign-in failed: ' + (data.error_description || data.error || status), true);
      });
    }, interval * 1000);
  }
  function withToken(done) {
    if (accessToken && expiresAt > new Date().getTime() + 60000) { done(null, accessToken); return; }
    if (!refreshToken) { done('Connect your private Google Drive account first.'); return; }
    request('POST', TOKEN_URL, formEncode({
      client_id: clientId,
      client_secret: clientSecret,
      refresh_token: refreshToken,
      grant_type: 'refresh_token'
    }), null, function (status, data) {
      if (status >= 200 && status < 300 && data.access_token) {
        accessToken = data.access_token;
        expiresAt = new Date().getTime() + (parseInt(data.expires_in || '3600', 10) * 1000);
        saveTokens();
        done(null, accessToken);
      } else {
        accessToken = ''; refreshToken = ''; expiresAt = 0; saveTokens();
        done('Google session expired. Sign in again.');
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
    if (!pickerApiKey || !projectNumber) { say('Enter a Google API key and Cloud project number for Picker.', true); return; }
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
          picker.setDeveloperKey(pickerApiKey);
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
    if (accessToken || refreshToken) {
      request('POST', 'https://oauth2.googleapis.com/revoke', formEncode({ token: refreshToken || accessToken }), null, function () {});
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
    var track = queue[index];
    $('now-title').textContent = track.name || 'Untitled';
    $('now-subtitle').textContent = track.private ? 'Private Google Drive' : 'Google Drive';
    render();
    retryingPrivate = false;
    if (track.private) {
      withToken(function (error, token) {
        if (error) { say(error, true); return; }
        startAudio(track, 'https://www.googleapis.com/drive/v3/files/' + encodeURIComponent(track.id) + '?alt=media&access_token=' + encodeURIComponent(token));
      });
    } else {
      startAudio(track, 'https://drive.google.com/uc?export=download&id=' + encodeURIComponent(track.id));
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
    var next = current < 0 ? (direction > 0 ? 0 : queue.length - 1) : (current + direction + queue.length) % queue.length;
    play(next);
  }
  $('connect').addEventListener('click', connectPublicFolder);
  $('add-track').addEventListener('click', addPublicOne);
  $('file-url').addEventListener('keydown', function (e) { if (e.keyCode === 13) addPublicOne(); });
  $('folder-url').addEventListener('keydown', function (e) { if (e.keyCode === 13) connectPublicFolder(); });
  $('private-connect').addEventListener('click', connectPrivateDrive);
  $('private-pick').addEventListener('click', openPrivatePicker);
  $('private-disconnect').addEventListener('click', signOut);
  $('clear-queue').addEventListener('click', function () {
    queue = []; current = -1; audio.pause(); audio.removeAttribute('src'); audio.load();
    $('now-title').textContent = 'Nothing playing'; saveQueue(); render(); say('Queue cleared.');
  });
  $('play-pause').addEventListener('click', toggle);
  $('next').addEventListener('click', function () { step(1); });
  $('previous').addEventListener('click', function () { step(-1); });
  $('seek').addEventListener('input', function () {
    seeking = true;
    if (isFinite(audio.duration)) audio.currentTime = (Number(this.value) / 1000) * audio.duration;
  });
  $('seek').addEventListener('change', function () { seeking = false; });
  $('volume').addEventListener('input', function () { audio.volume = Number(this.value); });
  audio.volume = 0.8;
  audio.addEventListener('play', function () { $('play-pause').textContent = 'Ⅱ'; });
  audio.addEventListener('pause', function () { $('play-pause').textContent = '▶'; });
  audio.addEventListener('ended', function () { step(1); });
  audio.addEventListener('timeupdate', function () {
    if (!seeking && isFinite(audio.duration) && audio.duration > 0) $('seek').value = String(Math.round(audio.currentTime / audio.duration * 1000));
    $('current-time').textContent = formatTime(audio.currentTime);
  });
  audio.addEventListener('loadedmetadata', function () { $('duration').textContent = formatTime(audio.duration); });
  audio.addEventListener('error', function () {
    if (current >= 0 && queue[current] && queue[current].private && !retryingPrivate) {
      retryingPrivate = true;
      withToken(function (error, token) {
        if (!error) startAudio(queue[current], 'https://www.googleapis.com/drive/v3/files/' + encodeURIComponent(queue[current].id) + '?alt=media&access_token=' + encodeURIComponent(token));
        else say('Private Drive playback failed: ' + error, true);
      });
    } else if (audio.src) say('This Drive track could not be streamed. Check file access and TV audio codec support.', true);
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
    /* Media keys work regardless of which control currently has focus. */
    if (e.keyCode === 415 || e.keyCode === 179) { e.preventDefault(); toggle(); return; }
    if (e.keyCode === 416 || e.keyCode === 19) { e.preventDefault(); audio.pause(); return; }
    if (e.keyCode === 417 || e.keyCode === 176) { e.preventDefault(); step(1); return; }
    if (e.keyCode === 412 || e.keyCode === 177) { e.preventDefault(); step(-1); return; }
    if (e.keyCode < 37 || e.keyCode > 40) return;
    moveRemoteFocus(e.keyCode, e);
  });
  loadSettings();
  render();
  window.setTimeout(function () { if ($('play-pause')) $('play-pause').focus(); }, 120);
}());
