const { existsSync, readFileSync } = require('node:fs');
const { execFileSync } = require('node:child_process');
const { join } = require('node:path');
const { test } = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const { stripTypeScriptTypes } = require('node:module');

function loadVpsDeployService() {
  const src = readFileSync(join(__dirname, '..', 'entry/src/main/ets/core/VpsDeployService.ets'), 'utf8');
  let js = stripTypeScriptTypes(src, { mode: 'transform' });
  js = js
    .replace(/import\s+[^;]+from\s+['"][^'"]+['"];?/g, '')
    .replace(/export\s+type\s+[^;]+;/g, '')
    .replace(/export\s+interface\s+\w+\s*\{[\s\S]*?\}/g, '')
    .replace(/export\s+const\s+(\w+)/g, 'const $1')
    .replace(/export\s+async\s+function\s+(\w+)/g, 'async function $1')
    .replace(/export\s+function\s+(\w+)/g, 'function $1');
  const names = Array.from(new Set(Array.from(
    src.matchAll(/export\s+(?:async\s+function|function|const)\s+(\w+)/g),
    (m) => m[1]
  )));
  js += '\n' + names.map((n) => `exports.${n} = ${n};`).join('\n');
  const exports = {};
  vm.runInNewContext(js, {
    exports,
    RegExp, Number, String, Array, Object, Boolean, JSON, encodeURIComponent, console
  }, { filename: 'VpsDeployService.ets' });
  return exports;
}

const vd = loadVpsDeployService();

test('parseHostAndPort handles IPv4, IP:port, IPv6, and accidental schemes', () => {
  assert.deepEqual({ ...vd.parseHostAndPort('203.0.113.10') }, { host: '203.0.113.10', port: 22 });
  assert.deepEqual({ ...vd.parseHostAndPort('203.0.113.10:2222') }, { host: '203.0.113.10', port: 2222 });
  assert.deepEqual({ ...vd.parseHostAndPort('https://203.0.113.10:2200/foo') }, { host: '203.0.113.10', port: 2200 });
  assert.deepEqual({ ...vd.parseHostAndPort('[2001:db8::1]:2222') }, { host: '2001:db8::1', port: 2222 });
});

test('normalizeDomainInput validates domains and rejects IP literals or injection payloads', () => {
  assert.equal(vd.normalizeDomainInput('Relay.Example.COM.'), 'relay.example.com');
  assert.equal(vd.normalizeDomainInput('https://x-relay.my-site.org/api'), 'x-relay.my-site.org');
  assert.equal(vd.normalizeDomainInput('203.0.113.10'), '');
  assert.equal(vd.normalizeDomainInput('evil.com; rm -rf /'), '');
  assert.equal(vd.normalizeDomainInput('bad_domain.com'), '');
  assert.equal(vd.normalizeDomainInput(''), '');
});

test('isIpOnlyBridgeUrl and extractHostFromBridgeUrl detect legacy IP-mode deployments', () => {
  assert.equal(vd.isIpOnlyBridgeUrl('http://203.0.113.10:8787'), true);
  assert.equal(vd.isIpOnlyBridgeUrl('https://relay.example.com'), false);
  assert.equal(vd.isIpOnlyBridgeUrl('http://relay.example.com:8787'), false);
  assert.equal(vd.extractHostFromBridgeUrl('http://203.0.113.10:8787/api'), '203.0.113.10');
});

test('isLikelyCloudflareIp identifies Cloudflare proxied IPv4 ranges accurately', () => {
  assert.equal(vd.isLikelyCloudflareIp('104.21.48.12'), true);
  assert.equal(vd.isLikelyCloudflareIp('172.67.155.3'), true);
  assert.equal(vd.isLikelyCloudflareIp('188.114.96.7'), true);
  assert.equal(vd.isLikelyCloudflareIp('203.0.113.10'), false);
});

