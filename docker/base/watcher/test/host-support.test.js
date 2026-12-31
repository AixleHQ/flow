// The entrypoint and host-support.sh (docs/design/agent-runtimes/runner-host-mode.md
// §3.5): the entrypoint still ends in "Container ready.", the container keeps its
// bindings, and with AIXLE_BIND_HOST every service listens on loopback only. The
// scripts run in a sandbox: their /opt paths are rewritten into a temporary
// directory and the services are stubs that bind the port they are given.
const assert = require('node:assert/strict');
const { spawn, spawnSync } = require('node:child_process');
const fs = require('node:fs');
const net = require('node:net');
const os = require('node:os');
const path = require('node:path');
const { test } = require('node:test');

const BASE = path.join(__dirname, '..', '..');
const hasProc = fs.existsSync('/proc/net/tcp');

const STUB_SERVER = (parse) => `#!${process.execPath}
const net = require('net');
const args = process.argv.slice(2);
const flag = (name, fallback) => { const i = args.indexOf(name); return i < 0 ? fallback : args[i + 1]; };
${parse}
net.createServer().listen(Number(port), host, () => {
  require('fs').appendFileSync(process.env.STUB_LOG, process.argv[1].split('/').pop() + ' ' + args.join(' ') + ' WATCHER_HOST=' + (process.env.WATCHER_HOST || '') + '\\n');
});
setInterval(() => {}, 1000);
`;

const STUBS = {
  ttyd: STUB_SERVER("const host = flag('-i', '::'); const port = flag('-p');"),
  // STUB_MITM_EXIT_MS ends mitmdump alone, as a crash would.
  mitmdump: STUB_SERVER("const host = flag('--listen-host'); const port = flag('--listen-port');")
    .replace('setInterval(() => {}, 1000);',
      'setInterval(() => {}, 1000);\nif (process.env.STUB_MITM_EXIT_MS) setTimeout(() => process.exit(1), Number(process.env.STUB_MITM_EXIT_MS));'),
  'code-server-oss': STUB_SERVER("const host = flag('--host'); const port = flag('--port');"),
  // The watcher is `node index.js`; the stub node listens as index.js does.
  node: STUB_SERVER("const host = process.env.WATCHER_HOST || '0.0.0.0'; const port = process.env.WATCHER_PORT;"),
  tmux: '#!/bin/sh\nexit 0\n',
  python3: '#!/bin/sh\nexit 0\n',
  jq: '#!/bin/bash\ncat "${@: -1}"\n',
};

function freePorts(n) {
  return Promise.all(Array.from({ length: n }, () => new Promise((resolve) => {
    const s = net.createServer().listen(0, '127.0.0.1', () => { const { port } = s.address(); s.close(() => resolve(port)); });
  })));
}

