'use strict';

const http = require('node:http');
const https = require('node:https');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const crypto = require('node:crypto');
const { URL } = require('node:url');
const QRCode = require('qrcode');
const { Readable } = require('node:stream');

const PORT = Number(process.env.MORNYE_LINK_PORT || 8787);
const HOST = process.env.MORNYE_LINK_HOST || '0.0.0.0';
const DATA_DIR = path.resolve(process.env.MORNYE_LINK_DATA || path.join(__dirname, 'data'));
const CONFIG_FILE = path.join(DATA_DIR, 'private-config.json');
const KEY_FILE = path.join(DATA_DIR, 'master.key');
const LIBRARY_FILE = path.join(DATA_DIR, 'drive-library.json');
const DEVICE_ENDPOINT = 'https://oauth2.googleapis.com/device/code';
const TOKEN_ENDPOINT = 'https://oauth2.googleapis.com/token';
const REVOKE_ENDPOINT = 'https://oauth2.googleapis.com/revoke';
const DRIVE_ENDPOINT = 'https://www.googleapis.com/drive/v3/files';
const DRIVE_SCOPE = 'https://www.googleapis.com/auth/drive.file';
const AUDIO_EXT = /\.(mp3|m4a|aac|flac|wav|ogg|oga|opus|wma|aif|aiff)$/i;
const MAX_BODY = 1024 * 1024;
const PAIR_TTL_MS = 5 * 60 * 1000;
const MEDIA_TICKET_MS = 8 * 60 * 60 * 1000;

fs.mkdirSync(DATA_DIR, { recursive: true, mode: 0o700 });
let masterKey;
if (fs.existsSync(KEY_FILE)) {
  masterKey = fs.readFileSync(KEY_FILE);
  if (masterKey.length !== 32) throw new Error('Invalid Mornye Link master key.');
} else {
  masterKey = crypto.randomBytes(32);
  fs.writeFileSync(KEY_FILE, masterKey, { mode: 0o600, flag: 'wx' });
}
try { fs.chmodSync(KEY_FILE, 0o600); } catch (_) {}

function encrypt(value) {
  const iv = crypto.randomBytes(12);
  const cipher = crypto.createCipheriv('aes-256-gcm', masterKey, iv);
  const encrypted = Buffer.concat([cipher.update(JSON.stringify(value), 'utf8'), cipher.final()]);
  return JSON.stringify({
    version: 1,
    iv: iv.toString('base64'),
    tag: cipher.getAuthTag().toString('base64'),
    data: encrypted.toString('base64')
  });
}

function decrypt(text) {
  const record = JSON.parse(text);
  if (!record || record.version !== 1) throw new Error('Unsupported encrypted config version.');
  const decipher = crypto.createDecipheriv('aes-256-gcm', masterKey, Buffer.from(record.iv, 'base64'));
  decipher.setAuthTag(Buffer.from(record.tag, 'base64'));
  const plain = Buffer.concat([
    decipher.update(Buffer.from(record.data, 'base64')),
    decipher.final()
  ]).toString('utf8');
  return JSON.parse(plain);
}

function writePrivate(file, text) {
  const temp = file + '.' + crypto.randomBytes(5).toString('hex') + '.tmp';
  fs.writeFileSync(temp, text, { mode: 0o600 });
  try { fs.chmodSync(temp, 0o600); } catch (_) {}
  fs.renameSync(temp, file);
}

let config = {
  clientId: '',
  clientSecret: '',
  pickerApiKey: '',
  projectNumber: '',
  refreshToken: ''
};
if (fs.existsSync(CONFIG_FILE)) {
  try { config = Object.assign(config, decrypt(fs.readFileSync(CONFIG_FILE, 'utf8'))); }
  catch (error) {
    throw new Error('Cannot decrypt private-config.json. Keep master.key beside it. ' + error.message);
  }
}
function saveConfig() { writePrivate(CONFIG_FILE, encrypt(config)); }

let library = [];
if (fs.existsSync(LIBRARY_FILE)) {
  try {
    const saved = JSON.parse(fs.readFileSync(LIBRARY_FILE, 'utf8'));
    if (Array.isArray(saved)) library = saved.slice(0, 500);
  } catch (_) {}
}
function saveLibrary() { writePrivate(LIBRARY_FILE, JSON.stringify(library, null, 2)); }

