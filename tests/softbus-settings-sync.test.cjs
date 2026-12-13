const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { test } = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const { stripTypeScriptTypes } = require('node:module');

function loadModule(relPath, injected = {}) {
  const src = readFileSync(join(__dirname, '..', relPath), 'utf8');
  let js = stripTypeScriptTypes(src, { mode: 'transform' });
  js = js
    .replace(/import\s+[\s\S]*?from\s+['"][^'"]+['"];?/g, '')
    .replace(/export\s+interface\s+\w+\s*\{[\s\S]*?\}/g, '')
    .replace(/export\s+type\s+\w+\s*=[\s\S]*?;/g, '')
    .replace(/export\s+const\s+(\w+)/g, 'const $1')
    .replace(/export\s+async\s+function\s+(\w+)/g, 'async function $1')
    .replace(/export\s+function\s+(\w+)/g, 'function $1');
  const exportNames = Array.from(src.matchAll(/export\s+(?:const|async\s+function|function)\s+(\w+)/g), (m) => m[1]);
  js += '\n' + exportNames.map((n) => `exports.${n} = ${n};`).join('\n');
  const exports = {};
  vm.runInNewContext(
    js,
    {
      exports,
      Math,
      JSON,
      Number,
      String,
      Array,
      Object,
      RegExp,
      ...injected
    },
    { filename: relPath }
  );
  return exports;
}

const density = loadModule('entry/src/main/ets/core/FeedDensityPolicy.ets');
const codec = loadModule('entry/src/main/ets/core/SoftBusSettingsCodec.ets', {
  DEFAULT_FEED_DENSITY: density.DEFAULT_FEED_DENSITY,
  normalizeFeedDensity: density.normalizeFeedDensity
});

function baseSettings(overrides = {}) {
  return {
    accent: '#1685C7',
    feedDensity: 'default',
    tabMaterial: 1,
    tabHeight: 56,
    tabLabels: false,
    composeGripAware: false,
    launcherIcon: 'qwitter_lg_04_01',
    appLanguage: 'zh-Hans',
    translationLanguage: 'zh-Hans',
    imageQuality: 'orig',
    videoQuality: '1080p',
    qpushAutoEnabled: true,
    bridgeEnabled: true,
    bridgeUrl: 'https://relay.example.com',
    bridgeToken: 'qwb_example_token_123456',
    bridgeProxyMedia: true,
    bridgePushEnabled: true,
    bridgePushProvider: 'qpush',
    bridgeQpushKey: '',
    bridgeMeowNick: '',
    bridgeWebhookUrl: '',
    ...overrides
  };
}

test('buildSoftBusSettingsKey isolates keys per QID and rejects empty qidSub', () => {
  assert.equal(codec.buildSoftBusSettingsKey(''), '');
  assert.equal(codec.buildSoftBusSettingsKey('   '), '');

  const k1 = codec.buildSoftBusSettingsKey('qid-user-alpha@example.com');
  const k1Again = codec.buildSoftBusSettingsKey(' qid-user-alpha@example.com ');
  const k2 = codec.buildSoftBusSettingsKey('qid-user-beta@example.com');
  const kCollideSanitizeA = codec.buildSoftBusSettingsKey('user/a:1');
  const kCollideSanitizeB = codec.buildSoftBusSettingsKey('user_a_1');

  assert.equal(k1, k1Again);
  assert.ok(k1.startsWith(codec.SOFTBUS_KEY_PREFIX));
  assert.notEqual(k1, k2);
  // FNV-1a suffix guarantees keys with identical sanitized prefixes remain distinct
  assert.notEqual(kCollideSanitizeA, kCollideSanitizeB);
  assert.match(k1, /^settings:v1:[A-Za-z0-9_-]+_[0-9a-f]{8}$/);
});

test('serializeSoftBusEnvelope + parseSoftBusEnvelope round-trip with and without bridge config', () => {
  const envWithBridge = {
    schemaVersion: 1,
    qidSub: 'qid_sub_1001',
    deviceId: 'qyx-phone-01',
    deviceName: 'HUAWEI Mate 70 Pro',
    updatedAtMs: 1765000000000,
    revision: 7,
    includesBridge: true,
    settings: baseSettings({ feedDensity: 'compact', tabLabels: true })
  };
  const raw = codec.serializeSoftBusEnvelope(envWithBridge);
  const parsed = codec.parseSoftBusEnvelope(raw);
  assert.ok(parsed);
  assert.equal(parsed.qidSub, 'qid_sub_1001');
  assert.equal(parsed.deviceId, 'qyx-phone-01');
  assert.equal(parsed.deviceName, 'HUAWEI Mate 70 Pro');
  assert.equal(parsed.updatedAtMs, 1765000000000);
  assert.equal(parsed.revision, 7);
  assert.equal(parsed.includesBridge, true);
  assert.equal(parsed.settings.feedDensity, 'compact');
  assert.equal(parsed.settings.tabLabels, true);
  assert.equal(parsed.settings.bridgeUrl, 'https://relay.example.com');
  assert.equal(parsed.settings.bridgeToken, 'qwb_example_token_123456');

  const envNoBridge = { ...envWithBridge, includesBridge: false };
  const parsedNoBridge = codec.parseSoftBusEnvelope(codec.serializeSoftBusEnvelope(envNoBridge));
  assert.ok(parsedNoBridge);
  assert.equal(parsedNoBridge.includesBridge, false);
  assert.equal(parsedNoBridge.settings.bridgeUrl, undefined);
  assert.equal(parsedNoBridge.settings.bridgeToken, undefined);

  // Reject malformed payloads
  assert.equal(codec.parseSoftBusEnvelope(''), null);
  assert.equal(codec.parseSoftBusEnvelope('not json'), null);
  assert.equal(codec.parseSoftBusEnvelope('{"schemaVersion":0,"qidSub":"a","deviceId":"b","settings":{}}'), null);
  assert.equal(codec.parseSoftBusEnvelope('{"schemaVersion":1,"qidSub":"","deviceId":"b","settings":{}}'), null);
});