function sandbox() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'host-support-'));
  // One pass, so a path that already holds the sandbox's directory is not rewritten twice.
  const rewrite = (file) => fs.readFileSync(file, 'utf8')
    // A path after a variable ("$AIXLE_HOST_ROOT/tmp") is the script's own and stays.
    .replace(/(?<![}\w])\/(opt\/(?:mitm|watcher|code-server|aixle)|dev\/shm\/tmux|etc|app|tmp)(?=[/'"\s]|$)/g, (m, p) => `${dir}/${p === 'dev/shm/tmux' ? 'shm' : p}`);
  const put = (dest, content, mode = 0o755) => {
    fs.mkdirSync(path.dirname(dest), { recursive: true });
    fs.writeFileSync(dest, content, { mode });
  };
  put(`${dir}/app/entrypoint.sh`, rewrite(path.join(BASE, 'entrypoint.sh')));
  put(`${dir}/opt/aixle/host-support.sh`, rewrite(path.join(BASE, 'host', 'host-support.sh')));
  put(`${dir}/opt/mitm/start-mitm.sh`, rewrite(path.join(BASE, 'logger', 'start-mitm.sh')));
  put(`${dir}/opt/mitm/mitm-env.sh`, rewrite(path.join(BASE, 'logger', 'mitm-env.sh')));
  put(`${dir}/opt/watcher/index.js`, '');
  put(`${dir}/opt/mitm/http2-logger.js`, '', 0o644);
  put(`${dir}/opt/code-server/default-settings.json`, '{}', 0o644);
  put(`${dir}/opt/code-server/bin/code-server-oss`, STUBS['code-server-oss']);
  for (const name of ['ttyd', 'mitmdump', 'node', 'tmux', 'python3', 'jq']) put(`${dir}/bin/${name}`, STUBS[name]);
  fs.mkdirSync(`${dir}/home`);
  fs.mkdirSync(`${dir}/etc`);
  fs.mkdirSync(`${dir}/host/tmp`, { recursive: true });
  fs.mkdirSync(`${dir}/tmp`);
  return dir;
}

async function runEntrypoint(extraEnv) {
  const dir = sandbox();
  const [tty, view, watcher, vscode, mitm] = await freePorts(5);
  const env = {
    PATH: `${dir}/bin:${process.env.PATH}`,
    HOME: `${dir}/home`,
    WORKSPACE: `${dir}/workspace`,
    STUB_LOG: `${dir}/stub.log`,
    TTYD_PORT: String(tty), VIEW_PORT: String(view), WATCHER_PORT: String(watcher),
    VSCODE_PORT: String(vscode), MITM_PROXY_PORT: String(mitm),
    ROUTE_TOKEN: 'route', VSCODE_TOKEN: 'token',
    ...extraEnv(dir),
  };
  // The entrypoint ends by running its arguments: the kernel's table of listening
  // sockets is read then, while the services are up.
  const ports = [tty, view, watcher, vscode, mitm];
  // A process group of its own, so the stubs it leaves running are ended with it.
  const child = spawn('bash', [`${dir}/app/entrypoint.sh`, 'bash', '-c', 'cat /proc/net/tcp /proc/net/tcp6'],
    { env, stdio: ['ignore', 'pipe', 'pipe'], detached: true });
  let out = '';
  child.stdout.on('data', (d) => { out += d; });
  child.stderr.on('data', (d) => { out += d; });
  // The stubs outlive the command and hold its pipes: wait for the command, not the pipes.
  await new Promise((resolve) => child.on('exit', resolve));
  await new Promise((resolve) => setTimeout(resolve, 100));
  try { process.kill(-child.pid, 'SIGKILL'); } catch { /* already gone */ }
  const read = (file) => (fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : null);
  const paneLog = `${dir}/host/tmp/terminal_output.log`;
  const result = {
    out, ports,
    stubs: read(env.STUB_LOG) || '',
    hostShellConf: read(`${dir}/etc/aixle-host-shell.conf`),
    hostPaneLogMode: fs.existsSync(paneLog) ? fs.statSync(paneLog).mode & 0o777 : null,
  };
  fs.rmSync(dir, { recursive: true, force: true });
  return result;
}

// The listening sockets of /proc/net/tcp{,6} on the given ports, as "address:port".
function listeners(out, ports) {
  const found = [];
  for (const line of out.split('\n')) {
    const [, local, , state] = line.trim().split(/\s+/);
    if (state !== '0A' || !local) continue;
    const [hex, portHex] = local.split(':');
    const port = parseInt(portHex, 16);
    if (!ports.includes(port)) continue;
    const bytes = hex.match(/../g).reverse().map((b) => parseInt(b, 16));
    // IPv4 is one little-endian word; IPv6 is four, so this reads the words' bytes in order.
    const address = hex.length === 8 ? bytes.join('.') : hex.match(/.{8}/g).map((w) => w.match(/../g).reverse().join('')).join('');
    found.push(`${address === '00000000000000000000000000000000' ? '::' : address}:${port}`);
  }
  return found;
}

test('the entrypoint of an agent container still ends in "Container ready." and binds as before', { skip: !hasProc }, async () => {
  const { out, stubs, ports } = await runEntrypoint(() => ({}));
  const ready = out.indexOf('Container ready.');
  assert.ok(ready >= 0, out);
  assert.match(stubs, /mitmdump .*--listen-host 0\.0\.0\.0/);
  assert.match(stubs, /code-server-oss .*--host 0\.0\.0\.0/);
  assert.match(stubs, /WATCHER_HOST=0\.0\.0\.0/);
  assert.doesNotMatch(stubs, /ttyd .*-i /);
  assert.ok(listeners(out, ports).length >= 4, out);
});

// Without the flag code-server's build reports usage to coder.com, whatever the settings say.
test('the IDE starts with its telemetry off', { skip: !hasProc }, async () => {
  const { stubs } = await runEntrypoint(() => ({}));
  assert.match(stubs, /code-server-oss .*--disable-telemetry/);
});

test('with AIXLE_BIND_HOST every service listens on 127.0.0.1 only', { skip: !hasProc }, async () => {
  const { out, stubs, ports } = await runEntrypoint((dir) => ({
    AIXLE_BIND_HOST: '127.0.0.1',
    AIXLE_HOST_SUPPORT: 'true',
    AIXLE_HOST_ROOT: `${dir}/host`,
    AIXLE_PANE_SHELL: `${dir}/opt/aixle/host-bin/host-shell`,
    AIXLE_ENV_FILE: '/var/lib/aixle-runner/host/key/env',
    MITMPROXY_DIR: `${dir}/mitm`,
  }));
  assert.ok(out.includes('Container ready.'), out);
  const found = listeners(out, ports);
  assert.ok(found.length >= 5, `${found}\n${out}`);
  for (const addr of found) assert.match(addr, /^127\.0\.0\.1:/, `${addr} listens beyond loopback`);
  assert.equal((stubs.match(/ttyd .*-i 127\.0\.0\.1/g) || []).length, 2);
});

test('host-support.sh in a host-mode session writes the pane log through the machine root and sets no proxy variable', { skip: !hasProc }, async () => {
  const { out, hostShellConf, hostPaneLogMode } = await runEntrypoint((d) => ({
    AIXLE_BIND_HOST: '127.0.0.1',
    AIXLE_HOST_SUPPORT: 'true',
    AIXLE_HOST_ROOT: `${d}/host`,
    AIXLE_PANE_SHELL: `${d}/opt/aixle/host-bin/host-shell`,
    AIXLE_ENV_FILE: '/var/lib/aixle-runner/host/key/env',
    MITMPROXY_DIR: `${d}/mitm`,
  }));
  assert.ok(out.includes('Container ready.'), out);
  assert.equal(hostPaneLogMode, 0o666);
  assert.match(hostShellConf, /AIXLE_ENV_FILE=\/var\/lib\/aixle-runner\/host\/key\/env/);
  assert.doesNotMatch(out, /HTTP\/2 logger enabled/);
});

// host-support.sh as the support container's command, with mitmdump ending after
// `mitmExitMs`. Resolves with how long the script ran, or null when it was still
// running at `limitMs`.
async function runSupportCommand(mitmExitMs, limitMs) {
  const dir = sandbox();
  fs.mkdirSync(`${dir}/workspace`);
  const [tty, view, watcher, vscode, mitm] = await freePorts(5);
  const env = {
    PATH: `${dir}/bin:${process.env.PATH}`,
    HOME: `${dir}/home`,
    WORKSPACE: `${dir}/workspace`,
    STUB_LOG: `${dir}/stub.log`,
    STUB_MITM_EXIT_MS: String(mitmExitMs),
    TTYD_PORT: String(tty), VIEW_PORT: String(view), WATCHER_PORT: String(watcher),
    VSCODE_PORT: String(vscode), MITM_PROXY_PORT: String(mitm),
    ROUTE_TOKEN: 'route', VSCODE_TOKEN: 'token',
    AIXLE_BIND_HOST: '127.0.0.1',
    AIXLE_HOST_SUPPORT: 'true',
    AIXLE_HOST_ROOT: `${dir}/host`,
    AIXLE_PANE_SHELL: `${dir}/opt/aixle/host-bin/host-shell`,
    AIXLE_ENV_FILE: '/var/lib/aixle-runner/host/key/env',
    MITMPROXY_DIR: `${dir}/mitm`,
  };
  const started = Date.now();
  const child = spawn('bash', [`${dir}/opt/aixle/host-support.sh`], { env, stdio: 'ignore', detached: true });
  const ran = await new Promise((resolve) => {
    const timer = setTimeout(() => resolve(null), limitMs);
    child.on('exit', () => { clearTimeout(timer); resolve(Date.now() - started); });
  });
  try { process.kill(-child.pid, 'SIGKILL'); } catch { /* already gone */ }
  fs.rmSync(dir, { recursive: true, force: true });
  return ran;
}

test('the support container ends when mitmdump dies, and not before', { skip: !hasProc }, async () => {
  const ranMs = await runSupportCommand(4000, 30000);
  assert.notEqual(ranMs, null, 'the script outlived a dead mitmdump');
  assert.ok(ranMs >= 3000, `the script ended after ${ranMs} ms, before mitmdump died`);
});

test('mitm-env.sh prints one variable list for the proxy, with and without a combined bundle', () => {
  const run = (combined) => spawnSync('bash', ['-c',
    `source ${path.join(BASE, 'logger', 'mitm-env.sh')}; mitm_env_vars /ca.pem '${combined}' /system.pem 127.0.0.1 8888 /kit/http2-logger.js`],
  { env: { PATH: process.env.PATH, NODE_OPTIONS: '--max-old-space-size=64' }, encoding: 'utf8' }).stdout.split('\n');
  const withBundle = run('/combined.pem');
  for (const line of ['NODE_EXTRA_CA_CERTS=/ca.pem', 'SSL_CERT_FILE=/combined.pem', 'CURL_CA_BUNDLE=/combined.pem',
    'REQUESTS_CA_BUNDLE=/combined.pem', 'GIT_SSL_CAINFO=/combined.pem', 'HTTP_PROXY=http://127.0.0.1:8888',
    'HTTPS_PROXY=http://127.0.0.1:8888', 'NO_PROXY=localhost,127.0.0.1,::1', 'MITM_LOG_PATH=/var/log/mitm/http.log',
    'NODE_OPTIONS=--max-old-space-size=64 --require /kit/http2-logger.js']) {
    assert.ok(withBundle.includes(line), `${line} missing from ${withBundle}`);
  }
  assert.ok(!withBundle.some((l) => l.startsWith('MITM_TRACKED_DOMAINS=')));
  const without = run('');
  assert.ok(without.includes('SSL_CERT_FILE=/system.pem'));
  assert.ok(!without.some((l) => l.startsWith('CURL_CA_BUNDLE=')));
});