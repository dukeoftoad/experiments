'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const net = require('node:net');
const { spawn } = require('node:child_process');

async function freePort() {
  const listener = net.createServer();
  await new Promise((resolve, reject) => {
    listener.once('error', reject);
    listener.listen(0, '127.0.0.1', resolve);
  });
  const port = listener.address().port;
  await new Promise(resolve => listener.close(resolve));
  return port;
}

async function jsonRequest(base, route, options) {
  const response = await fetch(base + route, options);
  let data = {};
  try { data = await response.json(); } catch (_) {}
  return { status: response.status, data: data };
}

test('helper serves the phone portal and pairs a scoped TV remote', { timeout: 20000 }, async t => {
  const port = await freePort();
  const base = 'http://127.0.0.1:' + port;
  const dataDir = fs.mkdtempSync(path.join(os.tmpdir(), 'mornye-link-test-'));
  const child = spawn(process.execPath, [path.join(__dirname, '..', 'server.js')], {
    cwd: path.join(__dirname, '..'),
    env: Object.assign({}, process.env, {
      MORNYE_LINK_HOST: '127.0.0.1',
      MORNYE_LINK_PORT: String(port),
      MORNYE_LINK_DATA: dataDir
    }),
    stdio: ['ignore', 'pipe', 'pipe']
  });
  let logs = '';
  child.stdout.on('data', chunk => { logs += chunk.toString(); });
  child.stderr.on('data', chunk => { logs += chunk.toString(); });
  t.after(async () => {
    if (child.exitCode === null) child.kill('SIGTERM');
    await new Promise(resolve => {
      if (child.exitCode !== null) return resolve();
      const timer = setTimeout(resolve, 1500);
      child.once('exit', () => { clearTimeout(timer); resolve(); });
    });
    fs.rmSync(dataDir, { recursive: true, force: true });
  });

  let ready = false;
  for (let i = 0; i < 80; i++) {
    if (child.exitCode !== null) break;
    try {
      const response = await fetch(base + '/api/health');
      if (response.ok) { ready = true; break; }
    } catch (_) {}
    await new Promise(resolve => setTimeout(resolve, 100));
  }
  assert.equal(ready, true, 'helper did not start: ' + logs);

  const health = await jsonRequest(base, '/api/health');
  assert.equal(health.status, 200);
  assert.equal(health.data.name, 'Mornye Link Helper');

  const page = await fetch(base + '/remote');
  assert.equal(page.status, 200);
  assert.match(await page.text(), /Connect this phone/);
  const script = await fetch(base + '/remote.js');
  assert.equal(script.status, 200);

  const invalid = await jsonRequest(base, '/api/pair/create', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ name: 'Test TV', remoteBase: 'https://example.com' })
  });
  assert.equal(invalid.status, 400);

  const created = await jsonRequest(base, '/api/pair/create', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ name: 'Test LG TV', remoteBase: base })
  });
  assert.equal(created.status, 200);
  assert.match(created.data.qrDataUrl, /^data:image\/png;base64,/);
  assert.match(created.data.code, /^\d{6}$/);

  const pending = await jsonRequest(base, '/api/pair/status?pairId=' + encodeURIComponent(created.data.pairId));
  assert.equal(pending.data.status, 'pending');

  const wrongCode = created.data.code === '000000' ? '000001' : '000000';
  const rejected = await jsonRequest(base, '/api/pair/approve', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ pairId: created.data.pairId, code: wrongCode })
  });
  assert.equal(rejected.status, 403);

  const approved = await jsonRequest(base, '/api/pair/approve', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ pairId: created.data.pairId, code: created.data.code })
  });
  assert.equal(approved.status, 200);
  assert.ok(approved.data.controllerToken);

  const paired = await jsonRequest(base, '/api/pair/status?pairId=' + encodeURIComponent(created.data.pairId));
  assert.equal(paired.data.status, 'paired');
  assert.ok(paired.data.tvToken);

  const tvHeaders = { Authorization: 'Bearer ' + paired.data.tvToken };
  const controllerHeaders = { Authorization: 'Bearer ' + approved.data.controllerToken };
  const tvLibrary = await jsonRequest(base, '/api/tv/library', { headers: tvHeaders });
  assert.equal(tvLibrary.status, 200);
  assert.deepEqual(tvLibrary.data.tracks, []);

  const remoteInfo = await jsonRequest(base, '/api/remote/info', { headers: controllerHeaders });
  assert.equal(remoteInfo.status, 200);
  assert.equal(remoteInfo.data.tvName, 'Test LG TV');

  const sent = await jsonRequest(base, '/api/tv/command', {
    method: 'POST',
    headers: Object.assign({ 'Content-Type': 'application/json' }, controllerHeaders),
    body: JSON.stringify({ type: 'search', value: 'jazz' })
  });
  assert.equal(sent.status, 200);

  const commands = await jsonRequest(base, '/api/tv/commands?since=0', { headers: tvHeaders });
  assert.equal(commands.status, 200);
  assert.equal(commands.data.commands.length, 1);
  assert.equal(commands.data.commands[0].command.value, 'jazz');

  const missingTicket = await jsonRequest(base, '/api/tv/media-ticket', {
    method: 'POST',
    headers: Object.assign({ 'Content-Type': 'application/json' }, tvHeaders),
    body: JSON.stringify({ fileId: 'not-in-library' })
  });
  assert.equal(missingTicket.status, 404);

  const disconnected = await jsonRequest(base, '/api/tv/disconnect', {
    method: 'POST',
    headers: Object.assign({ 'Content-Type': 'application/json' }, tvHeaders),
    body: '{}'
  });
  assert.equal(disconnected.status, 200);

  const refused = await jsonRequest(base, '/api/tv/library', { headers: tvHeaders });
  assert.equal(refused.status, 401);
});