test('shouldAcceptRemoteEnvelope enforces QID gate, QID isolation, anti-echo, LWW ordering, and bridge toggle', () => {
  const local = baseSettings();
  const remoteEnv = {
    schemaVersion: 1,
    qidSub: 'qid_user_A',
    deviceId: 'qyx-tablet-02',
    deviceName: 'HUAWEI MatePad Pro',
    updatedAtMs: 2000,
    revision: 3,
    includesBridge: true,
    settings: baseSettings({ feedDensity: 'compact' })
  };

  const check = (env, localQid, localDev, lastAt, lastRev, localSnap, syncBridge) => {
    const r = codec.shouldAcceptRemoteEnvelope(env, localQid, localDev, lastAt, lastRev, localSnap, syncBridge);
    return { accept: r.accept, reason: r.reason };
  };

  // 1. Reject when local terminal is NOT signed into QID
  assert.deepEqual(
    check(remoteEnv, '', 'qyx-phone-01', 1000, 2, local, true),
    { accept: false, reason: 'not_signed_in_qid' }
  );

  // 2. Reject when local terminal is signed into a DIFFERENT QID
  assert.deepEqual(
    check(remoteEnv, 'qid_user_B', 'qyx-phone-01', 1000, 2, local, true),
    { accept: false, reason: 'qid_mismatch' }
  );

  // 3. Reject self-echo from same deviceId
  assert.deepEqual(
    check(remoteEnv, 'qid_user_A', 'qyx-tablet-02', 1000, 2, local, true),
    { accept: false, reason: 'self_echo' }
  );

  // 4. Reject stale timestamp or stale revision at equal timestamp
  assert.deepEqual(
    check({ ...remoteEnv, updatedAtMs: 999 }, 'qid_user_A', 'qyx-phone-01', 1000, 2, local, true),
    { accept: false, reason: 'stale_timestamp' }
  );
  assert.deepEqual(
    check({ ...remoteEnv, updatedAtMs: 1000, revision: 2 }, 'qid_user_A', 'qyx-phone-01', 1000, 2, local, true),
    { accept: false, reason: 'stale_revision' }
  );

  // 5. Reject identical content even with newer timestamp
  assert.deepEqual(
    check({ ...remoteEnv, settings: baseSettings() }, 'qid_user_A', 'qyx-phone-01', 1000, 2, local, true),
    { accept: false, reason: 'identical_content' }
  );

  // 6. Accept valid newer remote change from another device on same QID
  assert.deepEqual(
    check(remoteEnv, 'qid_user_A', 'qyx-phone-01', 1000, 2, local, true),
    { accept: true, reason: 'ok' }
  );

  // 7. Accept when timestamp ties but revision is strictly newer
  assert.deepEqual(
    check({ ...remoteEnv, updatedAtMs: 1000, revision: 3 }, 'qid_user_A', 'qyx-phone-01', 1000, 2, local, true),
    { accept: true, reason: 'ok' }
  );

  // 8. When only bridge fields changed and localSyncBridge is false, ignore as identical_content
  const bridgeOnlyDiff = {
    ...remoteEnv,
    settings: baseSettings({ bridgeUrl: 'https://other-relay.example.com' })
  };
  assert.deepEqual(
    check(bridgeOnlyDiff, 'qid_user_A', 'qyx-phone-01', 1000, 2, local, false),
    { accept: false, reason: 'identical_content' }
  );
  assert.deepEqual(
    check(bridgeOnlyDiff, 'qid_user_A', 'qyx-phone-01', 1000, 2, local, true),
    { accept: true, reason: 'ok' }
  );
});

test('local settings change hook suppresses notifications while applying remote sync', () => {
  const seen = [];
  codec.registerLocalSettingsChangedHook((reason) => seen.push(reason));

  codec.notifyLocalAppSettingsChanged('accent');
  codec.setSuppressLocalSettingsHook(true);
  codec.notifyLocalAppSettingsChanged('feedDensity');
  codec.notifyLocalAppSettingsChanged('bridge');
  codec.setSuppressLocalSettingsHook(false);
  codec.notifyLocalAppSettingsChanged('language');

  assert.deepEqual(seen, ['accent', 'language']);
  codec.registerLocalSettingsChangedHook(null);
});