test('standalone terminal deploy/upgrade scripts are disabled and buildRemoteDeployCommand enforces App-managed ephemeral cleanup', () => {
  assert.equal(vd.STANDALONE_INSTALL_SCRIPT_URL, undefined);
  assert.equal(vd.buildStandaloneInstallCommand, undefined);
  assert.equal(vd.buildStandaloneUpgradeCommand, undefined);

  const cmd = vd.buildRemoteDeployCommand('relay.example.com', true, '/tmp/qwitter-bridge.tar.gz');
  assert.ok(cmd.includes('--app-managed --non-interactive --bundle /tmp/qwitter-bridge.tar.gz --domain relay.example.com --upgrade-domain'));
  assert.ok(cmd.includes(`trap 'rm -rf "$TMPD" /tmp/qwitter-bridge.tar.gz' EXIT`));

  // Malicious bundle path or domain is neutralized
  const safeCmd = vd.buildRemoteDeployCommand('bad;id', false, '/tmp/bad;rm -rf /');
  assert.ok(!safeCmd.includes('bad;id'));
  assert.ok(safeCmd.includes('--app-managed --non-interactive --bundle /tmp/qwitter-bridge.tar.gz'));
});

test('parseInstallerResultLine extracts structured JSON from noisy Docker build output', () => {
  const stdout = [
    '#12 exporting layers 0.2s done',
    '[qwitter-installer][STEP] 6/6 健康检查',
    'QWITTER_INSTALL_RESULT={"ok":true,"url":"https://relay.example.com","token":"qwb_1234567890abcdef1234567890abcdef","domain":"relay.example.com","https":true,"httpsVerified":true,"ip":"203.0.113.10","port":8787,"version":"1.6.1"}',
  ].join('\n');
  const res = vd.parseInstallerResultLine(stdout);
  assert.ok(res);
  assert.equal(res.ok, true);
  assert.equal(res.url, 'https://relay.example.com');
  assert.equal(res.token, 'qwb_1234567890abcdef1234567890abcdef');
  assert.equal(res.https, true);
  assert.equal(res.httpsVerified, true);
  assert.equal(res.version, '1.6.1');
});

