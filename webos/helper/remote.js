(function () {
'use strict';
var qs = new URLSearchParams(window.location.search);
var pairId = qs.get('pair') || '';
var controllerToken = '';
var googleTimer = null;
var pickerLoading = false;
var $ = function (id) { return document.getElementById(id); };
function showStatus(id, message, error) {
  $(id).textContent = message;
  $(id).className = error ? 'status error' : 'status';
}
function api(method, route, body, done) {
  var xhr = new XMLHttpRequest();
  xhr.open(method, route, true);
  xhr.setRequestHeader('Content-Type', 'application/json');
  if (controllerToken) xhr.setRequestHeader('Authorization', 'Bearer ' + controllerToken);
  xhr.onreadystatechange = function () {
    if (xhr.readyState !== 4) return;
    var data = {};
    try { data = JSON.parse(xhr.responseText || '{}'); } catch (e) {}
    done(xhr.status, data);
  };
  xhr.onerror = function () { done(0, { message: 'Cannot reach the Mornye Link host. Check Wi-Fi and the helper address.' }); };
  xhr.send(body ? JSON.stringify(body) : null);
}
function connected(token) {
  controllerToken = token;
  try { localStorage.setItem('mornye.link.controller.' + pairId, token); } catch (e) {}
  $('pair-card').className = 'card hidden';
  $('remote-ui').className = '';
  loadInfo();
  loadLibrary();
  googleStatus();
}
function approvePair() {
  var code = $('pair-code').value.replace(/\s/g, '');
  if (!/^\d{6}$/.test(code)) { showStatus('pair-status', 'Enter the six-digit code displayed on the TV.', true); return; }
  $('pair-button').disabled = true;
  api('POST', '/api/pair/approve', { pairId: pairId, code: code }, function (status, data) {
    $('pair-button').disabled = false;
    if (status < 200 || status >= 300 || !data.controllerToken) {
      showStatus('pair-status', data.message || 'Pairing failed. Check the code and try again.', true);
      return;
    }
    connected(data.controllerToken);
  });
}
function loadInfo() {
  api('GET', '/api/remote/info', null, function (status, data) {
    if (status >= 200 && status < 300) {
      $('tv-name').textContent = data.tvName || 'Mornye Music';
      $('tv-status').textContent = data.connected ? 'TV is online · ' + data.tracks + ' Drive tracks' : 'Waiting for TV connection';
    } else $('tv-status').textContent = data.message || 'Remote disconnected';
  });
}
function command(type, value) {
  var body = { type: type };
  if (type === 'search' || type === 'text' || type === 'seek' || type === 'volume') body.value = value;
  if (type === 'play') body.fileId = value;
  api('POST', '/api/tv/command', body, function (status, data) {
    if (status < 200 || status >= 300) showStatus('tv-status', data.message || 'TV command failed.', true);
  });
}
function renderTracks(tracks) {
  var root = $('track-list'), i, row, name, play;
  while (root.firstChild) root.removeChild(root.firstChild);
  $('library-count').textContent = tracks.length + (tracks.length === 1 ? ' selected track' : ' selected tracks');
  if (!tracks.length) {
    var empty = document.createElement('p');
    empty.className = 'hint'; empty.textContent = 'No music selected yet. Use Choose music above.';
    root.appendChild(empty); return;
  }
  for (i = 0; i < tracks.length; i++) {
    row = document.createElement('div'); row.className = 'track';
    name = document.createElement('span'); name.className = 'name'; name.textContent = tracks[i].name || 'Untitled audio';
    play = document.createElement('button'); play.className = 'primary'; play.textContent = 'Play on TV';
    play.setAttribute('data-id', tracks[i].id);
    play.addEventListener('click', (function (id) { return function () { command('play', id); showStatus('tv-status', 'Sent track to TV.'); }; }(tracks[i].id)));
    row.appendChild(name); row.appendChild(play); root.appendChild(row);
  }
}
function loadLibrary() {
  api('GET', '/api/drive/library', null, function (status, data) {
    if (status >= 200 && status < 300) renderTracks(data.tracks || []);
    else showStatus('google-status', data.message || 'Could not load Drive library.', true);
  });
}
function saveGoogleConfig(done) {
  var payload = {
    clientId: $('client-id').value.trim(),
    clientSecret: $('client-secret').value.trim(),
    pickerApiKey: $('picker-key').value.trim(),
    projectNumber: $('project-number').value.trim()
  };
  api('POST', '/api/google/config', payload, function (status, data) {
    if (status >= 200 && status < 300) showStatus('google-status', 'Google settings saved securely on this helper.');
    else showStatus('google-status', data.message || 'Could not save Google settings.', true);
    if (done) done(status, data);
  });
}
function googleStatus() {
  api('GET', '/api/google/status', null, function (status, data) {
    if (status < 200 || status >= 300) return;
    if (!$('client-id').value && data.clientId) $('client-id').value = data.clientId;
    if (!$('picker-key').value && data.pickerApiKey) $('picker-key').value = data.pickerApiKey;
    if (!$('project-number').value && data.projectNumber) $('project-number').value = data.projectNumber;
    if (data.status === 'connected') {
      showStatus('google-status', 'Google Drive connected. Choose music to select files.');
      $('google-picker').disabled = !(data.hasPickerConfig);
      $('google-code').className = 'hidden';
    } else if (data.status === 'pending') {
      showStatus('google-status', "Waiting for approval on Google's page…");
      $('google-picker').disabled = true;
      $('google-code').className = '';
      $('user-code').textContent = data.userCode || '';
      $('verify-link').href = data.verificationUrl || 'https://www.google.com/device';
      $('verify-link').textContent = 'Open ' + (data.verificationUrl || 'Google sign-in');
      startGooglePolling();
    } else if (data.status === 'expired') {
      showStatus('google-status', 'The Google sign-in code expired. Start again.');
      $('google-code').className = 'hidden';
    } else if (data.status === 'error') {
      showStatus('google-status', data.error || 'Google sign-in failed.', true);
      $('google-code').className = 'hidden';
    } else {
      showStatus('google-status', 'Google Drive is not connected.');
      $('google-picker').disabled = true;
    }
  });
}
function startGooglePolling() {
  if (googleTimer) return;
  googleTimer = window.setInterval(function () {
    api('GET', '/api/google/status', null, function (status, data) {
      if (status < 200 || status >= 300) return;
      if (data.status === 'connected') {
        window.clearInterval(googleTimer); googleTimer = null;
        showStatus('google-status', 'Google Drive connected. Choose music to select files.');
        $('google-picker').disabled = !(data.hasPickerConfig);
        $('google-code').className = 'hidden';
      } else if (data.status === 'expired' || data.status === 'error') {
        window.clearInterval(googleTimer); googleTimer = null;
        showStatus('google-status', data.error || 'Google sign-in expired. Start again.', true);
      }
    });
  }, 2500);
}
function startGoogle() {
  saveGoogleConfig(function (saveStatus, saveData) {
    if (saveStatus < 200 || saveStatus >= 300) return;
    api('POST', '/api/google/start', {}, function (status, data) {
      if (status < 200 || status >= 300) {
        showStatus('google-status', data.message || 'Could not start Google sign-in.', true); return;
      }
      if (data.status === 'pending') {
        $('google-code').className = '';
        $('user-code').textContent = data.userCode || '';
        $('verify-link').href = data.verificationUrl || 'https://www.google.com/device';
        $('verify-link').textContent = 'Open ' + (data.verificationUrl || 'Google sign-in');
        showStatus('google-status', 'Enter the code on Google, then approve access.');
        startGooglePolling();
      } else googleStatus();
    });
  });
}
function loadPickerScript(done) {
  if (window.google && window.google.picker) { done(); return; }
  if (pickerLoading) { window.setTimeout(function () { loadPickerScript(done); }, 400); return; }
  pickerLoading = true;
  var script = document.createElement('script');
  script.src = 'https://apis.google.com/js/api.js';
  script.onload = function () {
    if (!window.gapi || !window.gapi.load) { pickerLoading = false; done('Google Picker did not load.'); return; }
    window.gapi.load('picker', { callback: function () {
      pickerLoading = false;
      done(window.google && window.google.picker ? null : 'Google Picker is unavailable.');
    }});
  };
  script.onerror = function () { pickerLoading = false; done('Could not load Google Picker.'); };
  document.head.appendChild(script);
}
function openPicker() {
  api('GET', '/api/google/access', null, function (status, auth) {
    if (status < 200 || status >= 300) { showStatus('google-status', auth.message || 'Sign in to Google first.', true); return; }
    loadPickerScript(function (error) {
      if (error) { showStatus('google-status', error, true); return; }
      try {
        var view = new google.picker.DocsView(google.picker.ViewId.DOCS);
        view.setMimeTypes('audio/mpeg,audio/mp4,audio/aac,audio/flac,audio/wav,audio/ogg,audio/webm,audio/x-ms-wma,audio/aiff');
        view.setIncludeFolders(false);
        view.setMode(google.picker.DocsViewMode.LIST);
        var picker = new google.picker.PickerBuilder()
          .addView(view)
          .enableFeature(google.picker.Feature.MULTISELECT_ENABLED)
          .setOAuthToken(auth.accessToken)
          .setDeveloperKey(auth.apiKey)
          .setAppId(auth.projectNumber)
          .setTitle('Choose music for Mornye on your TV')
          .setCallback(function (data) {
            var action = data[google.picker.Response.ACTION];
            if (action !== google.picker.Action.PICKED) return;
            var docs = data[google.picker.Response.DOCUMENTS] || [];
            var files = docs.map(function (doc) {
              return {
                id: doc[google.picker.Document.ID],
                name: doc[google.picker.Document.NAME],
                mimeType: doc[google.picker.Document.MIME_TYPE]
              };
            });
            api('POST', '/api/drive/select', { files: files }, function (saveStatus, result) {
              if (saveStatus >= 200 && saveStatus < 300) {
                renderTracks(result.tracks || []);
                showStatus('google-status', 'Added ' + result.added + ' selected audio tracks. Refresh the TV library.');
              } else showStatus('google-status', result.message || 'Could not add selected files.', true);
            });
          }).build();
        picker.setVisible(true);
      } catch (e) { showStatus('google-status', 'Could not open Google Picker: ' + e.message, true); }
    });
  });
}
function init() {
  if (pairId) {
    try {
      var cached = localStorage.getItem('mornye.link.controller.' + pairId);
      if (cached) { connected(cached); return; }
    } catch (e) {}
    $('pair-button').addEventListener('click', approvePair);
    $('pair-code').addEventListener('keydown', function (e) { if (e.keyCode === 13) approvePair(); });
  } else {
    $('pair-card').className = 'card hidden';
    showStatus('tv-status', 'Open the QR code displayed by the TV to pair this phone.', true);
  }
  $('previous').addEventListener('click', function () { command('previous'); });
  $('toggle').addEventListener('click', function () { command('toggle'); });
  $('next').addEventListener('click', function () { command('next'); });
  $('search-button').addEventListener('click', function () { command('search', $('search').value); });
  $('search').addEventListener('keydown', function (e) { if (e.keyCode === 13) command('search', $('search').value); });
  $('volume').addEventListener('change', function () { command('volume', $('volume').value); });
  $('refresh-library').addEventListener('click', loadInfo);
  $('refresh-tracks').addEventListener('click', loadLibrary);
  $('save-google').addEventListener('click', saveGoogleConfig);
  $('google-start').addEventListener('click', startGoogle);
  $('google-picker').addEventListener('click', openPicker);
  loadInfo();
}
init();
}());