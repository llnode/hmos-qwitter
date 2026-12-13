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