test('compareSemver, isBridgeApiUpgradeAvailable, SSH credentials check & upgrade commands', () => {
  assert.equal(vd.compareSemver('1.5.0', '1.6.1'), -1);
  assert.equal(vd.compareSemver('1.6.0', '1.6.1'), -1);
  assert.equal(vd.compareSemver('v1.6.1', '1.6.1'), 0);
  assert.equal(vd.compareSemver('1.10.0', '1.6.1'), 1);
  assert.equal(vd.compareSemver('2.0.0', '1.9.9'), 1);

  assert.equal(vd.isBridgeApiUpgradeAvailable('1.5.0', '1.6.1'), true);
  assert.equal(vd.isBridgeApiUpgradeAvailable('1.6.0', '1.6.1'), true);
  assert.equal(vd.isBridgeApiUpgradeAvailable('1.6.1', '1.6.1'), false);
  assert.equal(vd.isBridgeApiUpgradeAvailable('1.7.0', '1.6.1'), false);
  assert.equal(vd.isBridgeApiUpgradeAvailable('', '1.6.1'), false);
  assert.equal(vd.isBridgeApiUpgradeAvailable('unknown', '1.6.1'), false);

  assert.equal(vd.hasSavedVpsSshCredentials('203.0.113.10', 'root', 'secret'), true);
  assert.equal(vd.hasSavedVpsSshCredentials('203.0.113.10:2222', 'ubuntu', 'secret'), true);
  assert.equal(vd.hasSavedVpsSshCredentials('', 'root', 'secret'), false);
  assert.equal(vd.hasSavedVpsSshCredentials('203.0.113.10', 'root', ''), false);

  const remoteUp = vd.buildRemoteDeployCommand('', false, '/tmp/qwitter-bridge.tar.gz', true);
  assert.ok(remoteUp.includes('--app-managed --non-interactive --bundle /tmp/qwitter-bridge.tar.gz --upgrade-service'));
  assert.ok(remoteUp.includes('./install.sh') && remoteUp.includes('install.sh'));
  assert.ok(remoteUp.includes(`trap 'rm -rf "$TMPD" /tmp/qwitter-bridge.tar.gz' EXIT`));

  // Drift guard: BUNDLED_BRIDGE_API_VERSION must stay in sync with packed rawfile/qwitter-bridge.tar.gz (and sibling qwitter-cloud if present)
  const bundleTar = join(__dirname, '..', 'entry/src/main/resources/rawfile/qwitter-bridge.tar.gz');
  if (existsSync(bundleTar)) {
    const serverSrc = execFileSync('tar', ['-xOzf', bundleTar, 'src/server.mjs'], { encoding: 'utf8' });
    const engineSrc = execFileSync('tar', ['-xOzf', bundleTar, 'src/xEngine.mjs'], { encoding: 'utf8' });
    const serverVer = serverSrc.match(/BRIDGE_VERSION\s*=\s*['"]([0-9.]+)['"]/)?.[1] || '';
    const engineVer = engineSrc.match(/version:\s*['"]([0-9.]+)['"]/)?.[1] || '';
    assert.equal(vd.BUNDLED_BRIDGE_API_VERSION, serverVer);
    assert.equal(vd.BUNDLED_BRIDGE_API_VERSION, engineVer);
  }
  const cloudServerPath = join(__dirname, '..', '..', 'qwitter-cloud/src/server.mjs');
  if (existsSync(cloudServerPath)) {
    const cloudServerVer = readFileSync(cloudServerPath, 'utf8').match(/BRIDGE_VERSION\s*=\s*['"]([0-9.]+)['"]/)?.[1] || '';
    assert.equal(vd.BUNDLED_BRIDGE_API_VERSION, cloudServerVer);
  }
});

test('in-app deploy hardening: rolling tail SSH buffer, streaming result fallback, Alpine & sudo guards', () => {
  const sshSrc = readFileSync(join(__dirname, '..', 'entry/src/main/cpp/ssh_client.cpp'), 'utf8');
  assert.ok(sshSrc.includes('appendRollingTail'), 'ssh_client.cpp must retain rolling tail so QWITTER_INSTALL_RESULT= is never truncated');
  assert.ok(sshSrc.includes('kMaxStdoutTailBytes = 512 * 1024'));
  assert.ok(sshSrc.includes('time(nullptr) + 900'));

  const vpsSrc = readFileSync(join(__dirname, '..', 'entry/src/main/ets/core/VpsDeployService.ets'), 'utf8');
  assert.ok(vpsSrc.includes('streamedResultLine'), 'deployBridgeViaSsh/upgradeBridgeServiceViaSsh must also capture streamed QWITTER_INSTALL_RESULT=');
  assert.ok(vpsSrc.includes('/tmp/qwitter-bridge-${Date.now()}.tar.gz'));

  const cmd = vd.buildRemoteDeployCommand('relay.example.com', false, '/tmp/qwitter-bridge-123.tar.gz');
  assert.ok(cmd.includes('apk add --no-cache bash'));
  assert.ok(cmd.includes('sudo -n true'));

  // >300 KB noisy stdout preceding final result line must parse cleanly
  const noisyPrefix = ('#12 installing packages...\n').repeat(13000);
  const res = vd.parseInstallerResultLine(
    noisyPrefix + 'QWITTER_INSTALL_RESULT={"ok":true,"url":"https://relay.example.com","token":"qwb_abcdef0123456789abcdef0123456789","domain":"relay.example.com","https":true,"httpsVerified":true,"ip":"203.0.113.10","port":8787,"version":"1.6.9"}\n'
  );
  assert.ok(res && res.ok && res.version === '1.6.9');

  // Same-QID multi-terminal token client wiring checks
  const rbcSrc = readFileSync(join(__dirname, '..', 'entry/src/main/ets/core/RemoteBridgeClient.ets'), 'utf8');
  assert.ok(rbcSrc.includes("headers['X-Qid-Token']"), 'RemoteBridgeClient must attach X-Qid-Token for same-QID secondary token verification');
  assert.ok(rbcSrc.includes('/api/v1/tokens'));
  assert.ok(rbcSrc.includes('/api/v1/tokens/revoke'));
  assert.ok(rbcSrc.includes('qid_sub_mismatch'));

  const settingsSrc = readFileSync(join(__dirname, '..', 'entry/src/main/ets/components/SettingsPageView.ets'), 'utf8');
  assert.ok(settingsSrc.includes('为其他终端生成新令牌'));
  assert.ok(settingsSrc.includes('generateNewClientToken'));
});
