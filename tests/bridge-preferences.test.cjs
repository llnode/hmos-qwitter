const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { test } = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const { stripTypeScriptTypes } = require('node:module');

function loadBridgePrefs() {
  const src = readFileSync(join(__dirname, '..', 'entry/src/main/ets/data/BridgePreferences.ets'), 'utf8');
  let js = stripTypeScriptTypes(src, { mode: 'transform' });
  js = js
    .replace(/import\s+\{[^}]+\}\s+from\s+['"][^'"]+['"];?/g, '')
    .replace(/export\s+interface\s+\w+\s*\{[\s\S]*?\}/g, '')
    .replace(/export\s+const\s+(\w+)/g, 'const $1')
    .replace(/export\s+async\s+function\s+(\w+)/g, 'async function $1')
    .replace(/export\s+function\s+(\w+)/g, 'function $1');
  const exportNames = Array.from(src.matchAll(/export\s+(?:const|async\s+function|function)\s+(\w+)/g), (m) => m[1]);
  js += '\n' + exportNames.map((n) => `exports.${n} = ${n};`).join('\n');
  const exports = {};
  vm.runInNewContext(js, { exports, encodeURIComponent, decodeURIComponent, RegExp, String, Array }, { filename: 'BridgePreferences.ets' });
  return exports;
}

const bp = loadBridgePrefs();

test('normalizeBridgeUrl trims slashes and validates http/https origin', () => {
  assert.equal(bp.normalizeBridgeUrl('http://198.51.100.10:8080///'), 'http://198.51.100.10:8080');
  assert.equal(bp.normalizeBridgeUrl(' https://relay.example.com/ '), 'https://relay.example.com');
  assert.equal(bp.normalizeBridgeUrl('ftp://relay.example.com'), '');
  assert.equal(bp.normalizeBridgeUrl('http://bad host:8080'), '');
  assert.equal(bp.normalizeBridgeUrl(''), '');
});

test('isBridgeConfigured enforces enabled + valid URL + >=16 char token', () => {
  assert.equal(bp.isBridgeConfigured(true, 'https://relay.example.com', 'qwb_1234567890abcdef'), true);
  assert.equal(bp.isBridgeConfigured(false, 'https://relay.example.com', 'qwb_1234567890abcdef'), false);
  assert.equal(bp.isBridgeConfigured(true, 'https://relay.example.com', 'short'), false);
  assert.equal(bp.isBridgeConfigured(true, '', 'qwb_1234567890abcdef'), false);
});

test('buildBridgeMediaProxyUrl only rewrites allowlisted X CDN HTTPS hosts when enabled', () => {
  const proxied = bp.buildBridgeMediaProxyUrl(
    'https://pbs.twimg.com/media/abc.jpg',
    'https://relay.example.com/',
    'qwb_1234567890abcdef',
    true
  );
  assert.equal(
    proxied,
    'https://relay.example.com/api/v1/media/proxy?url=https%3A%2F%2Fpbs.twimg.com%2Fmedia%2Fabc.jpg&token=qwb_1234567890abcdef'
  );
  // Disabled leaves URL untouched
  assert.equal(
    bp.buildBridgeMediaProxyUrl('https://pbs.twimg.com/media/abc.jpg', 'https://relay.example.com', 'qwb_1234567890abcdef', false),
    'https://pbs.twimg.com/media/abc.jpg'
  );
  // Non-X host is NEVER proxied (SSRF defense-in-depth)
  assert.equal(
    bp.buildBridgeMediaProxyUrl('https://evil.example.com/a.jpg', 'https://relay.example.com', 'qwb_1234567890abcdef', true),
    'https://evil.example.com/a.jpg'
  );
});

test('extractBridgeProxyTarget, unwrapBridgeMediaUrl, rewrapBridgeMediaUrl, and isTrustedBridgeMediaProxyUrl handle proxied video/photo URLs safely', () => {
  const rawVideo = 'https://video.twimg.com/amplify_video/123/vid/avc1/1280x720/clip.mp4?tag=29';
  const proxied = bp.buildBridgeMediaProxyUrl(rawVideo, 'https://relay.example.com/', 'qwb_1234567890abcdef', true);
  assert.equal(bp.extractBridgeProxyTarget(proxied), rawVideo);
  assert.equal(bp.unwrapBridgeMediaUrl(proxied), rawVideo);
  assert.equal(bp.unwrapBridgeMediaUrl(rawVideo), rawVideo);

  const rewrapped = bp.rewrapBridgeMediaUrl(proxied, 'https://video.twimg.com/amplify_video/123/pl/seg1.m4s');
  assert.equal(
    rewrapped,
    'https://relay.example.com/api/v1/media/proxy?url=https%3A%2F%2Fvideo.twimg.com%2Famplify_video%2F123%2Fpl%2Fseg1.m4s&token=qwb_1234567890abcdef'
  );
  assert.equal(bp.rewrapBridgeMediaUrl(rawVideo, 'https://video.twimg.com/amplify_video/123/pl/seg1.m4s'),
    'https://video.twimg.com/amplify_video/123/pl/seg1.m4s');

  assert.equal(bp.isTrustedBridgeMediaProxyUrl(proxied, 'https://relay.example.com', ['video.twimg.com']), true);
  assert.equal(bp.isTrustedBridgeMediaProxyUrl(proxied, 'https://relay.example.com', ['pbs.twimg.com']), false);
  assert.equal(bp.isTrustedBridgeMediaProxyUrl(proxied, 'https://other-relay.example.com', ['video.twimg.com']), false);

  const evilProxy = 'https://relay.example.com/api/v1/media/proxy?url=' +
    encodeURIComponent('https://evil.example.com/clip.mp4') + '&token=qwb_1234567890abcdef';
  assert.equal(bp.extractBridgeProxyTarget(evilProxy), '');
  assert.equal(bp.isTrustedBridgeMediaProxyUrl(evilProxy, 'https://relay.example.com', ['video.twimg.com']), false);
});
