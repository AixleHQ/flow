const assert = require('node:assert/strict');
const { test } = require('node:test');

const { isIgnored } = require('../index.js');

test('isIgnored skips dependency folders and everything in them', () => {
  assert.equal(isIgnored('/workspace/repo/client/node_modules', '/workspace'), true);
  assert.equal(isIgnored('/workspace/repo/client/node_modules/react/index.js', '/workspace'), true);
  assert.equal(isIgnored('/workspace/repo/.git/HEAD', '/workspace'), true);
  assert.equal(isIgnored('/workspace/repo/log/test.log', '/workspace'), true);
});

test('isIgnored keeps the files of the project', () => {
  assert.equal(isIgnored('/workspace', '/workspace'), false);
  assert.equal(isIgnored('/workspace/outputs/summary.md', '/workspace'), false);
  assert.equal(isIgnored('/workspace/repo/node_modules.md', '/workspace'), false);
});

test('isIgnored looks only below the watched directory', () => {
  assert.equal(isIgnored('/tmp/cache/workspace/app.js', '/tmp/cache/workspace'), false);
});
