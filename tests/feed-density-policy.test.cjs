const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { stripTypeScriptTypes } = require('node:module');

function loadEts(relPath) {
  const fullPath = path.resolve(__dirname, '..', relPath);
  const src = fs.readFileSync(fullPath, 'utf8');
  let js = stripTypeScriptTypes(src, { mode: 'transform' });
  const exports = {};
  js = js
    .replace(/^export\s+(?:async\s+)?function\s+(\w+)/gm, 'const $1 = exports.$1 = function $1')
    .replace(/^export\s+const\s+(\w+)\s*=/gm, 'const $1 = exports.$1 =');
  vm.runInNewContext(js, { exports }, { filename: fullPath });
  return exports;
}

const policy = loadEts('entry/src/main/ets/core/FeedDensityPolicy.ets');

test('normalizeFeedDensity accepts compact/default/relaxed and falls back to default', () => {
  assert.equal(policy.normalizeFeedDensity('compact'), 'compact');
  assert.equal(policy.normalizeFeedDensity('default'), 'default');
  assert.equal(policy.normalizeFeedDensity('relaxed'), 'relaxed');
  assert.equal(policy.normalizeFeedDensity(''), 'default');
  assert.equal(policy.normalizeFeedDensity('unknown'), 'default');
});

test('feedDensityMetrics preserves strict compact < default < relaxed hierarchy and tightens default over relaxed', () => {
  const compact = policy.feedDensityMetrics('compact');
  const def = policy.feedDensityMetrics('default');
  const relaxed = policy.feedDensityMetrics('relaxed');

  // Strict monotonic density progression
  assert.ok(compact.avatar < def.avatar && def.avatar < relaxed.avatar);
  assert.ok(compact.padH < def.padH && def.padH < relaxed.padH);
  assert.ok(compact.padTop < def.padTop && def.padTop < relaxed.padTop);
  assert.ok(compact.padBottom < def.padBottom && def.padBottom < relaxed.padBottom);
  assert.ok(compact.contentSpace < def.contentSpace && def.contentSpace < relaxed.contentSpace);
  assert.ok(compact.bodyLineHeight < def.bodyLineHeight && def.bodyLineHeight < relaxed.bodyLineHeight);
  assert.ok(compact.actionHeight < def.actionHeight && def.actionHeight < relaxed.actionHeight);
  assert.ok(compact.singlePhotoMaxH < def.singlePhotoMaxH && def.singlePhotoMaxH < relaxed.singlePhotoMaxH);
  assert.ok(compact.videoMaxH < def.videoMaxH && def.videoMaxH < relaxed.videoMaxH);
  assert.ok(compact.quoteMediaMaxH < def.quoteMediaMaxH && def.quoteMediaMaxH < relaxed.quoteMediaMaxH);

  // Reply / comment section density progression
  assert.ok(compact.replyAvatar < def.replyAvatar && def.replyAvatar < relaxed.replyAvatar);
  assert.ok(compact.replyChildAvatar < def.replyChildAvatar && def.replyChildAvatar < relaxed.replyChildAvatar);
  assert.ok(compact.replyIndentStep < def.replyIndentStep && def.replyIndentStep < relaxed.replyIndentStep);
  assert.ok(compact.replyChildIndent < def.replyChildIndent && def.replyChildIndent < relaxed.replyChildIndent);
  assert.ok(compact.replyThreadSpace < def.replyThreadSpace && def.replyThreadSpace < relaxed.replyThreadSpace);
  assert.ok(compact.replyChildSpace < def.replyChildSpace && def.replyChildSpace < relaxed.replyChildSpace);
  assert.ok(compact.replyLineBottom < def.replyLineBottom && def.replyLineBottom < relaxed.replyLineBottom);
  assert.ok(compact.replyLeafBottom < def.replyLeafBottom && def.replyLeafBottom < relaxed.replyLeafBottom);
  assert.ok(compact.replyActionHeight < def.replyActionHeight && def.replyActionHeight < relaxed.replyActionHeight);
  assert.ok(compact.replyPhotoThumb < def.replyPhotoThumb && def.replyPhotoThumb < relaxed.replyPhotoThumb);
  assert.ok(compact.replyPhotoQuadThumb < def.replyPhotoQuadThumb && def.replyPhotoQuadThumb < relaxed.replyPhotoQuadThumb);
  assert.ok(compact.replyVideoW < def.replyVideoW && def.replyVideoW < relaxed.replyVideoW);
  assert.ok(compact.replyVideoH < def.replyVideoH && def.replyVideoH < relaxed.replyVideoH);
  assert.ok(compact.replyExpandPadV < def.replyExpandPadV && def.replyExpandPadV < relaxed.replyExpandPadV);

  // Detail focal post density progression
  assert.ok(compact.focalAvatar < def.focalAvatar && def.focalAvatar < relaxed.focalAvatar);
  assert.ok(compact.focalNameSize < def.focalNameSize && def.focalNameSize < relaxed.focalNameSize);
  assert.ok(compact.focalBodySize < def.focalBodySize && def.focalBodySize < relaxed.focalBodySize);
  assert.ok(compact.focalBodyLineHeight < def.focalBodyLineHeight && def.focalBodyLineHeight < relaxed.focalBodyLineHeight);
  assert.ok(compact.focalTranslationSize < def.focalTranslationSize && def.focalTranslationSize < relaxed.focalTranslationSize);
  assert.ok(compact.focalTranslationLineHeight < def.focalTranslationLineHeight && def.focalTranslationLineHeight < relaxed.focalTranslationLineHeight);

  // Zero-allocation singleton return per tier
  assert.strictEqual(policy.feedDensityMetrics('default'), def);
  assert.strictEqual(policy.feedDensityMetrics('invalid'), def);
});
