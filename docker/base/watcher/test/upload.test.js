const assert = require('node:assert/strict');
const { test } = require('node:test');

const { handleUpload, uploadFileName } = require('../index.js');

const now = new Date('2026-09-28T03:04:05.678Z');

test('uploadFileName names an image by its type', () => {
  assert.equal(
    uploadFileName('image/png', now, () => 0.5),
    'paste-20260928-030405-8000.png',
  );
  assert.equal(
    uploadFileName('image/jpeg; charset=binary', now, () => 0),
    'paste-20260928-030405-0000.jpg',
  );
  assert.equal(
    uploadFileName('IMAGE/WEBP', now, () => 0),
    'paste-20260928-030405-0000.webp',
  );
});

test('uploadFileName refuses what an agent CLI cannot attach', () => {
  assert.equal(uploadFileName('image/svg+xml', now), null);
  assert.equal(uploadFileName('text/plain', now), null);
  assert.equal(uploadFileName(undefined, now), null);
});

function fakeResponse() {
  const res = { headers: {} };
  res.setHeader = (name, value) => (res.headers[name] = value);
  res.writeHead = (status) => (res.status = status);
  res.end = (body) => (res.body = JSON.parse(body));
  return res;
}

test('handleUpload refuses with a code and a message the browser shows', () => {
  const res = fakeResponse();

  handleUpload({ method: 'POST', headers: { 'content-type': 'image/svg+xml' } }, res);

  assert.equal(res.status, 415);
  assert.equal(res.headers['Content-Type'], 'application/json');
  assert.deepEqual(res.body, {
    code: 'unsupported_type',
    message: 'Only PNG, JPEG, GIF and WebP images can be pasted',
  });
});

test('handleUpload refuses an image over the limit before reading it', () => {
  const res = fakeResponse();

  handleUpload({ method: 'POST', headers: { 'content-type': 'image/png', 'content-length': String(1024 ** 3) } }, res);

  assert.equal(res.status, 413);
  assert.equal(res.body.code, 'too_large');
  assert.match(res.body.message, /^Images are limited to /);
});
