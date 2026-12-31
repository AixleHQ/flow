const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { test } = require('node:test');
const vm = require('node:vm');

const { vscodeStateScript, vscodeUserSettings } = require('../index.js');

const settingsFile = () => {
  const file = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'vsc-')), 'settings.json');
  fs.writeFileSync(file, JSON.stringify({ 'workbench.colorTheme': 'Dark Modern', 'editor.fontSize': 14 }));
  return file;
};

test('vscodeUserSettings sets the theme for the scheme and keeps the rest', () => {
  const light = JSON.parse(vscodeUserSettings('light', settingsFile()));

  assert.equal(light['workbench.colorTheme'], 'Light Modern');
  assert.equal(light['editor.fontSize'], 14);
  assert.equal(JSON.parse(vscodeUserSettings('dark', settingsFile()))['workbench.colorTheme'], 'Dark Modern');
});

test('vscodeUserSettings falls back to dark for anything else', () => {
  assert.equal(JSON.parse(vscodeUserSettings('<script>', settingsFile()))['workbench.colorTheme'], 'Dark Modern');
});

test('vscodeUserSettings is null without the settings file', () => {
  assert.equal(vscodeUserSettings('light', '/nonexistent/settings.json'), null);
});

// Runs a page's script as the browser would and returns the databases it opened.
const databasesOpenedBy = async (options) => {
  const opened = [];
  const indexedDB = {
    open(name) {
      opened.push(name);
      const request = {};
      setImmediate(() => request.onerror());
      return request;
    },
  };
  const location = { host: 'localhost:18446', replace() {} };
  await vm.runInNewContext(vscodeStateScript(options), { indexedDB, location, window: { location }, setTimeout: () => {}, TextEncoder, URL });
  return opened;
};

// The names are the ones a browser listed after code-server 4.151.0 opened /workspace there.
test('the preload page resets the databases the editor of that session uses', async () => {
  const opened = await databasesOpenedBy({ settings: '{}', redirectTo: 'http://localhost:18446/t/ddd/ide/?folder=%2Fworkspace' });

  assert.deepEqual(opened, ['vscode-web-state-db-global', 'vscode-web-state-db-3322e4b4--6cef4382', 'vscode-web-db']);
});

test('the theme page leaves the open editors alone', async () => {
  assert.deepEqual(await databasesOpenedBy({ settings: '{}', redirectTo: null }), ['vscode-web-db']);
});
