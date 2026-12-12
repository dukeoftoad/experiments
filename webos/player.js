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
  var favorites = [], recent = [], page = 'home', shuffleOn = false, repeatMode = 0;
  var expiresAt = 0, clientId = '', clientSecret = '', pickerApiKey = '', publicApiKey = '', projectNumber = '';
  var pickerReady = false, pickerLoading = false, pollTimer = null, authDeviceCode = '';
  var linkBase = '', linkToken = '', linkPairId = '', linkPairTimer = null, linkCommandTimer = null, linkCommandSeq = 2147483647;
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
      favorites = JSON.parse(localStorage.getItem('mornye.webos.favorites') || '[]');
      recent = JSON.parse(localStorage.getItem('mornye.webos.recent') || '[]');
      shuffleOn = localStorage.getItem('mornye.webos.shuffle') === '1';
      repeatMode = parseInt(localStorage.getItem('mornye.webos.repeat') || '0', 10);
      linkBase = localStorage.getItem('mornye.link.base') || '';
      linkToken = localStorage.getItem('mornye.link.tv_token') || '';
      if (!queue || !queue.length) queue = [];
      if (!favorites || !favorites.length) favorites = [];
      if (!recent || !recent.length) recent = [];
      if (repeatMode < 0 || repeatMode > 2) repeatMode = 0;
    } catch (e) { queue = []; favorites = []; recent = []; }
    $('api-key').value = publicApiKey;
    $('client-id').value = clientId;
    $('client-secret').value = clientSecret;
    $('picker-key').value = pickerApiKey;
    $('project-number').value = projectNumber;
    $('api-key').value = publicApiKey;
    $('folder-url').value = localStorage.getItem('mornye.webos.folder') || '';
    updateAuthUi();
    if ($('link-host')) $('link-host').value = linkBase;
    updateLinkUi();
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
      publicApiKey = $('api-key').value.replace(/^\s+|\s+$/g, '');
      localStorage.setItem('mornye.webos.public_api_key', publicApiKey);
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
  function trackKey(track) { return (track && track.private ? 'private:' : 'public:') + (track ? track.id : ''); }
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
    if (!found) favorites.unshift({ id: track.id, name: track.name || 'Untitled', private: !!track.private });
    saveCollections(); render(); say(found ? 'Removed from favorites.' : 'Added to favorites.');
  }
  function renderTrackList(targetId, items) {
    var root = $(targetId), i, track, row, main, index, cover, copy, name, source, like, queuedIndex;
    if (!root) return;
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
      cover = document.createElement('span'); cover.className = 'track-cover'; cover.textContent = '♫';
      copy = document.createElement('span'); copy.className = 'track-copy';
      name = document.createElement('span'); name.className = 'track-name'; name.textContent = track.name || 'Untitled';
      source = document.createElement('span'); source.className = 'track-sub';
      source.textContent = track.private ? 'Private Google Drive' : 'Google Drive';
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
      if (targetId === 'queue') {
        var remove = document.createElement('button');
        remove.className = 'track-action'; remove.textContent = '×';
        remove.setAttribute('aria-label', 'Remove from queue');
        remove.addEventListener('click', (function (at) { return function () { removeQueueTrack(at); }; }(i)));
        row.appendChild(remove);
      }
      root.appendChild(row);
    }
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
  function renderQueue() {
    renderTrackList('queue', queue);
    $('clear-queue').disabled = !queue.length;
    $('queue-summary').textContent = queue.length + (queue.length === 1 ? ' track in your listening queue.' : ' tracks in your listening queue.');
  }
  function renderCollections() {
    $('home-total').textContent = String(queue.length);
    $('home-fav-count').textContent = String(favorites.length);
    $('home-recent-count').textContent = String(recent.length);
    $('library-summary').textContent = queue.length + (queue.length === 1 ? ' track in your library.' : ' tracks in your library.');
    $('favorite-summary').textContent = favorites.length + (favorites.length === 1 ? ' saved track.' : ' saved tracks.');
    renderTrackList('library-list', queue);
    renderTrackList('favorite-list', favorites);
    renderTrackList('home-favorites', favorites.slice(0, 4));
    renderTrackList('home-recent', recent.slice(0, 5));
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
  function updatePlayerUi() {
    var track = current >= 0 && current < queue.length ? queue[current] : null;
    var title = track ? (track.name || 'Untitled') : 'Nothing playing';
    var subtitle = track ? (track.private ? 'Private Google Drive' : 'Google Drive') : 'Choose a track from your library';
    var playText = audio && !audio.paused ? 'Ⅱ' : '▶';
    var liked = track ? isFavorite(track) : false;
    $('mini-title').textContent = title; $('mini-subtitle').textContent = subtitle;
    $('now-title').textContent = track ? title : 'Choose your music';
    $('now-subtitle').textContent = track ? subtitle : 'Add a track or connect a library to start listening.';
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
  }
  function render() { renderQueue(); renderCollections(); renderSearch(); updatePlayerUi(); }
  function setPage(nextPage) {
    var pages = document.querySelectorAll('.page'), navs = document.querySelectorAll('.nav-button'), i;
    page = nextPage;
    for (i = 0; i < pages.length; i++) pages[i].className = pages[i].id === 'page-' + page ? 'page active' : 'page';
    for (i = 0; i < navs.length; i++) navs[i].className = navs[i].getAttribute('data-page') === page ? 'nav-button active' : 'nav-button';
    var titles = { home: 'Home', search: 'Search', library: 'Your Library', favorites: 'Favorites', queue: 'Play Queue', player: 'Now Playing', settings: 'Settings' };
    $('page-title').textContent = titles[page] || 'Mornye Music';
    $('page-eyebrow').textContent = page === 'home' ? 'YOUR MUSIC SPACE' : (page === 'settings' ? 'PREFERENCES & CONNECTIONS' : 'MORNYE MUSIC');
    if (page === 'search') window.setTimeout(function () { $('search-input').focus(); }, 40);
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
  function showDeviceSignIn(verify, userCode) {
    var root = $('private-auth'), layout, qrFrame, qr, copy, heading, instruction, code, url, note;
    root.className = 'auth-note signin-active';
    while (root.firstChild) root.removeChild(root.firstChild);
    layout = document.createElement('div'); layout.className = 'signin-layout';
    qrFrame = document.createElement('div'); qrFrame.className = 'signin-qr-frame';
    qr = document.createElement('img');
    qr.alt = 'QR code to open Google device sign-in on your phone';
    qr.src = 'https://api.qrserver.com/v1/create-qr-code/?size=220x220&margin=4&data=' + encodeURIComponent(verify);
    qr.onerror = function () {
      qrFrame.className = 'signin-qr-frame signin-qr-error';
      qrFrame.textContent = 'QR unavailable. Open the Google URL shown beside this panel.';
    };
    qrFrame.appendChild(qr);
    copy = document.createElement('div'); copy.className = 'signin-copy';
    heading = document.createElement('strong'); heading.className = 'signin-heading';
    heading.textContent = 'Finish sign-in on your phone';
    instruction = document.createElement('p'); instruction.className = 'signin-instruction';
    instruction.textContent = '1. Scan this QR code with your phone camera. 2. Open the Google page and enter the code below. 3. Approve access to Mornye Music.';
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

  function linkRequest(method, route, body, done) {
    if (!linkBase) { done(0, { message: 'Enter the Mornye Link helper address first.' }); return; }
    var xhr = new XMLHttpRequest();
    xhr.open(method, linkBase + route, true);
    xhr.setRequestHeader('Content-Type', 'application/json');
    if (linkToken) xhr.setRequestHeader('Authorization', 'Bearer ' + linkToken);
    xhr.onreadystatechange = function () {
      if (xhr.readyState !== 4) return;
      var data = {};
      try { data = JSON.parse(xhr.responseText || '{}'); } catch (e) {}
      done(xhr.status, data);
    };
    xhr.onerror = function () { done(0, { message: 'Cannot reach the helper. Check the address and same Wi-Fi network.' }); };
    xhr.send(body ? JSON.stringify(body) : null);
  }
  function updateLinkUi(message, isError) {
    if (!$('link-status')) return;
    if (linkToken) {
      $('link-status').textContent = message || 'Connected to Mornye Link. Private Google Drive is managed by your phone/helper.';
      $('link-status').className = isError ? 'auth-note error' : 'auth-note';
      $('link-disconnect').disabled = false;
      $('link-connect').textContent = 'Reconnect TV';
    } else {
      $('link-status').textContent = message || 'Not paired. Enter the helper address and connect this TV.';
      $('link-status').className = isError ? 'auth-note error' : 'auth-note';
      $('link-disconnect').disabled = true;
      $('link-connect').textContent = 'Connect TV';
    }
  }
  function normalizeLinkBase(value) {
    var base = String(value || '').replace(/^\s+|\s+$/g, '').replace(/\/+$/, '');
    if (!/^http:\/\/[a-z0-9.-]+:\d{1,5}$/i.test(base)) return '';
    return base;
  }
  function connectLink() {
    linkBase = normalizeLinkBase($('link-host').value);
    if (!linkBase) {
      updateLinkUi('Enter an address such as http://192.168.1.20:8787.', true);
      return;
    }
    $('link-host').value = linkBase;
    try { localStorage.setItem('mornye.link.base', linkBase); } catch (e) {}
    linkToken = '';
    linkCommandSeq = 2147483647;
    try { localStorage.removeItem('mornye.link.tv_token'); } catch (e) {}
    if (linkPairTimer) { clearTimeout(linkPairTimer); linkPairTimer = null; }
    updateLinkUi('Checking the helper on your Wi-Fi…');
    linkRequest('GET', '/api/health', null, function (status, health) {
      if (status < 200 || status >= 300 || !health.ok) {
        updateLinkUi(health.message || 'Mornye Link helper is not reachable at that address.', true);
        return;
      }
      linkRequest('POST', '/api/pair/create', { name: 'Mornye webOS TV', remoteBase: linkBase }, function (pairStatus, pairing) {
        if (pairStatus < 200 || pairStatus >= 300 || !pairing.pairId) {
          updateLinkUi(pairing.message || 'Could not create a TV pairing request.', true);
          return;
        }
        linkPairId = pairing.pairId;
        $('link-pair-image').src = pairing.qrDataUrl;
        $('link-pair-code').textContent = pairing.code;
        $('link-pair-url').textContent = pairing.remoteUrl;
        $('link-pairing').style.display = 'flex';
        updateLinkUi('Scan this QR with your phone, enter the six-digit code shown here, then approve pairing.');
        pollLinkPair();
      });
    });
  }
  function pollLinkPair() {
    if (!linkPairId) return;
    linkRequest('GET', '/api/pair/status?pairId=' + encodeURIComponent(linkPairId), null, function (status, data) {
      if (status >= 200 && status < 300 && data.status === 'paired' && data.tvToken) {
        linkToken = data.tvToken;
        linkPairId = '';
        if (linkPairTimer) { clearTimeout(linkPairTimer); linkPairTimer = null; }
        try { localStorage.setItem('mornye.link.tv_token', linkToken); } catch (e) {}
        $('link-pairing').style.display = 'none';
        updateLinkUi('TV paired successfully. Google Drive sign-in and music selection are now on your phone.');
        loadLinkLibrary();
        startLinkCommandPolling();
        return;
      }
      if (data.status === 'expired') {
        linkPairId = '';
        $('link-pairing').style.display = 'none';
        updateLinkUi('Pairing expired. Choose Connect TV to start a new request.', true);
        return;
      }
      linkPairTimer = setTimeout(pollLinkPair, 1800);
    });
  }
  function loadLinkLibrary(playAfterId) {
    if (!linkToken) return;
    linkRequest('GET', '/api/tv/library', null, function (status, data) {
      if (status < 200 || status >= 300) {
        updateLinkUi(data.message || 'Could not load the phone Drive library.', true);
        return;
      }
      var tracks = [], i, item;
      for (i = 0; data.tracks && i < data.tracks.length; i++) {
        item = data.tracks[i];
        tracks.push({ id: item.id, name: item.name, private: true, remote: true });
      }
      addTracks(tracks);
      if (playAfterId) {
        var at = -1, qi;
        for (qi = 0; qi < queue.length; qi++) if (queue[qi].id === playAfterId && queue[qi].remote) { at = qi; break; }
        if (at >= 0) play(at);
      }
      updateLinkUi('Phone library synced: ' + tracks.length + ' private Drive tracks available on this TV.');
    });
  }
  function startLinkCommandPolling() {
    if (linkCommandTimer) clearTimeout(linkCommandTimer);
    pollLinkCommands();
  }
  function pollLinkCommands() {
    if (!linkToken) return;
    linkRequest('GET', '/api/tv/commands?since=' + linkCommandSeq, null, function (status, data) {
      if (status >= 200 && status < 300) {
        var i, item, command;
        if (linkCommandSeq === 2147483647) linkCommandSeq = Number(data.latest || 0);
        for (i = 0; data.commands && i < data.commands.length; i++) {
          item = data.commands[i];
          linkCommandSeq = Math.max(linkCommandSeq, Number(item.id || 0));
          command = item.command || {};
          if (command.type === 'search') {
            setPage('search');
            $('search-input').value = command.value || '';
            renderSearch();
          } else if (command.type === 'text') {
            var active = document.activeElement;
            if (active && (active.tagName === 'INPUT' || active.tagName === 'TEXTAREA')) {
              active.value += command.value || '';
              if (active.id === 'search-input') renderSearch();
            }
          } else if (command.type === 'toggle') {
            toggle();
          } else if (command.type === 'next') {
            step(1);
          } else if (command.type === 'previous') {
            step(-1);
          } else if (command.type === 'volume') {
            audio.volume = Number(command.value);
            $('full-volume').value = String(audio.volume);
          } else if (command.type === 'seek') {
            syncSeek(Math.round(Number(command.value) * 10));
          } else if (command.type === 'play') {
            var at = -1, q;
            for (q = 0; q < queue.length; q++) if (queue[q].id === command.fileId && queue[q].remote) { at = q; break; }
            if (at >= 0) play(at);
            else loadLinkLibrary(command.fileId);
          }
        }
      } else if (status === 401) {
        linkToken = '';
        try { localStorage.removeItem('mornye.link.tv_token'); } catch (e) {}
        updateLinkUi('TV pairing was revoked or expired. Connect again.', true);
        linkCommandTimer = null;
        return;
      }
      linkCommandTimer = setTimeout(pollLinkCommands, 1200);
    });
  }
  function disconnectLink() {
    if (linkCommandTimer) { clearTimeout(linkCommandTimer); linkCommandTimer = null; }
    if (linkPairTimer) { clearTimeout(linkPairTimer); linkPairTimer = null; }
    if (linkToken) linkRequest('POST', '/api/tv/disconnect', {}, function () {});
    if (current >= 0 && queue[current] && queue[current].remote) {
      audio.pause(); audio.removeAttribute('src'); audio.load(); current = -1;
    }
    linkToken = ''; linkPairId = ''; linkCommandSeq = 2147483647;
    var kept = [], i;
    for (i = 0; i < queue.length; i++) if (!queue[i].remote) kept.push(queue[i]);
    queue = kept; saveQueue(); render();
    try { localStorage.removeItem('mornye.link.tv_token'); } catch (e) {}
    $('link-pairing').style.display = 'none';
    updateLinkUi('Mornye Link disconnected from this TV.');
  }
  function playRemoteTrack(track) {
    linkRequest('POST', '/api/tv/media-ticket', { fileId: track.id }, function (status, data) {
      if (status >= 200 && status < 300 && data.url) startAudio(track, data.url);
      else say(data.message || 'Could not open the phone-hosted Drive stream.', true);
    });
  }

  function connectPrivateDrive() {
    saveSettings();
    if (!clientId || !clientSecret) { say('Enter a Google TV OAuth Client ID and its client secret.', true); return; }
    if (pollTimer) { clearTimeout(pollTimer); pollTimer = null; }
    say('Requesting a Google device sign-in code…');
    request('POST', DEVICE_CODE, formEncode({ client_id: clientId, scope: DRIVE_FILE_SCOPE }), null, function (status, data) {
      if (status < 200 || status >= 300 || !data.device_code) {
        showDeviceSignInMessage('Could not start Google sign-in. Check the TV OAuth client ID, client secret and internet connection, then try again.');
        say('Google device authorization failed: ' + (data.error_description || data.error || status), true);
        return;
      }
      authDeviceCode = data.device_code;
      var verify = data.verification_url || 'https://www.google.com/device';
      showDeviceSignIn(verify, data.user_code || '');
      say('Waiting for approval on your phone…');
      pollToken(data.interval || 5, data.expires_in || 1800);
    });
  }
  function pollToken(interval, remaining) {
    if (pollTimer) clearTimeout(pollTimer);
    if (remaining <= 0) {
      showDeviceSignInMessage('This Google sign-in code expired. Choose Connect account to request a fresh QR code and code.');
      say('Google sign-in code expired. Connect again.', true);
      return;
    }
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
          showDeviceSignInMessage('Google account connected. You can now choose audio files from your private Drive.');
          say('Private Google Drive connected. Choose tracks to add them.');
          return;
        }
        if (data.error === 'authorization_pending') { pollToken(interval, remaining - interval); return; }
        if (data.error === 'slow_down') { pollToken(interval + 5, remaining - interval - 5); return; }
        showDeviceSignInMessage('Google sign-in was not completed. Choose Connect account to try again.');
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
    var track = queue[index], i, key = trackKey(track);
    for (i = recent.length - 1; i >= 0; i--) if (trackKey(recent[i]) === key) recent.splice(i, 1);
    recent.unshift({ id: track.id, name: track.name || 'Untitled', private: !!track.private });
    if (recent.length > 30) recent.length = 30;
    saveCollections(); render();
    retryingPrivate = false;
    if (track.remote) {
      if (!linkToken) { say('Reconnect Mornye Link to play this private track.', true); return; }
      playRemoteTrack(track);
    } else if (track.private) {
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
  function changeVolume() { audio.volume = Number($('full-volume').value); }
  var navButtons = document.querySelectorAll('.nav-button'), navIndex;
  for (navIndex = 0; navIndex < navButtons.length; navIndex++) {
    navButtons[navIndex].addEventListener('click', (function (node) { return function () { setPage(node.getAttribute('data-page')); }; }(navButtons[navIndex])));
  }
  $('home-play').addEventListener('click', function () {
    if (!queue.length) { setPage('library'); say('Add music from Google Drive to get started.'); return; }
    play(current >= 0 ? current : 0);
  });
  $('home-browse').addEventListener('click', function () { setPage('library'); });
  $('home-see-recent').addEventListener('click', function () { setPage('library'); });
  $('home-see-favorites').addEventListener('click', function () { setPage('favorites'); });
  $('library-open-settings').addEventListener('click', function () { setPage('settings'); });
  $('mini-open').addEventListener('click', function () { setPage('player'); });
  $('connect').addEventListener('click', connectPublicFolder);
  $('add-track').addEventListener('click', addPublicOne);
  $('file-url').addEventListener('keydown', function (e) { if (e.keyCode === 13) addPublicOne(); });
  $('folder-url').addEventListener('keydown', function (e) { if (e.keyCode === 13) connectPublicFolder(); });
  $('link-connect').addEventListener('click', connectLink);
  $('link-disconnect').addEventListener('click', disconnectLink);
  $('link-refresh').addEventListener('click', loadLinkLibrary);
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
  $('full-like').addEventListener('click', function () { if (current >= 0) toggleFavorite(queue[current]); });
  $('shuffle-queue').addEventListener('click', toggleShuffle);
  $('full-shuffle').addEventListener('click', toggleShuffle);
  $('repeat-queue').addEventListener('click', cycleRepeat);
  $('full-repeat').addEventListener('click', cycleRepeat);
  $('favorites-play-all').addEventListener('click', playFavorites);
  $('search-input').addEventListener('input', renderSearch);
  $('search-input').addEventListener('keydown', function (e) {
    if (e.keyCode === 13) { var first = $('search-results').querySelector('button.track-main'); if (first) first.click(); }
  });
  $('search-clear').addEventListener('click', function () { $('search-input').value = ''; renderSearch(); $('search-input').focus(); });
  audio.volume = 0.8;
  audio.addEventListener('play', function () { updatePlayerUi(); });
  audio.addEventListener('pause', function () { updatePlayerUi(); });
  audio.addEventListener('ended', function () {
    if (repeatMode === 2 && current >= 0) { audio.currentTime = 0; toggle(); }
    else step(1);
  });
  audio.addEventListener('timeupdate', function () {
    var progress = isFinite(audio.duration) && audio.duration > 0 ? String(Math.round(audio.currentTime / audio.duration * 1000)) : '0';
    if (!seeking) { $('seek').value = progress; $('full-seek').value = progress; }
    $('current-time').textContent = formatTime(audio.currentTime);
    $('full-current-time').textContent = formatTime(audio.currentTime);
  });
  audio.addEventListener('loadedmetadata', function () {
    $('duration').textContent = formatTime(audio.duration);
    $('full-duration').textContent = formatTime(audio.duration);
  });
  audio.addEventListener('error', function () {
    if (current >= 0 && queue[current] && queue[current].remote) {
      say('Phone-hosted Drive playback failed. Check the Mornye Link connection.', true);
    } else if (current >= 0 && queue[current] && queue[current].private && !retryingPrivate) {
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
  if (linkToken) { loadLinkLibrary(); startLinkCommandPolling(); }
  setPage('home');
  render();
  window.setTimeout(function () { if ($('home-play')) $('home-play').focus(); }, 120);
}());
