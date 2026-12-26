const assert = require('node:assert/strict');
const { test } = require('node:test');

const { safePreloadTarget } = require('../index.js');

test('safePreloadTarget allows only the serving host under /t/', () => {
  const host = 'flow.example.com';

  assert.equal(
    safePreloadTarget('https://flow.example.com/t/abc/ide/?folder=/workspace', host),
    'https://flow.example.com/t/abc/ide/?folder=/workspace',
  );
  assert.equal(safePreloadTarget('/t/abc/ide/', host), 'http://flow.example.com/t/abc/ide/');
  assert.equal(safePreloadTarget('https://evil.example/t/abc/ide/', host), null);
  assert.equal(safePreloadTarget('//evil.example/t/abc/', host), null);
  assert.equal(safePreloadTarget('javascript:alert(1)', host), null);
  assert.equal(safePreloadTarget('/somewhere-else', host), null);
  assert.equal(safePreloadTarget(null, host), null);
});
