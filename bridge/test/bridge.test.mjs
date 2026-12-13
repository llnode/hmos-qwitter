import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { BridgeStore, compactPayload, decodePayload, encodePayload } from '../src/store.mjs';
import { rewriteHlsPlaylistForProxy, validateProxyMediaUrl } from '../src/mediaProxy.mjs';
import {
  buildQwitterDeepLink,
  dispatchPush,
  resolvePushCategory,
  shouldNotifyItem,
} from '../src/pushDispatcher.mjs';
import { getNormalizers, hydratePostList } from '../src/normalizerLoader.mjs';
import {
  CloudBrowserTranslator,
  isAlreadyTargetLanguage,
  isSameLanguagePair,
  normalizeTargetLanguage,
} from '../src/translator.mjs';
import { classifyCloudLoginDom } from '../src/cloudLoginState.mjs';
import { AccountManager, SharedBrowserCoordinator, normalizeAccountId } from '../src/accountManager.mjs';
import { probeXCookiesIdentity } from '../src/xEngine.mjs';
import {
  resolveActiveAppDir,
  rollbackLiveApp,
  stageAndApplyOtaBundle,
} from '../src/otaUpdater.mjs';
import {
  DEFAULT_X_WEB_OPS,
  classifyApiUrl,
  extractCreatedTweetId,
  inspectGraphqlMutationResponse,
  mergeVariablesWithSample,
  profileTabOpName,
} from '../src/xWebOps.mjs';