const pairs = new Map();
const tvSessions = new Map();
const controllerSessions = new Map();
const mediaTickets = new Map();
let googleAuth = null;
let accessToken = '';
let accessExpiresAt = 0;
let pollGeneration = 0;

function sha(value) { return crypto.createHash('sha256').update(value).digest(); }
function tokenHash(value) { return sha(value).toString('hex'); }
function safeEqual(left, right) {
  const a = Buffer.from(String(left || ''));
  const b = Buffer.from(String(right || ''));
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}
function randomToken() { return crypto.randomBytes(32).toString('base64url'); }
function randomPin() { return String(crypto.randomInt(0, 1000000)).padStart(6, '0'); }
function sendJson(res, status, value) {
  const body = Buffer.from(JSON.stringify(value));
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': body.length,
    'Cache-Control': 'no-store',
    'X-Content-Type-Options': 'nosniff'
  });
  res.end(body);
}
function sendError(res, status, code, message) {
  sendJson(res, status, { error: code, message: message || code });
}
function setCors(req, res) {
  const origin = req.headers.origin || '*';
  res.setHeader('Access-Control-Allow-Origin', origin);
  res.setHeader('Vary', 'Origin');
  res.setHeader('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
  res.setHeader('Access-Control-Allow-Headers', 'Content-Type, Authorization');
  res.setHeader('Access-Control-Max-Age', '600');
}
function readBody(req) {
  return new Promise((resolve, reject) => {
    let size = 0;
    const chunks = [];
    req.on('data', chunk => {
      size += chunk.length;
      if (size > MAX_BODY) {
        reject(Object.assign(new Error('Request body is too large.'), { status: 413 }));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => {
      if (!chunks.length) return resolve({});
      try { resolve(JSON.parse(Buffer.concat(chunks).toString('utf8'))); }
      catch (_) { reject(Object.assign(new Error('Body must be valid JSON.'), { status: 400 })); }
    });
    req.on('error', reject);
  });
}
function bearer(req) {
  const header = req.headers.authorization || '';
  const match = /^Bearer\s+(.+)$/i.exec(header);
  return match ? match[1].trim() : '';
}
function getTvSession(req) {
  const token = bearer(req);
  return token ? tvSessions.get(tokenHash(token)) || null : null;
}
function getController(req) {
  const token = bearer(req);
  return token ? controllerSessions.get(tokenHash(token)) || null : null;
}
function requireTv(req, res) {
  const session = getTvSession(req);
  if (!session) sendError(res, 401, 'unauthorized', 'Pair this TV with Mornye Link again.');
  return session;
}
function requireController(req, res) {
  const session = getController(req);
  if (!session) sendError(res, 401, 'unauthorized', 'Reconnect this phone to the TV.');
  return session;
}
function isAudio(file) {
  return !!file && ((typeof file.mimeType === 'string' && file.mimeType.indexOf('audio/') === 0) ||
    AUDIO_EXT.test(String(file.name || '')));
}
function cleanTrack(file) {
  return {
    id: String(file.id),
    name: String(file.name || 'Untitled audio'),
    mimeType: String(file.mimeType || 'application/octet-stream'),
    size: Number(file.size || 0),
    private: true,
    remote: true
  };
}
async function fetchJson(url, options) {
  const response = await fetch(url, options);
  let data = {};
  try { data = await response.json(); } catch (_) {}
  if (!response.ok) {
    const detail = data.error_description || data.error && data.error.message || data.error || response.statusText;
    throw Object.assign(new Error(String(detail)), { status: response.status, data });
  }
  return data;
}
async function postForm(url, values) {
  const body = new URLSearchParams();
  Object.keys(values).forEach(key => body.set(key, String(values[key])));
  return fetchJson(url, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: body.toString()
  });
}
async function ensureAccessToken() {
  if (accessToken && accessExpiresAt > Date.now() + 60000) return accessToken;
  if (!config.refreshToken || !config.clientId || !config.clientSecret) {
    throw new Error('Connect Google Drive from the Mornye Link phone page first.');
  }
  const data = await postForm(TOKEN_ENDPOINT, {
    client_id: config.clientId,
    client_secret: config.clientSecret,
    refresh_token: config.refreshToken,
    grant_type: 'refresh_token'
  });
  accessToken = data.access_token;
  accessExpiresAt = Date.now() + Number(data.expires_in || 3600) * 1000;
  return accessToken;
}
async function pollDeviceCode(generation) {
  if (generation !== pollGeneration || !googleAuth) return;
  if (Date.now() >= googleAuth.expiresAt) {
    googleAuth.status = 'expired';
    googleAuth.deviceCode = '';
    return;
  }
  try {
    const data = await postForm(TOKEN_ENDPOINT, {
      client_id: config.clientId,
      client_secret: config.clientSecret,
      device_code: googleAuth.deviceCode,
      grant_type: 'urn:ietf:params:oauth:grant-type:device_code'
    });
    if (data.access_token && data.refresh_token) {
      accessToken = data.access_token;
      accessExpiresAt = Date.now() + Number(data.expires_in || 3600) * 1000;
      config.refreshToken = data.refresh_token;
      saveConfig();
      googleAuth.status = 'connected';
      googleAuth.deviceCode = '';
      return;
    }
    if (data.error === 'authorization_pending') {
      setTimeout(() => pollDeviceCode(generation), googleAuth.interval * 1000);
      return;
    }
    if (data.error === 'slow_down') {
      googleAuth.interval += 5;
      setTimeout(() => pollDeviceCode(generation), googleAuth.interval * 1000);
      return;
    }
    googleAuth.status = 'error';
    googleAuth.error = data.error_description || data.error || 'Google authorization failed.';
    googleAuth.deviceCode = '';
  } catch (error) {
    if (error.data && error.data.error === 'authorization_pending') {
      setTimeout(() => pollDeviceCode(generation), googleAuth.interval * 1000);
      return;
    }
    if (error.data && error.data.error === 'slow_down') {
      googleAuth.interval += 5;
      setTimeout(() => pollDeviceCode(generation), googleAuth.interval * 1000);
      return;
    }
    googleAuth.status = 'error';
    googleAuth.error = error.message;
    googleAuth.deviceCode = '';
  }
}
function googleStatus() {
  if (!googleAuth) return {
    status: config.refreshToken ? 'connected' : 'not_connected',
    hasPickerConfig: !!(config.pickerApiKey && config.projectNumber),
    clientId: config.clientId,
    pickerApiKey: config.pickerApiKey,
    projectNumber: config.projectNumber,
    hasClientSecret: !!config.clientSecret
  };
  return {
    status: googleAuth.status,
    userCode: googleAuth.userCode,
    verificationUrl: googleAuth.verificationUrl,
    expiresAt: googleAuth.expiresAt,
    error: googleAuth.error || '',
    hasPickerConfig: !!(config.pickerApiKey && config.projectNumber)
  };
}
async function refreshGoogleIfNeeded() {
  try { return await ensureAccessToken(); }
  catch (error) {
    if (error.status === 401 || error.status === 400) {
      config.refreshToken = '';
      accessToken = '';
      accessExpiresAt = 0;
      saveConfig();
    }
    throw error;
  }
}
function findLocalAddress() {
  const found = [];
  const interfaces = os.networkInterfaces();
  Object.keys(interfaces).forEach(name => (interfaces[name] || []).forEach(address => {
    if (address.family === 'IPv4' && !address.internal && !address.address.startsWith('169.254.')) {
      found.push(address.address);
    }
  }));
  return found;
}
function parseBase(value) {
  const text = String(value || '').replace(/\/+$/, '');
  if (!/^http:\/\/[a-z0-9.-]+:\d{1,5}$/i.test(text)) return null;
  try {
    const parsed = new URL(text);
    const port = Number(parsed.port);
    if (!port || port > 65535 || parsed.pathname !== '/') return null;
    return text;
  } catch (_) { return null; }
}
function staticFile(res, file, contentType) {
  if (!fs.existsSync(file)) return sendError(res, 404, 'not_found', 'Page not found.');
  const body = fs.readFileSync(file);
  res.writeHead(200, {
    'Content-Type': contentType,
    'Content-Length': body.length,
    'Cache-Control': 'no-store',
    'X-Content-Type-Options': 'nosniff'
  });
  res.end(body);
}
function queueCommand(session, command) {
  session.commandSeq += 1;
  session.commands.push({ id: session.commandSeq, command: command });
  if (session.commands.length > 200) session.commands.splice(0, session.commands.length - 200);
  return session.commandSeq;
}
function controllerForTvSession(session) {
  return Array.from(controllerSessions.values()).find(item => item.tvSession === session) || null;
}
function publicTrackList() {
  return library.map(track => ({
    id: track.id,
    name: track.name,
    mimeType: track.mimeType,
    size: track.size,
    private: true,
    remote: true
  }));
}

async function handleApi(req, res, url) {
  const method = req.method;
  const pathname = url.pathname;
  if (method === 'GET' && pathname === '/api/health') {
    return sendJson(res, 200, { ok: true, name: 'Mornye Link Helper', version: '1.0.0' });
  }

  if (method === 'POST' && pathname === '/api/pair/create') {
    const body = await readBody(req);
    const remoteBase = parseBase(body.remoteBase);
    if (!remoteBase) return sendError(res, 400, 'invalid_host', 'Enter the helper address as http://LAN-IP:8787.');
    const pairId = crypto.randomBytes(24).toString('base64url');
    const pairing = {
      pairId: pairId,
      code: randomPin(),
      name: String(body.name || 'LG webOS TV').slice(0, 60),
      expiresAt: Date.now() + PAIR_TTL_MS,
      remoteBase: remoteBase,
      paired: false,
      attempts: 0,
      tvToken: '',
      controllerToken: '',
      tvSession: null
    };
    pairs.set(pairId, pairing);
    const remoteUrl = remoteBase + '/remote?pair=' + encodeURIComponent(pairId);
    const qrDataUrl = await QRCode.toDataURL(remoteUrl, { width: 280, margin: 2, errorCorrectionLevel: 'M' });
    return sendJson(res, 200, {
      pairId: pairId,
      code: pairing.code,
      expiresAt: pairing.expiresAt,
      remoteUrl: remoteUrl,
      qrDataUrl: qrDataUrl
    });
  }

  if (method === 'GET' && pathname === '/api/pair/status') {
    const pairId = url.searchParams.get('pairId') || '';
    const pairing = pairs.get(pairId);
    if (!pairing || Date.now() > pairing.expiresAt + (pairing.paired ? PAIR_TTL_MS : 0)) {
      pairs.delete(pairId);
      return sendJson(res, 200, { status: 'expired' });
    }
    if (pairing.paired) return sendJson(res, 200, { status: 'paired', tvToken: pairing.tvToken });
    return sendJson(res, 200, { status: 'pending', expiresAt: pairing.expiresAt });
  }

  if (method === 'POST' && pathname === '/api/pair/approve') {
    const body = await readBody(req);
    const pairing = pairs.get(String(body.pairId || ''));
    if (!pairing || pairing.paired || Date.now() > pairing.expiresAt) {
      return sendError(res, 410, 'pairing_expired', 'The TV pairing request has expired. Start again on the TV.');
    }
    if (!safeEqual(pairing.code, String(body.code || ''))) {
      pairing.attempts += 1;
      if (pairing.attempts >= 5) {
        pairs.delete(pairing.pairId);
        return sendError(res, 410, 'pairing_locked', 'Too many incorrect codes. Start a new pairing request on the TV.');
      }
      return sendError(res, 403, 'bad_code', 'That code does not match the code displayed on the TV.');
    }
    const tvToken = randomToken();
    const controllerToken = randomToken();
    const deviceId = crypto.randomBytes(12).toString('hex');
    const tvSession = {
      deviceId: deviceId,
      name: pairing.name,
      tokenHash: tokenHash(tvToken),
      commands: [],
      commandSeq: 0,
      lastSeenAt: Date.now()
    };
    const controllerSession = {
      tokenHash: tokenHash(controllerToken),
      tvSession: tvSession
    };
    tvSessions.set(tvSession.tokenHash, tvSession);
    controllerSessions.set(controllerSession.tokenHash, controllerSession);
    pairing.paired = true;
    pairing.tvToken = tvToken;
    pairing.controllerToken = controllerToken;
    pairing.tvSession = tvSession;
    return sendJson(res, 200, { ok: true, controllerToken: controllerToken, tvName: pairing.name });
  }

  if (method === 'GET' && pathname === '/api/google/status') {
    const controller = requireController(req, res);
    if (!controller) return;
    return sendJson(res, 200, googleStatus());
  }

  if (method === 'POST' && pathname === '/api/google/config') {
    const controller = requireController(req, res);
    if (!controller) return;
    const body = await readBody(req);
    const clientId = String(body.clientId || '').trim();
    const clientSecret = String(body.clientSecret || '').trim();
    if (!clientId || !clientId.endsWith('.apps.googleusercontent.com') || (!clientSecret && !config.clientSecret)) {
      return sendError(res, 400, 'invalid_google_client', 'Enter the TVs and Limited Input devices client ID and client secret.');
    }
    config.clientId = clientId;
    if (clientSecret) config.clientSecret = clientSecret;
    config.pickerApiKey = String(body.pickerApiKey || '').trim();
    config.projectNumber = String(body.projectNumber || '').trim();
    saveConfig();
    return sendJson(res, 200, { ok: true, hasPickerConfig: !!(config.pickerApiKey && config.projectNumber) });
  }

  if (method === 'POST' && pathname === '/api/google/start') {
    const controller = requireController(req, res);
    if (!controller) return;
    if (!config.clientId || !config.clientSecret) return sendError(res, 400, 'google_config_missing', 'Save your Google OAuth client details first.');
    pollGeneration += 1;
    accessToken = '';
    accessExpiresAt = 0;
    const data = await postForm(DEVICE_ENDPOINT, { client_id: config.clientId, scope: DRIVE_SCOPE });
    if (!data.device_code || !data.user_code || !data.verification_url) {
      return sendError(res, 502, 'device_code_failed', 'Google did not return a device authorization code.');
    }
    googleAuth = {
      status: 'pending',
      deviceCode: data.device_code,
      userCode: data.user_code,
      verificationUrl: data.verification_url,
      expiresAt: Date.now() + Number(data.expires_in || 1800) * 1000,
      interval: Math.max(5, Number(data.interval || 5)),
      error: ''
    };
    setTimeout(() => pollDeviceCode(pollGeneration), googleAuth.interval * 1000);
    return sendJson(res, 200, googleStatus());
  }

  if (method === 'POST' && pathname === '/api/google/cancel') {
    const controller = requireController(req, res);
    if (!controller) return;
    pollGeneration += 1;
    googleAuth = null;
    return sendJson(res, 200, { ok: true });
  }

  if (method === 'POST' && pathname === '/api/google/revoke') {
    const controller = requireController(req, res);
    if (!controller) return;
    if (config.refreshToken) {
      await postForm(REVOKE_ENDPOINT, { token: config.refreshToken }).catch(() => {});
    }
    config.refreshToken = '';
    accessToken = '';
    accessExpiresAt = 0;
    googleAuth = null;
    pollGeneration += 1;
    saveConfig();
    library = [];
    saveLibrary();
    return sendJson(res, 200, { ok: true });
  }

  if (method === 'GET' && pathname === '/api/google/access') {
    const controller = requireController(req, res);
    if (!controller) return;
    if (!config.pickerApiKey || !config.projectNumber) {
      return sendError(res, 400, 'picker_config_missing', 'Enter the Google Picker API key and Cloud project number.');
    }
    const token = await ensureAccessToken();
    return sendJson(res, 200, {
      accessToken: token,
      expiresAt: accessExpiresAt,
      apiKey: config.pickerApiKey,
      projectNumber: config.projectNumber,
      clientId: config.clientId
    });
  }

  if (method === 'POST' && pathname === '/api/drive/select') {
    const controller = requireController(req, res);
    if (!controller) return;
    const body = await readBody(req);
    const selected = Array.isArray(body.files) ? body.files.slice(0, 500) : [];
    if (!selected.length) return sendError(res, 400, 'empty_selection', 'Choose one or more audio files.');
    const token = await ensureAccessToken();
    const accepted = [];
    for (const item of selected) {
      const id = String(item && item.id || '').trim();
      if (!/^[A-Za-z0-9_-]{5,200}$/.test(id)) continue;
      try {
        const meta = await fetchJson(DRIVE_ENDPOINT + '/' + encodeURIComponent(id) +
          '?fields=id,name,mimeType,size&supportsAllDrives=true', {
            headers: { Authorization: 'Bearer ' + token }
          });
        if (isAudio(meta)) accepted.push(cleanTrack(meta));
      } catch (_) {}
    }
    if (!accepted.length) return sendError(res, 400, 'no_audio_selected', 'The selected items were not accessible audio files.');
    const byId = new Map(library.map(track => [track.id, track]));
    accepted.forEach(track => byId.set(track.id, track));
    library = Array.from(byId.values()).slice(0, 500);
    saveLibrary();
    return sendJson(res, 200, { added: accepted.length, tracks: publicTrackList() });
  }

  if (method === 'GET' && pathname === '/api/drive/library') {
    const controller = requireController(req, res);
    if (!controller) return;
    return sendJson(res, 200, { tracks: publicTrackList(), google: googleStatus() });
  }

  if (method === 'GET' && pathname === '/api/tv/library') {
    const session = requireTv(req, res);
    if (!session) return;
    session.lastSeenAt = Date.now();
    return sendJson(res, 200, { tracks: publicTrackList() });
  }

  if (method === 'GET' && pathname === '/api/tv/commands') {
    const session = requireTv(req, res);
    if (!session) return;
    session.lastSeenAt = Date.now();
    const since = Math.max(0, Number(url.searchParams.get('since') || 0));
    const commands = session.commands.filter(item => item.id > since);
    return sendJson(res, 200, { commands: commands, latest: session.commandSeq });
  }

  if (method === 'POST' && pathname === '/api/tv/media-ticket') {
    const session = requireTv(req, res);
    if (!session) return;
    const body = await readBody(req);
    const fileId = String(body.fileId || '');
    if (!library.some(track => track.id === fileId)) return sendError(res, 404, 'track_not_found', 'This file is not in the linked Drive library.');
    const ticket = randomToken();
    mediaTickets.set(tokenHash(ticket), { fileId: fileId, session: session, expiresAt: Date.now() + MEDIA_TICKET_MS });
    return sendJson(res, 200, { url: 'http://' + req.headers.host + '/api/media/' + encodeURIComponent(fileId) + '?ticket=' + encodeURIComponent(ticket) });
  }

  if (method === 'POST' && pathname === '/api/tv/disconnect') {
    const session = requireTv(req, res);
    if (!session) return;
    tvSessions.delete(session.tokenHash);
    for (const [key, controller] of controllerSessions) if (controller.tvSession === session) controllerSessions.delete(key);
    for (const [key, ticket] of mediaTickets) if (ticket.session === session) mediaTickets.delete(key);
    return sendJson(res, 200, { ok: true });
  }

  if (method === 'POST' && pathname === '/api/tv/command') {
    const controller = requireController(req, res);
    if (!controller) return;
    const body = await readBody(req);
    const type = String(body.type || '');
    const allowed = ['search', 'text', 'toggle', 'next', 'previous', 'seek', 'volume', 'play'];
    if (allowed.indexOf(type) === -1) return sendError(res, 400, 'invalid_command', 'Unknown remote command.');
    const command = { type: type };
    if (type === 'search' || type === 'text') command.value = String(body.value || '').slice(0, 300);
    if (type === 'seek') command.value = Math.max(0, Math.min(100, Number(body.value || 0)));
    if (type === 'volume') command.value = Math.max(0, Math.min(1, Number(body.value || 0)));
    if (type === 'play') command.fileId = String(body.fileId || '').slice(0, 200);
    const id = queueCommand(controller.tvSession, command);
    return sendJson(res, 200, { ok: true, id: id });
  }

  if (method === 'GET' && pathname === '/api/remote/info') {
    const controller = requireController(req, res);
    if (!controller) return;
    return sendJson(res, 200, {
      tvName: controller.tvSession.name,
      connected: Date.now() - controller.tvSession.lastSeenAt < 15000,
      tracks: library.length,
      google: googleStatus()
    });
  }

  return sendError(res, 404, 'not_found', 'Unknown Mornye Link endpoint.');
}

async function proxyMedia(req, res, url, fileId) {
  const ticketValue = url.searchParams.get('ticket') || '';
  const ticket = mediaTickets.get(tokenHash(ticketValue));
  if (!ticket || ticket.fileId !== fileId || Date.now() > ticket.expiresAt) {
    return sendError(res, 401, 'expired_ticket', 'Request a fresh playback link from the TV player.');
  }
  ticket.session.lastSeenAt = Date.now();
  let token;
  try { token = await ensureAccessToken(); }
  catch (error) { return sendError(res, 503, 'google_unavailable', error.message); }
  const upstreamUrl = DRIVE_ENDPOINT + '/' + encodeURIComponent(fileId) + '?alt=media&supportsAllDrives=true';
  let upstream;
  try {
    upstream = await fetch(upstreamUrl, {
      headers: Object.assign({ Authorization: 'Bearer ' + token }, req.headers.range ? { Range: req.headers.range } : {})
    });
    if (upstream.status === 401) {
      accessExpiresAt = 0;
      token = await ensureAccessToken();
      upstream = await fetch(upstreamUrl, {
        headers: Object.assign({ Authorization: 'Bearer ' + token }, req.headers.range ? { Range: req.headers.range } : {})
      });
    }
  } catch (error) {
    return sendError(res, 502, 'drive_stream_failed', error.message);
  }
  const headers = {
    'Cache-Control': 'no-store',
    'Accept-Ranges': upstream.headers.get('accept-ranges') || 'bytes',
    'Content-Type': upstream.headers.get('content-type') || 'application/octet-stream'
  };
  ['content-length', 'content-range', 'etag', 'last-modified'].forEach(key => {
    const value = upstream.headers.get(key);
    if (value) headers[key] = value;
  });
  res.writeHead(upstream.status, headers);
  if (!upstream.body) return res.end();
  Readable.fromWeb(upstream.body).pipe(res);
  res.on('close', () => {
    if (!res.writableEnded && upstream.body) upstream.body.cancel().catch(() => {});
  });
}

const cleanupTimer = setInterval(() => {
  const now = Date.now();
  for (const [id, pairing] of pairs) {
    if (now > pairing.expiresAt + (pairing.paired ? PAIR_TTL_MS : 0)) pairs.delete(id);
  }
  for (const [key, ticket] of mediaTickets) {
    if (now > ticket.expiresAt) mediaTickets.delete(key);
  }
}, 60000);
cleanupTimer.unref();

const server = http.createServer(async (req, res) => {
  setCors(req, res);
  if (req.method === 'OPTIONS') {
    res.writeHead(204);
    return res.end();
  }
  const url = new URL(req.url, 'http://' + (req.headers.host || '127.0.0.1'));
  if (req.method === 'GET' && url.pathname === '/') {
    return staticFile(res, path.join(__dirname, 'remote.html'), 'text/html; charset=utf-8');
  }
  if (req.method === 'GET' && url.pathname === '/remote') {
    return staticFile(res, path.join(__dirname, 'remote.html'), 'text/html; charset=utf-8');
  }
  if (req.method === 'GET' && url.pathname === '/remote.js') {
    return staticFile(res, path.join(__dirname, 'remote.js'), 'text/javascript; charset=utf-8');
  }
  if (req.method === 'GET' && url.pathname === '/api/qr') {
    const text = url.searchParams.get('text') || '';
    if (!text || text.length > 2048) return sendError(res, 400, 'invalid_qr', 'QR text is missing or too long.');
    try {
      const png = await QRCode.toBuffer(text, { width: 320, margin: 2, errorCorrectionLevel: 'M' });
      res.writeHead(200, { 'Content-Type': 'image/png', 'Content-Length': png.length, 'Cache-Control': 'no-store' });
      return res.end(png);
    } catch (error) { return sendError(res, 500, 'qr_failed', error.message); }
  }
  if (url.pathname.indexOf('/api/media/') === 0 && req.method === 'GET') {
    return proxyMedia(req, res, url, decodeURIComponent(url.pathname.slice('/api/media/'.length)));
  }
  if (url.pathname.indexOf('/api/') === 0) {
    try { return await handleApi(req, res, url); }
    catch (error) {
      const status = error.status || 500;
      return sendError(res, status, 'server_error', error.message);
    }
  }
  return sendError(res, 404, 'not_found', 'Page not found.');
});

server.on('clientError', (_error, socket) => {
  if (socket.writable) socket.end('HTTP/1.1 400 Bad Request\r\n\r\n');
});
server.listen(PORT, HOST, () => {
  const addresses = findLocalAddress();
  process.stdout.write('\nMornye Link Helper is running.\n');
  process.stdout.write('Open the phone remote at: http://localhost:' + PORT + '/\n');
  addresses.forEach(address => process.stdout.write('LAN address: http://' + address + ':' + PORT + '\n'));
  process.stdout.write('Keep this process running while the TV is connected.\n\n');
});
process.on('SIGINT', () => server.close(() => process.exit(0)));
process.on('SIGTERM', () => server.close(() => process.exit(0)));
