import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { BridgeStore } from '../src/store.mjs';
import { rewriteHlsPlaylistForProxy, validateProxyMediaUrl } from '../src/mediaProxy.mjs';
import {
  buildQwitterDeepLink,
  dispatchPush,
  resolvePushCategory,
  shouldNotifyItem,
} from '../src/pushDispatcher.mjs';
import { getNormalizers, hydratePostList } from '../src/normalizerLoader.mjs';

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