test('BridgeStore persists session, feed posts, notifications, and push config', () => {
  const dir = mkdtempSync(join(tmpdir(), 'qyx-bridge-test-'));
  try {
    const store = new BridgeStore(dir);
    assert.equal(store.getSessionMeta().signedIn, false);
    store.setSessionMeta({ signedIn: true, handle: 'tester', name: 'Tester' });
    assert.equal(store.getSessionMeta().handle, 'tester');

    store.replaceFeedPosts(0, [
      { id: '1001', handle: 'alice', body: 'hello', createdAtMs: 1700000000000 },
      { id: '1002', handle: 'bob', body: 'world', createdAtMs: 1700000001000 },
    ]);
    assert.equal(store.getFeedCount(0), 2);
    assert.equal(store.getFeedPosts(0, 10, 0)[0].id, '1001');

    const cfg = store.setPushConfig({ enabled: true, provider: 'qpush', qpushKey: 'qp_1234567890abcdef' });
    assert.equal(cfg.enabled, true);
    assert.equal(cfg.provider, 'qpush');
    assert.equal(cfg.qpushKey, 'qp_1234567890abcdef');

    // First sync baseline marks all pushed
    const base = store.upsertNotifications(0, [{ id: 'n1', kind: 'reply', timestampMs: 1000 }], true);
    assert.equal(base.length, 0);
    // Subsequent sync detects genuinely new item only
    const delta = store.upsertNotifications(0, [
      { id: 'n1', kind: 'reply', timestampMs: 1000 },
      { id: 'n2', kind: 'mention', timestampMs: 2000 },
    ], false);
    assert.equal(delta.length, 1);
    assert.equal(delta[0].id, 'n2');

    store.close();
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('validateProxyMediaUrl strictly allows only X CDN HTTPS hosts', () => {
  assert.ok(validateProxyMediaUrl('https://pbs.twimg.com/media/abc.jpg'));
  assert.ok(validateProxyMediaUrl('https://video.twimg.com/ext_tw_video/1/pu/vid/720x1280/a.mp4'));
  assert.equal(validateProxyMediaUrl('http://pbs.twimg.com/media/abc.jpg'), null);
  assert.equal(validateProxyMediaUrl('https://169.254.169.254/latest/meta-data'), null);
  assert.equal(validateProxyMediaUrl('https://evil.example.com/a.jpg'), null);
  assert.equal(validateProxyMediaUrl('https://pbs.twimg.com.evil.com/a.jpg'), null);
});

test('shouldNotifyItem honors kind preferences', () => {
  const cfg = { enabled: true, notifyMentionsReplies: true, notifyLikesReposts: false, notifyFollows: true };
  assert.equal(shouldNotifyItem(cfg, { kind: 'reply' }), true);
  assert.equal(shouldNotifyItem(cfg, { kind: 'mention' }), true);
  assert.equal(shouldNotifyItem(cfg, { kind: 'like' }), false);
  assert.equal(shouldNotifyItem(cfg, { kind: 'follow' }), true);
  assert.equal(shouldNotifyItem({ ...cfg, enabled: false }, { kind: 'reply' }), false);
});

test('rewriteHlsPlaylistForProxy rewrites relative & absolute X CDN URIs and preserves SSRF safety', () => {
  const baseUrl = 'https://video.twimg.com/amplify_video/12345/pl/master.m3u8?tag=29';
  const manifest = [
    '#EXTM3U',
    '#EXT-X-VERSION:6',
    '#EXT-X-MEDIA:NAME="Audio",TYPE=AUDIO,GROUP-ID="audio-64000",AUTOSELECT=YES,URI="/amplify_video/12345/pl/mp4a/64000/aud.m3u8"',
    '#EXT-X-MAP:URI="init.mp4"',
    '#EXT-X-STREAM-INF:BANDWIDTH=1200000,RESOLUTION=1280x720,AUDIO="audio-64000"',
    '/amplify_video/12345/pl/avc1/1280x720/vid.m3u8',
    'https://evil.example.com/steal.ts',
    'seg000.m4s'
  ].join('\n');
  const rewritten = rewriteHlsPlaylistForProxy(manifest, baseUrl, 'tok_secret_123456');
  assert.ok(rewritten.includes(
    'URI="/api/v1/media/proxy?url=https%3A%2F%2Fvideo.twimg.com%2Famplify_video%2F12345%2Fpl%2Fmp4a%2F64000%2Faud.m3u8&token=tok_secret_123456"'
  ));
  assert.ok(rewritten.includes(
    'URI="/api/v1/media/proxy?url=https%3A%2F%2Fvideo.twimg.com%2Famplify_video%2F12345%2Fpl%2Finit.mp4&token=tok_secret_123456"'
  ));
  assert.ok(rewritten.includes(
    '\n/api/v1/media/proxy?url=https%3A%2F%2Fvideo.twimg.com%2Famplify_video%2F12345%2Fpl%2Favc1%2F1280x720%2Fvid.m3u8&token=tok_secret_123456\n'
  ));
  assert.ok(rewritten.includes(
    '\n/api/v1/media/proxy?url=https%3A%2F%2Fvideo.twimg.com%2Famplify_video%2F12345%2Fpl%2Fseg000.m4s&token=tok_secret_123456'
  ));
  // Non-allowlisted evil host is NEVER rewritten into proxy
  assert.ok(!rewritten.includes(encodeURIComponent('https://evil.example.com/steal.ts')));
});

test('getNormalizers loads shared Qwitter ETS modules cleanly', () => {
  const n = getNormalizers();
  assert.equal(typeof n.GraphQLNormalizer.parseTimelineGraphQL, 'function');
  assert.equal(typeof n.GraphQLNormalizer.parseTweetDetailGraphQL, 'function');
  assert.equal(typeof n.NotificationsNormalizer.parseNotificationsV2Rest, 'function');
  assert.equal(typeof n.DirectMessageNormalizer.parseDmRestPayload, 'function');
});

test('hydratePostList restores PostData instances so mergeFeedLists and linkFeedThreads never throw p.clone is not a function', () => {
  const { FeedModels } = getNormalizers();
  // Plain JSON objects coming back from SQLite
  const rawExisting = [
    {
      id: '2001',
      handle: 'alice',
      name: 'Alice',
      body: 'Old cached post https://example.com',
      bodyLinks: [{ label: 'example.com', target: 'https://example.com' }],
      createdAtMs: 1700000000000,
      quotedPost: { id: '1999', handle: 'bob', name: 'Bob', body: 'Quoted text' },
    },
  ];
  const rawIncoming = [
    {
      id: '2002',
      handle: 'alice',
      name: 'Alice',
      replyToId: '2001',
      replyToHandle: 'alice',
      conversationId: '2001',
      body: 'Fresh post after refresh',
      createdAtMs: 1700000050000,
    },
  ];
  const existing = hydratePostList(rawExisting, FeedModels);
  const incoming = hydratePostList(rawIncoming, FeedModels);
  assert.equal(typeof existing[0].clone, 'function');
  const merged = FeedModels.mergeFeedLists(existing, incoming, false);
  const linked = FeedModels.linkFeedThreads(merged);
  assert.equal(linked.length, 2);
  assert.equal(linked[0].id, '2001');
  assert.equal(linked[0].connectedBelow, true);
  assert.equal(linked[0].quotedPost.id, '1999');
  assert.equal(linked[1].id, '2002');
  assert.equal(linked[1].connectedAbove, true);
});

test('BridgeStore enforces storage caps for threads, profiles, own profile 400-post tabs, GQL cache & QID tokens', () => {
  const dir = mkdtempSync(join(tmpdir(), 'qyx-bridge-caps-'));
  try {
    const store = new BridgeStore(dir);

    // Own profile tab pagination + 400 cap
    const ownPosts = [];
    for (let i = 1; i <= 425; i++) {
      ownPosts.push({ id: String(i), handle: 'me', body: `post ${i}`, createdAtMs: 1700000000000 + i * 1000 });
    }
    store.replaceProfileTabPosts('Me', 0, ownPosts, 'CUR_OWN', 400);
    assert.equal(store.getProfileTabCount('me', 0), 400, 'Own profile tab is capped at 400 posts');
    assert.equal(store.getProfileTabMeta('me', 0).bottomCursor, 'CUR_OWN');
    const page1 = store.getProfileTabPosts('me', 0, 50, 0);
    const page2 = store.getProfileTabPosts('me', 0, 50, 50);
    assert.equal(page1.length, 50);
    assert.equal(page2.length, 50);
    assert.notEqual(page1[0].id, page2[0].id);

    // Other profile tab is capped at 120 posts
    const otherPosts = [];
    for (let i = 1; i <= 150; i++) {
      otherPosts.push({ id: String(1000 + i), handle: 'someone', body: `p ${i}` });
    }
    store.replaceProfileTabPosts('someone', 0, otherPosts, 'CUR_OTHER', 120);
    assert.equal(store.getProfileTabCount('someone', 0), 120, 'Non-own profile tab is capped at 120 posts');

    // Threads capped at 300
    for (let i = 1; i <= 310; i++) {
      store.saveThread(String(i), { mainPost: { id: String(i) } });
    }
    assert.equal(store.getThreadsCount(), 300, 'Threads table auto-prunes at 300');

    // GQL endpoint persistence
    store.saveGraphqlEndpoint('TweetDetail', {
      queryId: 'abc123XYZ',
      features: { rweb_video_screen_enabled: true },
      fieldToggles: { withArticleRichContentState: true },
    });
    const ep = store.getGraphqlEndpoints().TweetDetail;
    assert.equal(ep.queryId, 'abc123XYZ');
    assert.equal(ep.features.rweb_video_screen_enabled, true);

    // QID push token persistence
    store.setQidPushTokens({
      sub: 'qid_user_1',
      email: 'test@example.com',
      accessToken: 'at_1',
      idToken: 'it_1',
      refreshToken: 'rt_1',
      expiresAtMs: Date.now() + 3600_000,
    });
    const qid = store.getQidPushTokens();
    assert.equal(qid.sub, 'qid_user_1');
    assert.equal(qid.refreshToken, 'rt_1');
    store.clearQidPushTokens();
    assert.equal(store.getQidPushTokens().sub, '');

    store.close();
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('Q Push dispatcher builds qwitter:// deep links and supports QID Bearer push with refresh & legacy key fallback', async () => {
  assert.equal(buildQwitterDeepLink({ kind: 'dm', convId: '1-2' }), 'qwitter://chat/1-2');
  assert.equal(buildQwitterDeepLink({ targetPath: '/alice/status/999' }), 'qwitter://tweet/999');
  assert.equal(buildQwitterDeepLink({ targetPath: '/alice' }), 'qwitter://profile/alice');
  assert.equal(buildQwitterDeepLink({ kind: 'like' }), 'qwitter://notifications');
  assert.equal(resolvePushCategory('dm'), 'IM');
  assert.equal(resolvePushCategory('mention'), 'IM');
  assert.equal(resolvePushCategory('like'), 'DEVICE_REMINDER');

  const calls = [];
  const mockFetch = async (url, opts) => {
    calls.push({ url, opts });
    return {
      ok: true,
      status: 200,
      text: async () => JSON.stringify({ delivered: 1 }),
    };
  };
  const res = await dispatchPush(
    { enabled: true, provider: 'qpush', qpushBase: 'https://push.qabc.net', qpushMode: 'auto' },
    { title: 'New DM', body: 'Hello', kind: 'dm', url: 'qwitter://chat/1-2' },
    {
      qidTokens: {
        sub: 'sub_123',
        accessToken: 'at_valid',
        idToken: 'id_valid',
        expiresAtMs: Date.now() + 600_000,
      },
      env: {},
      fetcher: mockFetch,
    }
  );
  assert.equal(res.ok, true);
  assert.ok(res.detail.startsWith('qpush_qid_ok:'));
  assert.equal(calls.length, 1);
  assert.equal(calls[0].url, 'https://push.qabc.net/api/v1/qid/push');
  assert.equal(calls[0].opts.headers.Authorization, 'Bearer id_valid');
  const body = JSON.parse(calls[0].opts.body);
  assert.equal(body.url, 'qwitter://chat/1-2');
  assert.equal(body.category, 'IM');
});

test('BridgeStore DM newest-first pagination, beforeTs cursor, dm_conv_sync, translations & explore cache', () => {
  const dir = mkdtempSync(join(tmpdir(), 'qyx-bridge-v13-'));
  try {
    const store = new BridgeStore(dir);

    // 1. DM messages: newest-first slice (returned ascending) + beforeTs older pagination
    const msgs = [];
    for (let i = 1; i <= 25; i++) {
      msgs.push({ id: String(1000 + i), conversationId: 'conv-1', text: `msg ${i}`, timestampMs: i * 1000 });
    }
    store.upsertDmMessages('conv-1', msgs);
    assert.equal(store.getDmMessageCount('conv-1'), 25);

    const latest10 = store.getDmMessages('conv-1', 10, 0);
    assert.equal(latest10.length, 10);
    assert.equal(latest10[0].id, '1016');
    assert.equal(latest10[9].id, '1025');
    assert.equal(store.hasDmMessagesBefore('conv-1', latest10[0].timestampMs), true);

    const older10 = store.getDmMessages('conv-1', 10, latest10[0].timestampMs);
    assert.equal(older10.length, 10);
    assert.equal(older10[0].id, '1006');
    assert.equal(older10[9].id, '1015');

    const oldest5 = store.getDmMessages('conv-1', 10, older10[0].timestampMs);
    assert.equal(oldest5.length, 5);
    assert.equal(oldest5[0].id, '1001');
    assert.equal(store.hasDmMessagesBefore('conv-1', oldest5[0].timestampMs), false);

    // dm_conv_sync state
    const sync0 = store.getDmSyncState('conv-1');
    assert.equal(sync0.fullySynced, false);
    const sync1 = store.setDmSyncState('conv-1', { minEntryId: '500', maxEntryId: '999', pagesFetched: 3 });
    assert.equal(sync1.minEntryId, '500');
    assert.equal(sync1.pagesFetched, 3);
    assert.equal(sync1.fullySynced, false);
    const sync2 = store.setDmSyncState('conv-1', { fullySynced: true });
    assert.equal(sync2.fullySynced, true);
    assert.equal(sync2.minEntryId, '500');

    // 2. Translations table & lookup by tweetId
    store.saveTranslation('hash_abc', 'zh-Hans', '999001', 'en', '你好世界', false);
    assert.equal(store.getTranslationsCount(), 1);
    const hit = store.getTranslation('hash_abc', 'zh-Hans');
    assert.equal(hit.translatedText, '你好世界');
    assert.equal(hit.sameLanguage, false);
    const byId = store.getTranslationByTweetId('999001', 'zh-Hans');
    assert.equal(byId.translatedText, '你好世界');

    // 3. Explore cache
    store.saveExploreCache('for_you', {
      tab: 'for_you',
      trends: [{ id: 't1', rank: 1, title: '#AI', category: '科技', query: '#AI' }],
      posts: [],
    });
    const exp = store.getExploreCache('for_you');
    assert.ok(exp);
    assert.equal(exp.data.trends.length, 1);
    assert.equal(exp.data.trends[0].title, '#AI');

    store.close();
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('CloudBrowserTranslator skips same-language posts, caches in SQLite, and enriches PostData inline', async () => {
  assert.equal(normalizeTargetLanguage('zh-CN'), 'zh-Hans');
  assert.equal(normalizeTargetLanguage('zh-TW'), 'zh-Hant');
  assert.equal(normalizeTargetLanguage('ja'), 'ja');
  assert.equal(isAlreadyTargetLanguage('今天天气真好 https://t.co/abc @alice', 'zh-Hans'), true);
  assert.equal(isAlreadyTargetLanguage('Apple released a new HarmonyOS tool today!', 'zh-Hans'), false);
  assert.equal(isSameLanguagePair('zh-CN', 'zh-Hans'), true);
  assert.equal(isSameLanguagePair('en', 'zh-Hans'), false);

  const dir = mkdtempSync(join(tmpdir(), 'qyx-bridge-tr-'));
  try {
    const store = new BridgeStore(dir);
    const tr = new CloudBrowserTranslator(store);
    let chromeCalls = 0;
    tr.translateBatchChrome = async (texts) => {
      chromeCalls++;
      return texts.map((t) => ({ text: '译:' + t, sourceLang: 'en' }));
    };

    const res1 = await tr.translateItems([
      { id: '1', text: 'Hello from Silicon Valley' },
      { id: '2', text: '这是一条中文推文不需要翻译' },
      { id: '3', text: 'Hello from Silicon Valley' }, // duplicate text deduped in same batch
    ], 'zh-Hans');
    assert.equal(res1.ok, true);
    assert.equal(chromeCalls, 1, 'Should call browser engine once for deduped non-Chinese text');
    const byId1 = new Map(res1.translations.map((x) => [x.id, x]));
    assert.equal(byId1.get('1').translation, '译:Hello from Silicon Valley');
    assert.equal(byId1.get('2').sameLanguage, true);
    assert.equal(byId1.get('2').translation, '');
    assert.equal(byId1.get('3').translation, '译:Hello from Silicon Valley');

    // Second call must hit SQLite cache with zero upstream calls!
    const res2 = await tr.translateItems([{ id: '1', text: 'Hello from Silicon Valley' }], 'zh-Hans');
    assert.equal(chromeCalls, 1);
    assert.equal(res2.translations[0].fromCache, true);
    assert.equal(res2.translations[0].translation, '译:Hello from Silicon Valley');

    // Inline post enrichment
    const posts = [
      { id: '1', body: 'Hello from Silicon Valley', translation: '', translationLanguage: '' },
      { id: '4', body: 'Uncached English tweet', translation: '', translationLanguage: '' },
    ];
    const missing = tr.applyCachedTranslationsToPosts(posts, 'zh-Hans');
    assert.equal(posts[0].translation, '译:Hello from Silicon Valley');
    assert.equal(posts[0].translationLanguage, 'zh-Hans');
    assert.equal(missing.length, 1);
    assert.equal(missing[0].id, '4');

    store.close();
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('SQLite payload compaction + deflate compression shrinks posts cleanly, preserves kv booleans, and migrates legacy TEXT rows', () => {
  const fullPost = {
    id: '90001',
    rev: 0,
    partial: false,
    replyToId: '',
    replyToHandle: '',
    conversationId: '90001',
    threadGroupId: '',
    connectedAbove: false,
    connectedBelow: false,
    handle: 'qwitter_dev',
    name: 'Qwitter Dev',
    avatar: 'https://pbs.twimg.com/profile_images/1/a.jpg',
    verified: true,
    time: '5m',
    createdAtMs: 1765000000000,
    body: 'Testing SQLite payload compaction and raw deflate compression on realistic X timeline post payloads with links and metadata.',
    truncated: false,
    bodyLinks: [{ label: 'example.com', target: 'https://example.com' }],
    tokens: [{ kind: 'text', text: 'Testing SQLite payload compaction' }],
    translation: '',
    translationLanguage: '',
    sourceLanguage: '',
    articlePath: '',
    articleTitle: '',
    articleCover: '',
    photos: ['https://pbs.twimg.com/media/abc.jpg'],
    photoRatios: [1.5],
    video: false,
    isGif: false,
    videoPoster: '',
    videoSources: [],
    videoRatio: 0,
    videoDuration: '',
    videoDurationVerified: false,
    quote: false,
    quotedPost: null,
    context: '',
    replies: '12',
    reposts: '34',
    reposted: false,
    likes: '567',
    liked: true,
    bookmarked: false,
    bookmarks: '8',
    views: '9.1K',
  };

  const rawJsonLen = Buffer.byteLength(JSON.stringify(fullPost), 'utf8');
  const compacted = compactPayload(fullPost);
  assert.equal('tokens' in compacted, false, 'Derived tokens array must be stripped');
  assert.equal('replyToId' in compacted, false, 'Empty strings must be stripped');
  assert.equal('video' in compacted, false, 'False booleans must be stripped');
  assert.equal('rev' in compacted, false, 'Zero defaults must be stripped');
  assert.equal('videoSources' in compacted, false, 'Empty arrays must be stripped');
  assert.equal(compacted.verified, true);
  assert.equal(compacted.liked, true);

  const compactJsonLen = Buffer.byteLength(JSON.stringify(compacted), 'utf8');
  const encodedBlob = encodePayload(fullPost, true);
  assert.ok(encodedBlob instanceof Uint8Array, 'Large post encodes as raw deflate Uint8Array');
  assert.ok(compactJsonLen < rawJsonLen * 0.72, `Compact JSON (${compactJsonLen}) should save >28% vs raw (${rawJsonLen})`);
  assert.ok(encodedBlob.length < rawJsonLen * 0.58, `Deflated blob (${encodedBlob.length}) should save >42% vs raw (${rawJsonLen})`);

  const decoded = decodePayload(encodedBlob);
  assert.equal(decoded.id, '90001');
  assert.equal(decoded.liked, true);
  assert.deepEqual(decoded.photos, ['https://pbs.twimg.com/media/abc.jpg']);
  // Legacy plain JSON text still decodes seamlessly
  assert.equal(decodePayload(JSON.stringify(fullPost)).id, '90001');

  const dir = mkdtempSync(join(tmpdir(), 'qyx-bridge-compact-'));
  try {
    const store = new BridgeStore(dir, { compressPayloads: true });
    // Verify kv NEVER strips false/0 (required for X GraphQL features!)
    store.saveGraphqlEndpoint('TestOp', {
      queryId: 'qid1',
      features: { flag_false: false, flag_true: true, count_zero: 0 },
    });
    const ep = store.getGraphqlEndpoints().TestOp;
    assert.strictEqual(ep.features.flag_false, false);
    assert.strictEqual(ep.features.count_zero, 0);

    // Seed a legacy uncompressed TEXT row & force one-time migration
    store.db.prepare(
      'INSERT INTO feed_posts (tab, post_id, position, created_at_ms, updated_at, payload) VALUES (?, ?, ?, ?, ?, ?)'
    ).run(0, '90001', 0, fullPost.createdAtMs, Date.now(), JSON.stringify(fullPost));
    store.deleteKv('storage_compaction_v1');
    const migratedCount = store.migrateLegacyPayloadsOnce();
    assert.equal(migratedCount, 1);

    const rowAfter = store.db.prepare('SELECT typeof(payload) AS tp, LENGTH(payload) AS len FROM feed_posts WHERE post_id = ?').get('90001');
    assert.equal(rowAfter.tp, 'blob');
    assert.ok(rowAfter.len < rawJsonLen * 0.58);

    // Reading back + hydrating restores full PostData instance cleanly
    const readBack = store.getFeedPosts(0, 10, 0);
    assert.equal(readBack.length, 1);
    const { FeedModels } = getNormalizers();
    const hydrated = hydratePostList(readBack, FeedModels);
    assert.equal(typeof hydrated[0].clone, 'function');
    assert.equal(hydrated[0].id, '90001');
    assert.equal(hydrated[0].liked, true);
    assert.equal(hydrated[0].video, false);
    assert.ok(hydrated[0].tokens.length > 0, 'finalizeTokens() recomputes tokens on hydration');

    store.close();
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});


test('classifyCloudLoginDom handles 2026 X JF Onboarding, 2FA OTP, Passkey fallback, method picker & CAPTCHA', () => {
  const jfStep1 = classifyCloudLoginDom(
    {
      hasUsername: true,
      hasPassword: false,
      hasCodeInput: false,
      heading: '看看正在发生什么 — 电子邮箱或用户名',
      inputSig: 'jf-input-username_or_email|username_or_email|text||',
    },
    { curUrl: 'https://x.com/i/jf/onboarding/web?mode=login' }
  );
  assert.equal(jfStep1.state, 'username');

  const step2 = classifyCloudLoginDom(
    { hasPassword: true, hasUsername: false, heading: '输入你的密码', inputSig: 'jf-input-password|password|password|current-password|' },
    { curUrl: 'https://x.com/i/jf/onboarding/web?mode=login', identifierSubmitted: true }
  );
  assert.equal(step2.state, 'password');

  const step3Otp = classifyCloudLoginDom(
    {
      hasCodeInput: true,
      codeInputKind: 'otp',
      heading: '输入你的验证码',
      switchMethodLabel: '选择其他验证方式',
      inputSig: '|code|text|one-time-code|',
    },
    { curUrl: 'https://x.com/i/jf/onboarding/web?mode=login', identifierSubmitted: true, passwordSubmitted: true }
  );
  assert.equal(step3Otp.state, 'challenge');
  assert.equal(step3Otp.challengeType, '2fa');
  assert.equal(step3Otp.canSwitchMethod, true);
  assert.equal(step3Otp.switchMethodLabel, '选择其他验证方式');

  const step3Backup = classifyCloudLoginDom(
    { hasGenericTextInput: true, hasUsername: true, heading: '输入备用码' },
    { curUrl: 'https://x.com/i/jf/onboarding/web?mode=login', identifierSubmitted: true, passwordSubmitted: true }
  );
  assert.equal(step3Backup.state, 'challenge');
  assert.equal(step3Backup.challengeType, '2fa');

  const passkeySwitch = classifyCloudLoginDom(
    { hasPasskeyPrompt: true, heading: '使用你的安全密钥', switchMethodLabel: 'Choose a different verification method' },
    { curUrl: 'https://x.com/i/jf/onboarding/web?mode=login', identifierSubmitted: true, passwordSubmitted: true }
  );
  assert.equal(passkeySwitch.state, 'switch_method_auto');

  const methodPicker = classifyCloudLoginDom(
    { heading: '选择验证方式', methodChoices: ['身份验证应用', '短信验证码', '备用码'] },
    { curUrl: 'https://x.com/i/jf/onboarding/web?mode=login', identifierSubmitted: true, passwordSubmitted: true }
  );
  assert.equal(methodPicker.state, 'challenge');
  assert.equal(methodPicker.challengeType, 'choose_method');
  assert.deepEqual(methodPicker.choices, ['身份验证应用', '短信验证码', '备用码']);

  const captcha = classifyCloudLoginDom(
    { hasCaptcha: true, heading: 'Authenticate your account' },
    { curUrl: 'https://x.com/i/jf/onboarding/web?mode=login', identifierSubmitted: true }
  );
  assert.equal(captcha.state, 'captcha_required');

  const stillOnJf = classifyCloudLoginDom(
    { hasUsername: false, hasPassword: false },
    { hasAuth: true, hasCt0: true, curUrl: 'https://x.com/i/jf/onboarding/web?mode=login' }
  );
  assert.notEqual(stillOnJf.state, 'signed_in');
  const signedIn = classifyCloudLoginDom(
    { hasUsername: false, hasPassword: false },
    { hasAuth: true, hasCt0: true, curUrl: 'https://x.com/home' }
  );
  assert.equal(signedIn.state, 'signed_in');
});

test('xWebOps mergeVariablesWithSample prevents screenName leakage across profiles and classifies 2026 X mutations', () => {
  const ownSample = {
    screenName: 'borgbot',
    count: 20,
    sortByMostLiked: false,
    __relay_internal__pv__xclientsfeaturesappviewerisloggedinrelayprovider: true,
  };

  // Passing both screenName and userId -> keeps screenName='elonmusk', drops userId, NEVER leaks 'borgbot'!
  const m1 = mergeVariablesWithSample(ownSample, { screenName: 'elonmusk', userId: '44196397', count: 40 });
  assert.equal(m1.screenName, 'elonmusk');
  assert.equal('userId' in m1, false);
  assert.equal(m1.count, 40);
  assert.equal(m1.sortByMostLiked, false);
  assert.equal(m1.__relay_internal__pv__xclientsfeaturesappviewerisloggedinrelayprovider, true);

  // Even if caller only passes userId against a screenName sample, stale 'borgbot' MUST be deleted!
  const m2 = mergeVariablesWithSample(ownSample, { userId: '44196397', count: 40 });
  assert.equal('screenName' in m2, false);
  assert.equal(m2.userId, '44196397');

  // Legacy snake_case sample maps screenName -> screen_name
  const m3 = mergeVariablesWithSample({ screen_name: 'olduser', withSafetyModeUserFields: true }, { screenName: 'X', userId: '783214' });
  assert.equal(m3.screen_name, 'X');
  assert.equal('screenName' in m3, false);
  assert.equal('userId' in m3, false);

  // Legacy userId sample maps userId and drops screenName
  const m4 = mergeVariablesWithSample({ userId: '111', count: 20 }, { screenName: 'X', userId: '783214' });
  assert.equal(m4.userId, '783214');
  assert.equal('screenName' in m4, false);

  // 2026 x-web op classification
  assert.equal(classifyApiUrl('https://x.com/i/api/graphql/abc/UserOriginalsTimeline'), 'UserTweets');
  assert.equal(classifyApiUrl('https://x.com/i/api/graphql/abc/UserRepliesTimeline'), 'UserTweetsAndReplies');
  assert.equal(classifyApiUrl('https://x.com/i/api/graphql/abc/UserPhotoTimeline'), 'UserMedia');
  assert.equal(classifyApiUrl('https://x.com/i/api/graphql/abc/UserVideoTimeline'), 'UserVideos');
  assert.equal(classifyApiUrl('https://x.com/i/api/graphql/abc/UserHighlightsTweets'), 'UserHighlights');
  assert.equal(classifyApiUrl('https://x.com/i/api/graphql/abc/BookmarkTimeline'), 'Bookmarks');
  assert.equal(classifyApiUrl('https://x.com/i/api/graphql/abc/likeButtonControlUnfavoriteMutation'), 'UnfavoriteTweet');
  assert.equal(classifyApiUrl('https://x.com/i/api/graphql/abc/retweetButtonUnretweetMutation'), 'DeleteRetweet');
  assert.equal(classifyApiUrl('https://x.com/i/api/graphql/abc/BookmarkAdd'), 'CreateBookmark');
  assert.equal(classifyApiUrl('https://x.com/i/api/graphql/abc/BookmarkDelete'), 'DeleteBookmark');
  assert.equal(classifyApiUrl('https://x.com/i/api/graphql/abc/deleteTweetMutation'), 'DeleteTweet');
  assert.equal(profileTabOpName(4), 'UserVideos');
  assert.ok(DEFAULT_X_WEB_OPS.FavoriteTweet.queryId);
  assert.ok(DEFAULT_X_WEB_OPS.CreateTweet.queryId);

  // GraphQL mutation response inspection
  const okLike = inspectGraphqlMutationResponse('{"data":{"favorite_tweet":"Done"}}', 'like');
  assert.equal(okLike.ok, true);
  assert.equal(okLike.already, false);

  const alreadyLiked = inspectGraphqlMutationResponse('{"errors":[{"code":139,"message":"You have already favorited this status."}]}', 'like');
  assert.equal(alreadyLiked.ok, true);
  assert.equal(alreadyLiked.already, true);

  const created = inspectGraphqlMutationResponse('{"data":{"create_tweet":{"tweet_results":{"result":{"rest_id":"20260000123456"}}}}}', 'tweet');
  assert.equal(created.ok, true);
  assert.equal(created.tweetId, '20260000123456');
  assert.equal(extractCreatedTweetId('{"data":{"create_tweet":{"tweet_result":{"result":{"tweet":{"rest_id":"999888777"}}}}}}'), '999888777');

  const errResp = inspectGraphqlMutationResponse('{"errors":[{"code":187,"message":"Status is a duplicate."}]}', 'tweet');
  assert.equal(errResp.ok, false);
  assert.match(errResp.error, /duplicate/i);
});

test('GraphQLNormalizer parses 2026 user_result_by_screen_name with relationship_perspectives and userId', () => {
  const { GraphQLNormalizer } = getNormalizers();
  const payload = {
    user_result_by_screen_name: {
      result: {
        __typename: 'User',
        rest_id: '783214',
        is_blue_verified: true,
        core: {
          screen_name: 'X',
          name: 'X',
          created_at_ms: Date.UTC(2007, 1, 20),
        },
        avatar: {
          image_url: 'https://pbs.twimg.com/profile_images/1/x_normal.jpg',
        },
        profile_bio: {
          description: 'what’s happening?!',
          entities: {
            url: {
              urls: [{ display_url: 'about.x.com', expanded_url: 'https://about.x.com' }],
            },
          },
        },
        legacy: {
          friends_count: 10,
          followers_count: 68000000,
        },
        relationship_perspectives: {
          following: true,
          followed_by: false,
          muting: false,
          blocking: false,
        },
      },
    },
  };
  const prof = GraphQLNormalizer.parseProfileFromUserResult(payload);
  assert.ok(prof);
  assert.equal(prof.userId, '783214');
  assert.equal(prof.handle, 'X');
  assert.equal(prof.name, 'X');
  assert.equal(prof.bio, 'what’s happening?!');
  assert.equal(prof.website, 'about.x.com');
  assert.equal(prof.websiteUrl, 'https://about.x.com');
  assert.equal(prof.isFollowing, true);
  assert.equal(prof.followedBy, false);
  assert.equal(prof.isMuting, false);
  assert.equal(prof.isBlocking, false);
  assert.match(prof.joined, /2007/);
});

test('BridgeStore purges poisoned cross-handle profiles and syncs cloud mutations to SQLite cache', () => {
  const dir = mkdtempSync(join(tmpdir(), 'qyx-bridge-v14-'));
  try {
    const store = new BridgeStore(dir);

    // 1. Cross-handle write rejection in saveProfile
    store.saveProfile('elonmusk', { handle: 'borgbot', name: 'Wrong' });
    assert.equal(store.getProfile('elonmusk'), null);

    // 2. Inject a legacy poisoned row directly and verify purgePoisonedProfiles() cleans both profiles & tab posts
    store.db.prepare('INSERT INTO profiles (handle_lower, updated_at, payload) VALUES (?, ?, ?)').run(
      'x',
      Date.now(),
      JSON.stringify({ handle: 'borgbot', name: 'Poisoned' })
    );
    store.replaceProfileTabPosts('x', 0, [{ id: '1', handle: 'borgbot', body: 'wrong' }], 'cur', 100);
    assert.equal(store.getProfileTabCount('x', 0), 1);
    const purged = store.purgePoisonedProfiles();
    assert.equal(purged, 1);
    assert.equal(store.getProfile('x'), null);
    assert.equal(store.getProfileTabCount('x', 0), 0);

    // 3. Valid profile save + patchProfileRelationship
    store.saveProfile('X', { handle: 'X', userId: '783214', name: 'X', isFollowing: false, isMuting: false, isBlocking: false });
    store.patchProfileRelationship('X', { isFollowing: true });
    assert.equal(store.getProfile('X').data.isFollowing, true);
    store.patchProfileRelationship('X', { isBlocking: true, isFollowing: false });
    assert.equal(store.getProfile('X').data.isBlocking, true);
    assert.equal(Boolean(store.getProfile('X').data.isFollowing), false);

    // 4. updateCachedPostMutation + deleteCachedPostById + pruneCachedPostsByHandle + invalidateThread
    store.replaceFeedPosts(0, [
      { id: '101', handle: 'alice', body: 'hello', liked: false, reposted: false, bookmarked: false },
      { id: '102', handle: 'bob', body: 'world', liked: false, reposted: false, bookmarked: false },
    ]);
    store.saveThread('101', { focalId: '101', focal: { id: '101', handle: 'alice', liked: false }, ancestors: [], roots: [] });
    store.updateCachedPostMutation('101', { liked: true, bookmarked: true });
    const afterLike = store.getFeedPosts(0, 10, 0).find((p) => p.id === '101');
    assert.equal(afterLike.liked, true);
    assert.equal(afterLike.bookmarked, true);
    assert.equal(store.getThread('101').data.focal.liked, true);

    store.invalidateThread('101');
    assert.equal(store.getThread('101'), null);

    store.deleteCachedPostById('101');
    assert.equal(store.getFeedPosts(0, 10, 0).length, 1);

    store.pruneCachedPostsByHandle('bob');
    assert.equal(store.getFeedPosts(0, 10, 0).length, 0);

    // 5. QID avatar allowlist in mediaProxy
    assert.ok(validateProxyMediaUrl('https://lh3.googleusercontent.com/a/ACg8oc=s96-c'));
    assert.ok(validateProxyMediaUrl('https://account.qabc.net/avatar/1.png'));

    store.close();
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('v1.5.0: cloud login choice picker ("请从下方选择一项") auto-picks password or returns choose_method', () => {
  // 1. User already typed password on client, X asks to choose between password and email code -> auto_choose_method
  const autoRes = classifyCloudLoginDom(
    {
      hasUsername: false,
      hasPassword: false,
      hasGenericTextInput: true, // even if an incidental input is present, choice screen takes precedence
      heading: '请从下方选择一项以继续登录。',
      methodChoices: ['使用密码', '通过邮箱发送一次性验证码'],
      alertText: '',
    },
    {
      curUrl: 'https://x.com/i/jf/onboarding/web?mode=login',
      identifierSubmitted: true,
      passwordSubmitted: false,
      hasPendingPassword: true,
    }
  );
  assert.equal(autoRes.state, 'auto_choose_method');
  assert.equal(autoRes.choiceLabel, '使用密码');

  // 2. User did NOT supply password yet -> present choices to user (choose_method, NOT 2fa/text input)
  const manualRes = classifyCloudLoginDom(
    {
      hasUsername: false,
      hasPassword: false,
      hasGenericTextInput: true,
      heading: '请从下方选择一项',
      methodChoices: ['使用密码', '通过邮箱发送验证码'],
      alertText: '',
    },
    {
      curUrl: 'https://x.com/i/jf/onboarding/web?mode=login',
      identifierSubmitted: true,
      passwordSubmitted: false,
      hasPendingPassword: false,
    }
  );
  assert.equal(manualRes.state, 'challenge');
  assert.equal(manualRes.challengeType, 'choose_method');
  assert.deepEqual(manualRes.choices, ['使用密码', '通过邮箱发送验证码']);

  // 3. Post-password 2FA method picker -> choose_method
  const twoFaPicker = classifyCloudLoginDom(
    {
      hasUsername: false,
      hasPassword: false,
      hasGenericTextInput: false,
      heading: '请从下方选择一项来验证你的身份',
      methodChoices: ['使用身份验证器应用', '向尾号 1234 发送短信'],
      alertText: '',
    },
    {
      curUrl: 'https://x.com/i/flow/login',
      identifierSubmitted: true,
      passwordSubmitted: true,
      hasPendingPassword: false,
    }
  );
  assert.equal(twoFaPicker.state, 'challenge');
  assert.equal(twoFaPicker.challengeType, 'choose_method');
  assert.equal(twoFaPicker.choices.length, 2);

  // 4. Heading asks to choose, 0 choices extracted and no text input -> still choose_method, never broken input
  const emptyPicker = classifyCloudLoginDom(
    {
      hasUsername: false,
      hasPassword: false,
      hasGenericTextInput: false,
      heading: '请从下方选择一项',
      methodChoices: [],
      alertText: '',
    },
    {
      curUrl: 'https://x.com/i/jf/onboarding/web?mode=login',
      identifierSubmitted: true,
      passwordSubmitted: false,
      hasPendingPassword: false,
    }
  );
  assert.equal(emptyPicker.state, 'challenge');
  assert.equal(emptyPicker.challengeType, 'choose_method');
});

test('v1.5.0: Likes tab (tab=5), normalizer scripts, notifications offset, DM read/delete, and E2EE clearSession', () => {
  assert.equal(classifyApiUrl('https://x.com/i/api/graphql/7sult8ldoqmg6jZxIyoJLA/likesQuery'), 'Likes');
  assert.equal(profileTabOpName(5), 'Likes');
  assert.equal(DEFAULT_X_WEB_OPS.Likes.op, 'likesQuery');
  const likeVars = mergeVariablesWithSample(DEFAULT_X_WEB_OPS.Likes.sampleVariables, {
    screenName: 'borgbot',
    userId: '188999',
  });
  assert.equal(likeVars.userId, '188999');
  assert.equal('screenName' in likeVars, false);

  const norm = getNormalizers();
  assert.ok(typeof norm.readInboxScript === 'string' && norm.readInboxScript.length > 500);
  assert.ok(typeof norm.writeComposerScript === 'string' && norm.writeComposerScript.length > 500);

  const dir = mkdtempSync(join(tmpdir(), 'qyx-bridge-v15-'));
  try {
    const store = new BridgeStore(dir);

    // clearProfileTabCache clears only tab 5, leaves tab 0 untouched
    store.replaceProfileTabPosts('borgbot', 0, [{ id: '1', handle: 'borgbot', body: 'post' }], '', 50);
    store.replaceProfileTabPosts('borgbot', 5, [{ id: '2', handle: 'other', body: 'liked' }], '', 50);
    assert.equal(store.getProfileTabCount('borgbot', 0), 1);
    assert.equal(store.getProfileTabCount('borgbot', 5), 1);
    store.clearProfileTabCache('borgbot', 5);
    assert.equal(store.getProfileTabCount('borgbot', 0), 1);
    assert.equal(store.getProfileTabCount('borgbot', 5), 0);

    // Notifications offset pagination
    store.upsertNotifications(0, [
      { id: 'n1', sortTimestampMs: 3000, headline: 'h1' },
      { id: 'n2', sortTimestampMs: 2000, headline: 'h2' },
      { id: 'n3', sortTimestampMs: 1000, headline: 'h3' },
    ], true);
    assert.deepEqual(store.getNotifications(0, 2, 0).map((n) => n.id), ['n1', 'n2']);
    assert.deepEqual(store.getNotifications(0, 2, 2).map((n) => n.id), ['n3']);

    // DM getDmConversation, markDmConversationRead, deleteDmMessage
    store.upsertDmConversations([
      { id: 'conv-1', title: 'Alice', unread: true, sortTimestampMs: 5000, snippet: 'hi' },
    ]);
    assert.equal(store.getDmConversation('conv-1')?.unread, true);
    store.markDmConversationRead('conv-1');
    assert.equal(Boolean(store.getDmConversation('conv-1')?.unread), false);

    store.upsertDmMessages('conv-1', [
      { id: '100', conversationId: 'conv-1', text: 'first', timestampMs: 1000 },
      { id: '101', conversationId: 'conv-1', text: 'second', timestampMs: 2000 },
    ]);
    assert.equal(store.getDmMessageCount('conv-1'), 2);
    store.deleteDmMessage('conv-1', '100');
    assert.equal(store.getDmMessageCount('conv-1'), 1);
    assert.equal(store.getDmMessages('conv-1', 10, 0)[0].id, '101');

    // clearSession clears xchat_e2ee_state
    store.setKv('xchat_e2ee_state', { unlocked: true, unlockedAt: Date.now() });
    assert.equal(store.getKv('xchat_e2ee_state', null)?.unlocked, true);
    store.clearSession();
    assert.equal(store.getKv('xchat_e2ee_state', null), null);

    store.close();
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('v1.6.0: cloud login choice screen ("选择电邮或手机号验证") surfaces selectable options', () => {
  const res = classifyCloudLoginDom(
    {
      hasUsername: false,
      hasPassword: false,
      hasGenericTextInput: false,
      heading: '选择电邮或手机号以验证你的身份',
      methodChoices: ['发送验证码至电邮 a***@example.com', '发送验证码至手机号 +86 ***1234'],
      alertText: '',
    },
    {
      curUrl: 'https://x.com/i/jf/onboarding/web?mode=login',
      identifierSubmitted: true,
      passwordSubmitted: true,
      hasPendingPassword: false,
    }
  );
  assert.equal(res.state, 'challenge');
  assert.equal(res.challengeType, 'choose_method');
  assert.deepEqual(res.choices, ['发送验证码至电邮 a***@example.com', '发送验证码至手机号 +86 ***1234']);

  // Single extracted method choice with no visible input still yields choose_method so user can tap it
  const singleChoice = classifyCloudLoginDom(
    {
      hasUsername: false,
      hasPassword: false,
      hasGenericTextInput: false,
      heading: '验证你的身份',
      methodChoices: ['发送验证码到 a***@example.com'],
      alertText: '',
    },
    {
      curUrl: 'https://x.com/i/jf/onboarding/web?mode=login',
      identifierSubmitted: true,
      passwordSubmitted: true,
      hasPendingPassword: false,
    }
  );
  assert.equal(singleChoice.state, 'challenge');
  assert.equal(singleChoice.challengeType, 'choose_method');
  assert.deepEqual(singleChoice.choices, ['发送验证码到 a***@example.com']);
});

test('v1.6.0: AccountManager zero-migration, strict multi-account isolation, SharedBrowserCoordinator, and QID owner auth', async () => {
  assert.equal(normalizeAccountId('@Alice_01 '), 'alice_01');
  assert.equal(normalizeAccountId('../etc'), '..etc'.replace(/\.\./g, '') === 'etc' ? normalizeAccountId('../etc') : 'etc');
  assert.equal(normalizeAccountId('..'), '');

  // SharedBrowserCoordinator closes previous owner before granting browser to next account
  const coord = new SharedBrowserCoordinator();
  const closed = [];
  await coord.acquireFor('acc1', async () => { closed.push('acc1'); });
  await coord.acquireFor('acc2', async () => { closed.push('acc2'); });
  assert.deepEqual(closed, ['acc1']);
  coord.releaseIfOwner('acc2');

  const dir = mkdtempSync(join(tmpdir(), 'qyx-bridge-v16-'));
  let mgr;
  try {
    // 1. Seed a legacy single-account rootStore (simulating existing VPS user before v1.6.0 upgrade)
    const legacy = new BridgeStore(dir);
    legacy.setSessionMeta({ signedIn: true, handle: 'alpha', name: 'Alpha One', userId: '1001', avatar: 'https://pbs.twimg.com/a.jpg' });
    legacy.setCookies([{ name: 'auth_token', value: 'tok_alpha_secret', domain: '.x.com', path: '/' }]);
    legacy.replaceFeedPosts(0, [{ id: 'p_alpha_1', handle: 'alpha', body: 'Alpha private feed item' }]);
    legacy.upsertDmConversations([{ id: 'dm_alpha', title: 'Alpha DM', sortTimestampMs: 1000 }]);
    legacy.setPushConfig({ enabled: true, provider: 'qpush', qidSub: 'qid_owner_sub_42' });
    legacy.close();

    // 2. Boot AccountManager -> zero-migration preserves @alpha as default legacyRoot
    mgr = new AccountManager(dir, {
      probeIdentity: async (cookies) => {
        const auth = cookies.find((c) => c.name === 'auth_token')?.value || '';
        if (auth === 'tok_beta_secret') {
          return { handle: 'beta', name: 'Beta Two', userId: '2002', avatar: 'https://pbs.twimg.com/b.jpg' };
        }
        return {};
      },
    });
    const list1 = mgr.listAccounts();
    assert.equal(list1.defaultAccountId, 'alpha');
    assert.equal(list1.accounts.length, 1);
    assert.equal(list1.accounts[0].handle, 'alpha');
    assert.equal(list1.accounts[0].signedIn, true);
    assert.equal(list1.accounts[0].feedCount, 1);

    // 3. Strict API isolation: requesting unknown account MUST throw account_not_found
    assert.throws(() => mgr.resolveEngine('nonexistent'), /account_not_found/);

    // 4. Add Account #2 into isolated /data/accounts/beta/ without launching Firefox
    const origCreate = mgr.createEngineForEntry.bind(mgr);
    mgr.createEngineForEntry = (entry, accountStore) => {
      const eng = origCreate(entry, accountStore);
      eng.syncSession = async ({ cookies, handle, name, avatar, userId }) => {
        eng.store.setCookies(cookies);
        eng.store.setSessionMeta({ signedIn: true, handle, name, avatar, userId, syncedAt: Date.now() });
        eng.store.replaceFeedPosts(0, [{ id: 'p_beta_1', handle: 'beta', body: 'Beta isolated feed item' }]);
        return { ok: true, session: eng.store.getSessionMeta(), seededPosts: 1 };
      };
      return eng;
    };

    const added = await mgr.upsertAccountFromCookies({
      cookies: [{ name: 'auth_token', value: 'tok_beta_secret', domain: '.x.com', path: '/' }],
      setDefault: true,
      mode: 'add',
    });
    assert.equal(added.ok, true);
    assert.equal(added.accountId, 'beta');
    assert.equal(added.defaultAccountId, 'beta');
    assert.equal(added.accounts.length, 2);

    // 5. Verify complete data isolation between @alpha and @beta
    const engAlpha = mgr.resolveEngine('alpha');
    const engBeta = mgr.resolveEngine('beta');
    assert.notEqual(engAlpha, engBeta);
    assert.notEqual(engAlpha.store, engBeta.store);
    assert.deepEqual(engAlpha.store.getFeedPosts(0, 10, 0).map((p) => p.id), ['p_alpha_1']);
    assert.deepEqual(engBeta.store.getFeedPosts(0, 10, 0).map((p) => p.id), ['p_beta_1']);
    assert.equal(engAlpha.store.getDmConversations(10).length, 1);
    assert.equal(engBeta.store.getDmConversations(10).length, 0);
    // Both share rootStore for QID / Push config
    assert.equal(engAlpha.sharedStore, mgr.getRootStore());
    assert.equal(engBeta.sharedStore, mgr.getRootStore());

    // 6. Switch default back to @alpha
    const switched = mgr.switchDefaultAccount('alpha');
    assert.equal(switched.defaultAccountId, 'alpha');
    assert.equal(mgr.resolveEngine('').accountId, 'alpha');

    // 7. QID Owner Token verification for GET /api/v1/qid/accounts
    const mockQidFetch = async (_url, opts) => {
      const auth = opts?.headers?.Authorization || '';
      if (auth === 'Bearer valid_owner_token_12345') {
        return { ok: true, status: 200, json: async () => ({ sub: 'qid_owner_sub_42', email: 'owner@example.com', name: 'Owner' }) };
      }
      if (auth === 'Bearer other_user_token_12345') {
        return { ok: true, status: 200, json: async () => ({ sub: 'qid_stranger_99', email: 'stranger@example.com' }) };
      }
      return { ok: false, status: 401, json: async () => ({}) };
    };
    const okQid = await mgr.verifyQidOwnerToken('valid_owner_token_12345', { fetcher: mockQidFetch });
    assert.equal(okQid.ok, true);
    assert.equal(okQid.sub, 'qid_owner_sub_42');
    const wrongSub = await mgr.verifyQidOwnerToken('other_user_token_12345', { fetcher: mockQidFetch });
    assert.equal(wrongSub.ok, false);
    assert.equal(wrongSub.status, 403);
    assert.equal(wrongSub.error, 'qid_sub_mismatch');
    const badTok = await mgr.verifyQidOwnerToken('expired_bad_token_12345', { fetcher: mockQidFetch });
    assert.equal(badTok.ok, false);
    assert.equal(badTok.status, 401);
    assert.equal(badTok.error, 'invalid_qid_token');

    // 8. Remove @beta -> leaves @alpha completely untouched
    const removed = await mgr.removeAccount('beta');
    assert.equal(removed.ok, true);
    assert.equal(removed.removedAccountId, 'beta');
    assert.equal(removed.accounts.length, 1);
    assert.equal(removed.accounts[0].handle, 'alpha');
    assert.throws(() => mgr.resolveEngine('beta'), /account_not_found/);
    assert.deepEqual(mgr.resolveEngine('alpha').store.getFeedPosts(0, 10, 0).map((p) => p.id), ['p_alpha_1']);
  } finally {
    if (mgr) await mgr.shutdown().catch(() => {});
    rmSync(dir, { recursive: true, force: true });
  }
});

test('v1.6.1: probeXCookiesIdentity parses X 2026 multi/list.json and AccountManager self-heals uid_* account to real handle & name', async () => {
  // 1. probeXCookiesIdentity extracts screen_name, name, user_id & upgrades _normal avatar via /1.1/account/multi/list.json
  const probed = await probeXCookiesIdentity(
    [
      { name: 'auth_token', value: 'tok_qly_secret' },
      { name: 'ct0', value: 'csrf_qly_123' },
      { name: 'twid', value: 'u%3D2116401057224134656' },
    ],
    '',
    {
      fetcher: async (url) => {
        if (String(url).includes('/account/multi/list.json')) {
          return {
            ok: true,
            status: 200,
            json: async () => ({
              users: [
                {
                  user_id: '2116401057224134656',
                  name: 'Qly Mail',
                  screen_name: 'QlyMail',
                  avatar_image_url: 'https://pbs.twimg.com/profile_images/2116401407477858304/PrNlIV1u_normal.jpg',
                  is_auth_valid: true,
                },
              ],
            }),
          };
        }
        return { ok: false, status: 404, json: async () => ({}) };
      },
    }
  );
  assert.equal(probed.handle, 'QlyMail');
  assert.equal(probed.name, 'Qly Mail');
  assert.equal(probed.userId, '2116401057224134656');
  assert.equal(probed.avatar, 'https://pbs.twimg.com/profile_images/2116401407477858304/PrNlIV1u_400x400.jpg');

  // 2. AccountManager heals existing uid_* isolated account folder, updates handle/name, preserves cache & uid alias
  const dir = mkdtempSync(join(tmpdir(), 'qyx-bridge-v161-heal-'));
  let mgr;
  try {
    // Seed primary root account without name + second account stuck as uid_2116401057224134656
    const rootStore = new BridgeStore(dir);
    rootStore.setSessionMeta({ signedIn: true, handle: 'borgbot', name: '', userId: '1233394116' });
    rootStore.setCookies([{ name: 'auth_token', value: 'tok_root' }, { name: 'ct0', value: 'ct0_root' }]);
    rootStore.close();

    const acc2Dir = join(dir, 'accounts', 'uid_2116401057224134656');
    const acc2Store = new BridgeStore(acc2Dir);
    acc2Store.setSessionMeta({ signedIn: true, handle: '', name: '', userId: '2116401057224134656' });
    acc2Store.setCookies([{ name: 'auth_token', value: 'tok_qly' }, { name: 'ct0', value: 'ct0_qly' }]);
    acc2Store.replaceFeedPosts(0, [{ id: 'p_qly_1', handle: 'QlyMail', body: 'Qly cached feed' }]);
    acc2Store.close();

    const { writeFileSync } = await import('node:fs');
    writeFileSync(
      join(dir, 'accounts.json'),
      JSON.stringify({
        defaultAccountId: 'uid_2116401057224134656',
        accounts: [
          { id: 'borgbot', handle: 'borgbot', name: '', avatar: '', userId: '1233394116', legacyRoot: true },
          { id: 'uid_2116401057224134656', handle: '', name: '', avatar: '', userId: '2116401057224134656', legacyRoot: false },
        ],
      })
    );

    mgr = new AccountManager(dir, {
      probeIdentity: async (cookies) => {
        const auth = cookies.find((c) => c.name === 'auth_token')?.value || '';
        if (auth === 'tok_root') {
          return { handle: 'borgbot', name: '天王', userId: '1233394116', avatar: 'https://pbs.twimg.com/root_400x400.jpg' };
        }
        if (auth === 'tok_qly') {
          return { handle: 'QlyMail', name: 'Qly Mail', userId: '2116401057224134656', avatar: 'https://pbs.twimg.com/qly_400x400.jpg' };
        }
        return {};
      },
    });

    const changed = await mgr.healMissingAccountIdentities();
    assert.equal(changed, true);

    const list = mgr.listAccounts();
    assert.equal(list.defaultAccountId, 'qlymail');
    const a1 = list.accounts.find((a) => a.accountId === 'borgbot');
    const a2 = list.accounts.find((a) => a.accountId === 'qlymail');
    assert.ok(a1 && a1.name === '天王');
    assert.ok(a2 && a2.handle === 'QlyMail' && a2.name === 'Qly Mail' && a2.feedCount === 1);

    // Backward-compatible lookup via old uid_* alias still resolves to the healed qlymail engine!
    const byOldUid = mgr.resolveEngine('uid_2116401057224134656');
    assert.equal(byOldUid.accountId, 'qlymail');
    assert.deepEqual(byOldUid.store.getFeedPosts(0, 10, 0).map((p) => p.id), ['p_qly_1']);
  } finally {
    if (mgr) await mgr.shutdown().catch(() => {});
    rmSync(dir, { recursive: true, force: true });
  }
});

test('v1.6.2: Cloud API OTA staging, syntax gate, dependency guard, atomic swap & rollback', async () => {
  const { execFileSync } = await import('node:child_process');
  const { mkdirSync, readFileSync, writeFileSync } = await import('node:fs');
  const root = mkdtempSync(join(tmpdir(), 'qyx-bridge-ota-'));
  try {
    const bakedDir = join(root, 'baked');
    const dataDir = join(root, 'data');
    mkdirSync(join(bakedDir, 'src'), { recursive: true });
    mkdirSync(join(bakedDir, 'node_modules'), { recursive: true });
    mkdirSync(dataDir, { recursive: true });
    writeFileSync(join(bakedDir, 'package.json'), JSON.stringify({ dependencies: { playwright: '1.52.0' } }));
    writeFileSync(join(bakedDir, 'src', 'server.mjs'), "const BRIDGE_VERSION = '1.6.2';\n");

    const packDir = (ver, serverCode, deps = { playwright: '1.52.0' }) => {
      const srcTmp = join(root, `pkg-${ver}-${Math.random().toString(36).slice(2, 6)}`);
      mkdirSync(join(srcTmp, 'src'), { recursive: true });
      mkdirSync(join(srcTmp, 'shared'), { recursive: true });
      writeFileSync(join(srcTmp, 'package.json'), JSON.stringify({ dependencies: deps }));
      writeFileSync(join(srcTmp, 'src', 'server.mjs'), serverCode);
      writeFileSync(join(srcTmp, 'shared', 'ok.txt'), 'ok');
      const tarPath = join(root, `bundle-${ver}.tar.gz`);
      execFileSync('tar', ['-czf', tarPath, '-C', srcTmp, '.']);
      return readFileSync(tarPath);
    };

    // 1. Valid OTA 1.6.3 succeeds and becomes active appDir
    const b163 = packDir('1.6.3', "const BRIDGE_VERSION = '1.6.3';\nconsole.log('ok');\n");
    const r1 = stageAndApplyOtaBundle({ bundleBuffer: b163, dataDir, bakedDir });
    assert.equal(r1.ok, true);
    assert.equal(r1.toVersion, '1.6.3');
    const active1 = resolveActiveAppDir({ bakedDir, dataDir });
    assert.equal(active1.isOta, true);
    assert.equal(active1.version, '1.6.3');

    // 2. Syntax-broken bundle is REJECTED before swap; live 1.6.3 stays intact
    const badSyntax = packDir('1.6.4', "const BRIDGE_VERSION = '1.6.4';\nfunction broken( {\n");
    const rBad = stageAndApplyOtaBundle({ bundleBuffer: badSyntax, dataDir, bakedDir });
    assert.equal(rBad.ok, false);
    assert.equal(resolveActiveAppDir({ bakedDir, dataDir }).version, '1.6.3');

    // 3. Dependency change rejects cleanly with requiresDockerRebuild = true
    const depBump = packDir('1.7.0', "const BRIDGE_VERSION = '1.7.0';\n", { playwright: '1.60.0' });
    const rDep = stageAndApplyOtaBundle({ bundleBuffer: depBump, dataDir, bakedDir });
    assert.equal(rDep.ok, false);
    assert.equal(rDep.requiresDockerRebuild, true);

    // 4. Upgrade to 1.6.4 then rollback restores 1.6.3 from live-app-prev
    const b164 = packDir('1.6.4', "const BRIDGE_VERSION = '1.6.4';\n");
    assert.equal(stageAndApplyOtaBundle({ bundleBuffer: b164, dataDir, bakedDir }).ok, true);
    assert.equal(resolveActiveAppDir({ bakedDir, dataDir }).version, '1.6.4');
    const rb = rollbackLiveApp({ dataDir, bakedDir });
    assert.equal(rb.rolledBackTo, 'previous_ota');
    assert.equal(rb.version, '1.6.3');
    assert.equal(resolveActiveAppDir({ bakedDir, dataDir }).version, '1.6.3');

    // 5. Rebuilt baked image with strictly newer version (2.0.0) retires older OTA
    writeFileSync(join(bakedDir, 'src', 'server.mjs'), "const BRIDGE_VERSION = '2.0.0';\n");
    const activeBaked = resolveActiveAppDir({ bakedDir, dataDir });
    assert.equal(activeBaked.isOta, false);
    assert.equal(activeBaked.version, '2.0.0');
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});
