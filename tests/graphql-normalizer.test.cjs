const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { test } = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');

// Node 24 supports native TypeScript type stripping via stripTypeScriptTypes (no external ts package required).
const { stripTypeScriptTypes } = require('node:module');

function loadEtsModule(relPath, deps = {}) {
  const src = readFileSync(join(__dirname, '..', relPath), 'utf8');
  let js = stripTypeScriptTypes(src, { mode: 'transform' });
  // Convert ESM imports/exports to lightweight CJS for fast zero-dep node:test execution.
  js = js
    .replace(/import\s+\{([^}]+)\}\s+from\s+['"]([^'"]+)['"];?/g, (_m, names, spec) => {
      return `const {${names}} = __require(${JSON.stringify(spec)});`;
    })
    .replace(/export\s+type\s+[^;]+;/g, '')
    .replace(/export\s+function\s+(\w+)/g, 'function $1')
    .replace(/export\s+class\s+(\w+)/g, 'class $1');
  const exportNames = Array.from(src.matchAll(/export\s+(?:class|function)\s+(\w+)/g), (m) => m[1]);
  js += '\n' + exportNames.map((n) => `exports.${n} = ${n};`).join('\n');
  const exports = {};
  const ctx = {
    exports,
    __require: (spec) => {
      if (deps[spec]) return deps[spec];
      throw new Error('Unmocked import: ' + spec);
    },
    Date,
    Math,
    Number,
    String,
    Array,
    Object,
    Set,
    Map,
    JSON,
    RegExp,
    console,
    DataOperationType: {
      ADD: 'add',
      DELETE: 'delete',
      CHANGE: 'change',
      MOVE: 'move',
      EXCHANGE: 'exchange',
      RELOAD: 'reload'
    }
  };
  vm.runInNewContext(js, ctx, { filename: relPath });
  return exports;
}

const TextTokenizer = loadEtsModule('entry/src/main/ets/core/TextTokenizer.ets');
const FeedModels = loadEtsModule('entry/src/main/ets/core/FeedModels.ets', {
  './TextTokenizer': TextTokenizer
});
const GraphQLNormalizer = loadEtsModule('entry/src/main/ets/core/GraphQLNormalizer.ets', {
  '@kit.PerformanceAnalysisKit': { hilog: { warn: () => {}, info: () => {}, error: () => {} } },
  './FeedModels': FeedModels,
  './TextTokenizer': TextTokenizer
});

function makeTweet(id, handle, text, extra = {}) {
  return {
    __typename: 'Tweet',
    rest_id: id,
    core: {
      user_results: {
        result: {
          is_blue_verified: !!extra.verified,
          core: { screen_name: handle, name: extra.name || handle },
          avatar: { image_url: `https://pbs.twimg.com/profile_images/${id}/pic_normal.jpg` }
        }
      }
    },
    views: { count: extra.views || '1200' },
    quoted_status_result: extra.quoted ? { result: extra.quoted } : undefined,
    legacy: {
      id_str: id,
      full_text: text,
      created_at: 'Sat Dec 05 12:00:00 +0000 2026',
      in_reply_to_status_id_str: extra.replyToId || '',
      in_reply_to_screen_name: extra.replyToHandle || '',
      conversation_id_str: extra.conversationId || id,
      favorite_count: extra.likes || 42,
      retweet_count: extra.reposts || 5,
      reply_count: extra.replies || 3,
      favorited: false,
      retweeted: false,
      bookmarked: false,
      is_quote_status: !!extra.quoted,
      entities: { urls: extra.urls || [], media: extra.media || [] },
      extended_entities: extra.media ? { media: extra.media } : undefined
    }
  };
}

test('Issue 3: HomeTimeline VerticalConversation module & consecutive reply chains stay linked in feed', () => {
  const payload = {
    data: {
      home: {
        home_timeline_urt: {
          instructions: [{
            type: 'TimelineAddEntries',
            entries: [
              {
                entryId: 'home-conversation-100',
                content: {
                  entryType: 'TimelineTimelineModule',
                  displayType: 'VerticalConversation',
                  items: [
                    {
                      entryId: 'home-conversation-100-tweet-100',
                      item: { itemContent: { tweet_results: { result: makeTweet('100', 'alice', 'Thread part 1') } } }
                    },
                    {
                      entryId: 'home-conversation-100-tweet-101',
                      item: { itemContent: { tweet_results: { result: makeTweet('101', 'alice', 'Thread part 2', { replyToId: '100', replyToHandle: 'alice' }) } } }
                    }
                  ]
                }
              },
              {
                entryId: 'tweet-200',
                content: {
                  entryType: 'TimelineTimelineItem',
                  itemContent: { tweet_results: { result: makeTweet('200', 'bob', 'Standalone parent') } }
                }
              },
              {
                entryId: 'tweet-201',
                content: {
                  entryType: 'TimelineTimelineItem',
                  itemContent: { tweet_results: { result: makeTweet('201', 'carol', 'Direct reply right below', { replyToId: '200', replyToHandle: 'bob' }) } }
                }
              },
              {
                entryId: 'promoted-tweet-999',
                content: {
                  entryType: 'TimelineTimelineItem',
                  itemContent: { promotedMetadata: { ad: true }, tweet_results: { result: makeTweet('999', 'ads', 'Buy now') } }
                }
              }
            ]
          }]
        }
      }
    }
  };

  const batch = GraphQLNormalizer.parseTimelineGraphQL('HomeTimeline', JSON.stringify(payload));
  assert.ok(batch);
  assert.equal(batch.posts.length, 4, 'Promoted ad filtered, 4 real posts kept');

  // Module pair 100 -> 101 connected
  assert.equal(batch.posts[0].id, '100');
  assert.equal(batch.posts[0].connectedAbove, false);
  assert.equal(batch.posts[0].connectedBelow, true);
  assert.equal(batch.posts[1].id, '101');
  assert.equal(batch.posts[1].connectedAbove, true);
  assert.equal(batch.posts[1].connectedBelow, false);
  assert.equal(batch.posts[1].replyToId, '100');

  // Adjacent direct reply 200 -> 201 connected even without a module wrapper
  assert.equal(batch.posts[2].id, '200');
  assert.equal(batch.posts[2].connectedAbove, false);
  assert.equal(batch.posts[2].connectedBelow, true);
  assert.equal(batch.posts[3].id, '201');
  assert.equal(batch.posts[3].connectedAbove, true);
  assert.equal(batch.posts[3].connectedBelow, false);
});

test('Issue 4 + Issue 2: Quoted tweet has exact path & video variants for instant 1-tap opening and zero-wait playback', () => {
  const quoted = makeTweet('500', 'nasa', 'Launch video https://t.co/vid', {
    verified: true,
    media: [{
      type: 'video',
      url: 'https://t.co/vid',
      media_url_https: 'https://pbs.twimg.com/ext_tw_video_thumb/500/pu/img/thumb.jpg',
      original_info: { width: 1920, height: 1080 },
      video_info: {
        aspect_ratio: [16, 9],
        duration_millis: 65000,
        variants: [
          { bitrate: 832000, content_type: 'video/mp4', url: 'https://video.twimg.com/ext_tw_video/500/pu/vid/720.mp4' },
          { content_type: 'application/x-mpegURL', url: 'https://video.twimg.com/ext_tw_video/500/pu/pl/master.m3u8?tag=12' },
          { bitrate: 2176000, content_type: 'video/mp4', url: 'https://video.twimg.com/ext_tw_video/500/pu/vid/1080.mp4' }
        ]
      }
    }]
  });

  const outer = makeTweet('600', 'steve', 'Check this out @nasa https://t.co/q', {
    quoted,
    urls: [{ url: 'https://t.co/q', expanded_url: 'https://x.com/nasa/status/500', display_url: 'x.com/nasa/status/500' }]
  });

  const post = GraphQLNormalizer.parseTweetResult(outer);
  assert.ok(post);
  assert.equal(post.quote, true);
  assert.ok(post.quotedPost);
  assert.equal(post.quotedPost.id, '500');
  assert.equal(post.quotedPost.path, '/nasa/status/500');
  assert.equal(post.quotedPost.video, true);
  assert.equal(post.quotedPost.videoDuration, '1:05');
  assert.deepEqual(Array.from(post.quotedPost.videoSources), [
    'https://video.twimg.com/ext_tw_video/500/pu/pl/master.m3u8?tag=12',
    'https://video.twimg.com/ext_tw_video/500/pu/vid/1080.mp4',
    'https://video.twimg.com/ext_tw_video/500/pu/vid/720.mp4'
  ]);

  // Precomputed tokens eliminate regex work during build()
  assert.ok(post.tokens.some((t) => t.kind === 'mention' && t.label === '@nasa'));

  // 1-tap conversion to focus post carries full media & video sources
  const focus = post.toQuotedFocusPost();
  assert.ok(focus);
  assert.equal(focus.id, '500');
  assert.equal(focus.videoSources.length, 3);
});

test('Issue 5: First sub-reply of a comment is nested ONLY under its parent comment, never duplicated at top level', () => {
  const payload = {
    data: {
      threaded_conversation_with_injections_v2: {
        instructions: [{
          type: 'TimelineAddEntries',
          entries: [
            {
              entryId: 'tweet-1000',
              content: {
                entryType: 'TimelineTimelineItem',
                itemContent: { tweet_results: { result: makeTweet('1000', 'op', 'Main post') } }
              }
            },
            {
              entryId: 'conversationthread-2000',
              content: {
                entryType: 'TimelineTimelineModule',
                items: [
                  {
                    entryId: 'conversationthread-2000-tweet-2000',
                    item: { itemContent: { tweet_results: { result: makeTweet('2000', 'c1', 'First comment', { replyToId: '1000' }) } } }
                  },
                  {
                    // Even if X omits in_reply_to_status_id_str or sets it to focal, module position proves it is a reply to 2000!
                    entryId: 'conversationthread-2000-tweet-2001',
                    item: { itemContent: { tweet_results: { result: makeTweet('2001', 'r1', 'First reply to First comment', { replyToId: '' }) } } }
                  }
                ]
              }
            },
            {
              // Duplicate delivery of 2001 as a standalone entry later in payload (must still be deduplicated!)
              entryId: 'tweet-2001-dup',
              content: {
                entryType: 'TimelineTimelineItem',
                itemContent: { tweet_results: { result: makeTweet('2001', 'r1', 'First reply to First comment', { replyToId: '1000' }) } }
              }
            },
            {
              entryId: 'conversationthread-3000',
              content: {
                entryType: 'TimelineTimelineModule',
                items: [
                  {
                    entryId: 'conversationthread-3000-tweet-3000',
                    item: { itemContent: { tweet_results: { result: makeTweet('3000', 'c2', 'Second top-level comment', { replyToId: '1000' }) } } }
                  }
                ]
              }
            }
          ]
        }]
      }
    }
  };

  const thread = GraphQLNormalizer.parseTweetDetailGraphQL('1000', JSON.stringify(payload));
  assert.ok(thread);
  assert.equal(thread.focal.id, '1000');
  assert.equal(thread.roots.length, 2, 'Only 2000 and 3000 are top-level comments; 2001 MUST NOT be top-level');
  assert.equal(thread.roots[0].post.id, '2000');
  assert.equal(thread.roots[0].children.length, 1);
  assert.equal(thread.roots[0].children[0].post.id, '2001');
  assert.equal(thread.roots[1].post.id, '3000');
  assert.equal(thread.roots[1].children.length, 0);

  // Pagination merge: late-arriving batch repeating 2001 + adding 4000 must NOT duplicate 2001!
  const page2 = {
    data: {
      threaded_conversation_with_injections_v2: {
        instructions: [{
          type: 'TimelineAddEntries',
          entries: [
            {
              entryId: 'tweet-2001-late',
              content: {
                entryType: 'TimelineTimelineItem',
                itemContent: { tweet_results: { result: makeTweet('2001', 'r1', 'First reply to First comment', { replyToId: '1000' }) } }
              }
            },
            {
              entryId: 'conversationthread-4000',
              content: {
                entryType: 'TimelineTimelineModule',
                items: [{
                  entryId: 'conversationthread-4000-tweet-4000',
                  item: { itemContent: { tweet_results: { result: makeTweet('4000', 'c3', 'Third top-level comment', { replyToId: '1000' }) } } }
                }]
              }
            }
          ]
        }]
      }
    }
  };
  const mergedThread = GraphQLNormalizer.parseTweetDetailGraphQL('1000', JSON.stringify(page2), thread);
  assert.equal(mergedThread.roots.length, 3, '2000, 3000, 4000 only — 2001 stays strictly nested under 2000');
  assert.equal(mergedThread.roots[0].children.length, 1);
  assert.equal(mergedThread.roots[0].children[0].post.id, '2001');
  assert.equal(mergedThread.roots[2].post.id, '4000');
});

test('IncrementalDataSource uses onDataAdd for pagination instead of full onDataReloaded', () => {
  const DataSourceMod = loadEtsModule('entry/src/main/ets/core/IncrementalDataSource.ets');
  const ds = new DataSourceMod.IncrementalDataSource((item) => item.id);
  const events = [];
  ds.registerDataChangeListener({
    onDataReloaded: () => events.push('reload'),
    onDataAdd: (i) => events.push('add:' + i),
    onDataChange: (i) => events.push('change:' + i),
    onDataDelete: (i) => events.push('del:' + i),
    onDataMove: () => {}
  });

  const p1 = { id: '1' };
  const p2 = { id: '2' };
  const p3 = { id: '3' };
  ds.update([p1, p2]);
  assert.deepEqual(events, ['reload']);

  events.length = 0;
  ds.update([p1, p2, p3]);
  assert.ok(!events.includes('reload'), 'Tail append MUST NOT trigger full onDataReloaded');
  assert.ok(events.includes('add:2'), 'Tail append emits targeted onDataAdd(2)');
});

test('IncrementalDataSource strictly obeys ArkUI single-protocol rule (never mixes onDatasetChange with legacy methods)', () => {
  const DataSourceMod = loadEtsModule('entry/src/main/ets/core/IncrementalDataSource.ets');
  const ds = new DataSourceMod.IncrementalDataSource((item) => item.id);
  let mode = '';
  const opsLog = [];
  const assertMode = (nextMode) => {
    if (mode && mode !== nextMode) {
      throw new Error('401: onDatasetChange cannot be used with other interface');
    }
    mode = nextMode;
  };
  ds.registerDataChangeListener({
    onDatasetChange: (ops) => {
      assertMode('batch');
      opsLog.push(ops);
    },
    onDataReloaded: () => assertMode('legacy'),
    onDataAdd: () => assertMode('legacy'),
    onDataChange: () => assertMode('legacy'),
    onDataDelete: () => assertMode('legacy'),
    onDataMove: () => assertMode('legacy')
  });

  const p0 = { id: '0', v: 1 };
  const p1 = { id: '1', v: 1 };
  const p2 = { id: '2', v: 1 };
  const p2Updated = { id: '2', v: 2 };
  const p3 = { id: '3', v: 1 };

  // 1. Initial load (RELOAD)
  ds.update([p1, p2]);
  // 2. Refresh prepend (ADD at 0)
  ds.update([p0, p1, p2]);
  // 3. Pagination tail append (CHANGE + ADD at 3)
  ds.update([p0, p1, p2Updated, p3]);
  // 4. Same-length in-place update (CHANGE)
  ds.update([p0, { id: '1', v: 2 }, p2Updated, p3]);
  // 5. Clear (RELOAD)
  ds.clear();

  assert.equal(mode, 'batch');
  assert.equal(opsLog[0][0].type, 'reload');
  assert.equal(opsLog[1][0].type, 'add');
  assert.equal(opsLog[1][0].index, 0);
  assert.equal(opsLog[1][0].count, 1);
  assert.ok(opsLog[2].some((op) => op.type === 'add' && op.index === 3 && op.count === 1));
  assert.ok(opsLog[3].some((op) => op.type === 'change' && op.index === 1));
  assert.equal(opsLog[4][0].type, 'reload');
});

test('Retweet unwrapping and mergeFeedLists enrich videoSources & preserve thread links', () => {
  const original = makeTweet('700', 'author', 'Original video clip');
  const rt = {
    __typename: 'Tweet',
    rest_id: '701',
    core: {
      user_results: {
        result: { core: { screen_name: 'reposter', name: 'Reposter Name' } }
      }
    },
    legacy: {
      id_str: '701',
      full_text: 'RT @author: Original video clip',
      retweeted_status_result: { result: original }
    }
  };
  const parsed = GraphQLNormalizer.parseTweetResult(rt);
  assert.ok(parsed);
  assert.equal(parsed.id, '700');
  assert.equal(parsed.handle, 'author');
  assert.equal(parsed.context, 'Reposter Name 转帖');

  const richer = GraphQLNormalizer.parseTweetResult(makeTweet('700', 'author', 'Original video clip', {
    media: [{
      type: 'video',
      media_url_https: 'https://pbs.twimg.com/ext_tw_video_thumb/700/img.jpg',
      video_info: {
        duration_millis: 12000,
        variants: [{ content_type: 'application/x-mpegURL', url: 'https://video.twimg.com/ext_tw_video/700/pl/m.m3u8' }]
      }
    }]
  }));
  const merged = FeedModels.mergeFeedLists([parsed], [richer], false);
  assert.equal(merged.length, 1);
  assert.equal(merged[0].videoSources.length, 1);
  assert.equal(merged[0].videoDuration, '0:12');
});

test('Issue 2: HLS quality preference (p1080/1080p/p720/auto) maps to WxH and NEVER strips all variants', () => {
  const VideoQuality = loadEtsModule('entry/src/main/ets/web/VideoQuality.ets');
  const HlsPlaylist = loadEtsModule('entry/src/main/ets/web/HlsPlaylist.ets');
  const master = [
    '#EXTM3U',
    '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",DEFAULT=YES,URI="aud.m3u8"',
    '#EXT-X-STREAM-INF:BANDWIDTH=832000,RESOLUTION=640x360,AUDIO="aud"',
    '360.m3u8',
    '#EXT-X-STREAM-INF:BANDWIDTH=2176000,RESOLUTION=1280x720,AUDIO="aud"',
    '720.m3u8'
  ].join('\n');
  const lines = HlsPlaylist.hlsLines(master);
  const avail = VideoQuality.hlsResolutions(lines);
  // Passing p1080 directly to selectHlsResolution previously stripped ALL streams!
  // Mapping through preferredVideoResolution first yields 1280x720.
  const target = VideoQuality.preferredVideoResolution(avail, 'p1080');
  assert.equal(target, '1280x720');
  const selected = VideoQuality.selectHlsResolution(lines, target);
  assert.ok(selected.includes('720.m3u8'));
  assert.ok(!selected.includes('360.m3u8'));
});

test('X Recommended Video Feed: ImmersiveMedia & ExplorePage parse recommended videos in order and strip promoted ads', () => {
  const makeVideoTweet = (id, handle, text, hlsUrl) => makeTweet(id, handle, text, {
    media: [{
      type: 'video',
      media_url_https: `https://pbs.twimg.com/ext_tw_video_thumb/${id}/img.jpg`,
      original_info: { width: 1080, height: 1920 },
      video_info: {
        aspect_ratio: [9, 16],
        duration_millis: 18500,
        variants: [
          { content_type: 'application/x-mpegURL', url: hlsUrl },
          { bitrate: 2176000, content_type: 'video/mp4', url: `https://video.twimg.com/ext_tw_video/${id}/vid/1080.mp4` }
        ]
      }
    }]
  });

  const immersivePayload = {
    data: {
      immersiveMedia: {
        timeline: {
          instructions: [{
            type: 'TimelineAddEntries',
            entries: [
              {
                entryId: 'tweet-8001',
                content: {
                  entryType: 'TimelineItem',
                  itemContent: {
                    tweet_results: { result: makeVideoTweet('8001', 'creator1', 'Recommended clip #1', 'https://video.twimg.com/ext_tw_video/8001/pl/m.m3u8') }
                  }
                }
              },
              {
                entryId: 'promoted-tweet-8999',
                content: {
                  entryType: 'TimelineItem',
                  itemContent: {
                    promotedMetadata: { impressionId: 'ad1' },
                    tweet_results: { result: makeVideoTweet('8999', 'sponsor', 'Ad video', 'https://video.twimg.com/ext_tw_video/8999/pl/m.m3u8') }
                  }
                }
              },
              {
                entryId: 'tweet-8002',
                content: {
                  entryType: 'TimelineTimelineItem',
                  itemContent: {
                    tweet_results: { result: makeVideoTweet('8002', 'creator2', 'Recommended clip #2', 'https://video.twimg.com/ext_tw_video/8002/pl/m.m3u8') }
                  }
                }
              },
              {
                entryId: 'cursor-bottom-0',
                content: { entryType: 'TimelineCursor', cursorType: 'Bottom', value: 'CUR_IMM_NEXT' }
              }
            ]
          }]
        }
      }
    }
  };

  const batch = GraphQLNormalizer.parseTimelineGraphQL('ImmersiveMedia', JSON.stringify(immersivePayload));
  assert.ok(batch);
  assert.equal(batch.bottomCursor, 'CUR_IMM_NEXT');
  assert.deepEqual(Array.from(batch.posts, (p) => p.id), ['8001', '8002']);
  assert.equal(batch.posts[0].video, true);
  assert.equal(batch.posts[0].videoSources[0], 'https://video.twimg.com/ext_tw_video/8001/pl/m.m3u8');

  // Verify resilient recursive discovery for renamed / deeply nested X video recommendation wrappers
  const explorePayload = {
    data: {
      explore_page: {
        body: {
          initialTimeline: {
            timeline: {
              timeline: {
                instructions: [{
                  type: 'TimelineAddEntries',
                  entries: [{
                    entryId: 'tweet-8003',
                    content: {
                      entryType: 'TimelineTimelineItem',
                      itemContent: {
                        tweet_results: { result: makeVideoTweet('8003', 'creator3', 'Explore video clip #3', 'https://video.twimg.com/ext_tw_video/8003/pl/m.m3u8') }
                      }
                    }
                  }]
                }]
              }
            }
          }
        }
      }
    }
  };
  const exploreBatch = GraphQLNormalizer.parseTimelineGraphQL('VideoFeed:ExplorePage', JSON.stringify(explorePayload));
  assert.ok(exploreBatch);
  assert.deepEqual(Array.from(exploreBatch.posts, (p) => p.id), ['8003']);
  assert.equal(exploreBatch.posts[0].videoSources.length, 2);
});

test('Audit P0: parseTweetDetailGraphQL keeps ancestors above focal even when existing.focal is pre-populated', () => {
  const existing = new FeedModels.ThreadData('5000');
  existing.focal = GraphQLNormalizer.parseTweetResult(makeTweet('5000', 'op', 'Focal reply', { replyToId: '4999' }));

  const payload = {
    data: {
      threaded_conversation_with_injections_v2: {
        instructions: [
          {
            type: 'TimelineAddEntries',
            entries: [
              {
                entryId: 'tweet-4999',
                content: {
                  entryType: 'TimelineTimelineItem',
                  itemContent: { tweet_results: { result: makeTweet('4999', 'root_user', 'Parent tweet') } }
                }
              },
              {
                entryId: 'tweet-5000',
                content: {
                  entryType: 'TimelineTimelineItem',
                  itemContent: { tweet_results: { result: makeTweet('5000', 'op', 'Focal reply', { replyToId: '4999' }) } }
                }
              },
              {
                entryId: 'conversationthread-5001',
                content: {
                  entryType: 'TimelineTimelineModule',
                  items: [{
                    entryId: 'conversationthread-5001-tweet-5001',
                    item: { itemContent: { tweet_results: { result: makeTweet('5001', 'reply1', 'First reply', { replyToId: '5000' }) } } }
                  }]
                }
              }
            ]
          },
          {
            type: 'TimelineAddToModule',
            moduleItems: [{
              entryId: 'conversationthread-5001-tweet-5002',
              item: { itemContent: { tweet_results: { result: makeTweet('5002', 'reply2', 'Nested pagination reply', { replyToId: '5001' }) } } }
            }]
          }
        ]
      }
    }
  };

  const thread = GraphQLNormalizer.parseTweetDetailGraphQL('5000', JSON.stringify(payload), existing);
  assert.ok(thread);
  assert.deepEqual(Array.from(thread.ancestors, (p) => p.id), ['4999'], '4999 must stay an ancestor, NOT a reply');
  assert.equal(thread.focal.id, '5000');
  assert.equal(thread.roots.length, 1);
  assert.equal(thread.roots[0].post.id, '5001');
  assert.equal(thread.roots[0].children.length, 1, 'TimelineAddToModule reply attaches cleanly');
  assert.equal(thread.roots[0].children[0].post.id, '5002');
});

test('Audit P1: SearchTimeline People extracts TimelineUser results into batch.users', () => {
  const payload = {
    data: {
      search_by_raw_query: {
        search_timeline: {
          timeline: {
            instructions: [{
              type: 'TimelineAddEntries',
              entries: [{
                entryId: 'user-42',
                content: {
                  entryType: 'TimelineTimelineItem',
                  itemContent: {
                    itemType: 'TimelineUser',
                    user_results: {
                      result: {
                        __typename: 'User',
                        rest_id: '42',
                        is_blue_verified: true,
                        core: { screen_name: 'openai', name: 'OpenAI' },
                        avatar: { image_url: 'https://pbs.twimg.com/profile_images/42/a_normal.jpg' },
                        legacy: { description: 'AI research', followers_count: 1500000, friends_count: 5 }
                      }
                    }
                  }
                }
              }]
            }]
          }
        }
      }
    }
  };
  const batch = GraphQLNormalizer.parseTimelineGraphQL('SearchTimeline', JSON.stringify(payload));
  assert.ok(batch);
  assert.equal(batch.users.length, 1);
  assert.equal(batch.users[0].handle, 'openai');
  assert.equal(batch.users[0].name, 'OpenAI');
  assert.equal(batch.users[0].verified, true);
  assert.equal(batch.users[0].followersPath, '/openai/followers');
});

test('Audit P1: mergeFeedLists prepend preserves fresher incoming counts & TextTokenizer handles emails and parenthesized URLs', () => {
  const stale = GraphQLNormalizer.parseTweetResult(makeTweet('910', 'alice', 'Hi', { likes: 10, reposts: 1 }));
  const fresh = GraphQLNormalizer.parseTweetResult(makeTweet('910', 'alice', 'Hi', { likes: 99, reposts: 12 }));
  const merged = FeedModels.mergeFeedLists([stale], [fresh], true);
  assert.equal(merged.length, 1);
  assert.equal(merged[0].likes, '99');
  assert.equal(merged[0].reposts, '12');

  const tokens = TextTokenizer.tokenizePostBody('Contact foo@bar.com or see (https://example.com/a) and @alice');
  assert.ok(!tokens.some((t) => t.kind === 'mention' && t.label === '@bar'), 'Email domain must not become @mention');
  assert.ok(tokens.some((t) => t.kind === 'url' && t.target === 'https://example.com/a'), 'Trailing ) stripped from URL');
  assert.ok(tokens.some((t) => t.kind === 'mention' && t.label === '@alice'));
});

test('Audit P0: VideoQuality handles auto preference without NaN and strips silent video-only HLS streams', () => {
  const VideoQuality = loadEtsModule('entry/src/main/ets/web/VideoQuality.ets');
  const HlsPlaylist = loadEtsModule('entry/src/main/ets/web/HlsPlaylist.ets');
  const master = [
    '#EXTM3U',
    '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",DEFAULT=YES,URI="aud.m3u8"',
    '#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360',
    'silent_360.m3u8',
    '#EXT-X-STREAM-INF:BANDWIDTH=2176000,RESOLUTION=1280x720,AUDIO="aud"',
    'audio_720.m3u8'
  ].join('\n');
  const lines = HlsPlaylist.hlsLines(master);
  const autoSelected = VideoQuality.selectHlsResolution(lines, '');
  assert.ok(autoSelected.includes('audio_720.m3u8'));
  assert.ok(!autoSelected.includes('silent_360.m3u8'), 'Silent video-only variant stripped even in auto mode');
  assert.equal(VideoQuality.preferredVideoResolution(['640x360', '1280x720'], 'auto'), '1280x720');
  assert.equal(VideoQuality.preferredVideoResolution(['640x360', '1280x720'], '720p'), '1280x720');
  const ordered = VideoQuality.videoSourceOrder([
    'https://video.twimg.com/ext_tw_video/1/vid/avc1/1280x720/hi.mp4',
    'https://video.twimg.com/ext_tw_video/1/vid/avc1/640x360/low.mp4'
  ], '', 'auto');
  assert.equal(ordered[0], 'https://video.twimg.com/ext_tw_video/1/vid/avc1/1280x720/hi.mp4');
  const capped = VideoQuality.videoSourceOrder([
    'https://video.twimg.com/ext_tw_video/1/vid/avc1/1280x720/hi.mp4',
    'https://video.twimg.com/ext_tw_video/1/vid/avc1/640x360/low.mp4'
  ], '', '480p');
  assert.equal(capped[0], 'https://video.twimg.com/ext_tw_video/1/vid/avc1/640x360/low.mp4');

  // Direct muxed MP4 beats HLS master on auto (faster 1-RTT start + guaranteed muxed AAC audio),
  // preferring <= 720p MP4 over giant 1080p MP4 on auto while honoring explicit 1080p selection.
  const mixed = VideoQuality.videoSourceOrder([
    'https://video.twimg.com/ext_tw_video/1/pl/master.m3u8?tag=12',
    'https://video.twimg.com/ext_tw_video/1/vid/avc1/1920x1080/full.mp4?tag=12',
    'https://video.twimg.com/ext_tw_video/1/vid/avc1/1280x720/hd.mp4?tag=12',
    'https://video.twimg.com/ext_tw_video/1/vid/avc1/640x360/sd.mp4?tag=12'
  ], '', 'auto');
  assert.equal(mixed[0], 'https://video.twimg.com/ext_tw_video/1/vid/avc1/1280x720/hd.mp4?tag=12');
  const mixed1080 = VideoQuality.videoSourceOrder([
    'https://video.twimg.com/ext_tw_video/1/pl/master.m3u8?tag=12',
    'https://video.twimg.com/ext_tw_video/1/vid/avc1/1920x1080/full.mp4?tag=12',
    'https://video.twimg.com/ext_tw_video/1/vid/avc1/1280x720/hd.mp4?tag=12'
  ], '', 'p1080');
  assert.equal(mixed1080[0], 'https://video.twimg.com/ext_tw_video/1/vid/avc1/1920x1080/full.mp4?tag=12');

  // selectBestHlsMaster narrows multi-variant HLS to 1 audio-bearing stream + its matching audio group with DEFAULT=YES,AUTOSELECT=YES.
  const xMaster = HlsPlaylist.hlsLines([
    '#EXTM3U',
    '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio-32000",NAME="Audio",URI="aud32.m3u8"',
    '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio-128000",NAME="Audio",URI="aud128.m3u8"',
    '#EXT-X-STREAM-INF:BANDWIDTH=600000,RESOLUTION=640x360',
    'silent360.m3u8',
    '#EXT-X-STREAM-INF:BANDWIDTH=900000,RESOLUTION=640x360,AUDIO="audio-32000"',
    'v360.m3u8',
    '#EXT-X-STREAM-INF:BANDWIDTH=2400000,RESOLUTION=1280x720,AUDIO="audio-128000"',
    'v720.m3u8',
    '#EXT-X-STREAM-INF:BANDWIDTH=8000000,RESOLUTION=1920x1080,AUDIO="audio-128000"',
    'v1080.m3u8'
  ].join('\n'));
  const singleAuto = VideoQuality.selectBestHlsMaster(xMaster, '');
  assert.ok(singleAuto.includes('v720.m3u8'));
  assert.ok(!singleAuto.includes('v360.m3u8'));
  assert.ok(!singleAuto.includes('v1080.m3u8'));
  assert.ok(!singleAuto.includes('silent360.m3u8'));
  const keptAudioLines = singleAuto.filter((l) => l.startsWith('#EXT-X-MEDIA:'));
  assert.equal(keptAudioLines.length, 1);
  assert.ok(keptAudioLines[0].includes('GROUP-ID="audio-128000"'));
  assert.ok(keptAudioLines[0].includes('DEFAULT=YES'));
  assert.ok(keptAudioLines[0].includes('AUTOSELECT=YES'));
});

test('Profile resilience: UserTweets extracts full ProfileData from authored tweet when UserByScreenName is skipped', () => {
  const userTweet = makeTweet('9010', 'elonmusk', 'Starship launch update', { verified: true, name: 'Elon Musk' });
  userTweet.core.user_results.result.legacy = {
    description: 'Mars & Cars',
    followers_count: 200000000,
    friends_count: 850,
    profile_banner_url: 'https://pbs.twimg.com/profile_banners/44196397/1700000000'
  };
  const payload = {
    data: {
      user: {
        result: {
          timeline_v2: {
            timeline: {
              instructions: [{
                type: 'TimelineAddEntries',
                entries: [{
                  entryId: 'tweet-9010',
                  content: {
                    entryType: 'TimelineTimelineItem',
                    itemContent: { tweet_results: { result: userTweet } }
                  }
                }]
              }]
            }
          }
        }
      }
    }
  };
  const batch = GraphQLNormalizer.parseTimelineGraphQL('UserTweets', JSON.stringify(payload));
  assert.ok(batch);
  assert.equal(batch.posts.length, 1);
  assert.ok(batch.profile, 'ProfileData must be extracted from UserTweets even without UserByScreenName');
  assert.equal(batch.profile.handle, 'elonmusk');
  assert.equal(batch.profile.name, 'Elon Musk');
  assert.equal(batch.profile.bio, 'Mars & Cars');
  assert.equal(batch.profile.followers, '200M');
  assert.equal(batch.profile.banner, 'https://pbs.twimg.com/profile_banners/44196397/1700000000');

  const spotlight = GraphQLNormalizer.parseTimelineGraphQL('ProfileSpotlightsQuery', JSON.stringify({
    data: {
      user_result_by_screen_name: {
        result: {
          core: { screen_name: 'nasa', name: 'NASA' },
          profile_bio: { description: 'Exploring the universe' },
          is_blue_verified: true,
          legacy: { followers_count: 80000000, friends_count: 180 }
        }
      }
    }
  }));
  assert.ok(spotlight && spotlight.profile);
  assert.equal(spotlight.profile.handle, 'nasa');
  assert.equal(spotlight.profile.bio, 'Exploring the universe');
});

test('Round-2 regressions: single-pass entity decode, hollow spotlight omits fake 0 counts, CJK @mention & numeric #123', () => {
  const hollowSpotlight = GraphQLNormalizer.parseTimelineGraphQL('ProfileSpotlightsQuery', JSON.stringify({
    data: {
      user_result_by_screen_name: {
        result: {
          core: { screen_name: 'alice', name: 'Alice' },
          legacy: { screen_name: 'alice', name: 'Alice' }
        }
      }
    }
  }));
  assert.ok(hollowSpotlight && hollowSpotlight.profile);
  assert.equal(hollowSpotlight.profile.followers, '', 'Missing followers_count must remain empty instead of fake "0"');
  assert.equal(hollowSpotlight.profile.following, '', 'Missing friends_count must remain empty instead of fake "0"');

  const tweet = makeTweet('9100', 'alice', 'Check &amp;quot; https://t.co/u1');
  tweet.legacy.favorite_count = 999500;
  tweet.legacy.entities.urls = [{
    url: 'https://t.co/u1',
    expanded_url: 'https://example.com/?a=1&b=2',
    display_url: 'example.com/?a=1&amp;quot;2',
    indices: [17, 32]
  }];
  const parsed = GraphQLNormalizer.parseTweetResult(tweet);
  assert.ok(parsed);
  assert.equal(parsed.likes, '1M', '999500 formats as 1M instead of 1000K');
  assert.equal(parsed.body, 'Check &quot; example.com/?a=1&quot;2', 'Single-pass entity decode preserves literal &quot;');
  const urlTok = parsed.tokens.find((t) => t.kind === 'url');
  assert.ok(urlTok && urlTok.target === 'https://example.com/?a=1&b=2', 'BodyLinkRef still matches single-decoded display_url');

  const cjkTokens = TextTokenizer.tokenizePostBody('今天@elonmusk提到了#123和#HarmonyOS https://en.wikipedia.org/wiki/Foo_(bar)结束');
  assert.ok(cjkTokens.some((t) => t.kind === 'mention' && t.target === '@elonmusk'), 'CJK-adjacent @mention tokenizes cleanly');
  assert.ok(!cjkTokens.some((t) => t.kind === 'hashtag' && t.target === '#123'), 'Pure-numeric #123 stays plain text');
  assert.ok(cjkTokens.some((t) => t.kind === 'hashtag' && t.target === '#HarmonyOS'), 'Valid hashtag tokenizes');
  assert.ok(cjkTokens.some((t) => t.kind === 'url' && t.target === 'https://en.wikipedia.org/wiki/Foo_(bar)'), 'Balanced parens kept & trailing CJK excluded');
});

test('Timeline swipe stability: mergeFeedLists keeps reference & rev unchanged when only reactive counts/time update', () => {
  const existing = GraphQLNormalizer.parseTweetResult(makeTweet('9500', 'alice', 'Hello timeline', { likes: 10, reposts: 2, views: '100' }));
  const initialRev = existing.rev;
  const incomingCountsOnly = GraphQLNormalizer.parseTweetResult(makeTweet('9500', 'alice', 'Hello timeline', { likes: 45, reposts: 9, views: '500' }));
  const merged = FeedModels.mergeFeedLists([existing], [incomingCountsOnly], false);
  assert.equal(merged.length, 1);
  assert.strictEqual(merged[0], existing, 'Reference identity preserved so IncrementalDataSource emits zero CHANGE teardown');
  assert.equal(merged[0].rev, initialRev, 'LazyForEach key rev stays stable for count-only updates');
  assert.equal(merged[0].likes, '45', 'Fresh reactive counts still applied');
  assert.equal(merged[0].reposts, '9');

  const incomingBodyChange = GraphQLNormalizer.parseTweetResult(makeTweet('9500', 'alice', 'Hello timeline with expanded full note body', { likes: 45, reposts: 9 }));
  const mergedBody = FeedModels.mergeFeedLists([existing], [incomingBodyChange], false);
  assert.notStrictEqual(mergedBody[0], existing, 'Structural body change clones PostData');
  assert.equal(mergedBody[0].rev, initialRev + 1, 'Structural body change increments rev for redraw');
});

test('Migrated X GraphQL Tweet schema: extracts text/media outside legacy and derives timestamp from Snowflake ID', () => {
  const migrated = {
    __typename: 'Tweet',
    rest_id: '1998000000000000000',
    core: {
      user_results: {
        result: {
          core: { screen_name: 'soarchen', name: '老陳さま' },
          avatar: { image_url: 'https://pbs.twimg.com/profile_images/1/a_normal.jpg' }
        }
      }
    },
    full_text: 'Migrated tweet body https://t.co/img1',
    entities: {
      media: [{ type: 'photo', url: 'https://t.co/img1', media_url_https: 'https://pbs.twimg.com/media/migrated.jpg' }]
    },
    views: { count: '25' },
    legacy: {
      reply_count: 29,
      favorite_count: 63
    }
  };
  const post = GraphQLNormalizer.parseTweetResult(migrated);
  assert.ok(post);
  assert.equal(post.body, 'Migrated tweet body');
  assert.equal(post.photos.length, 1);
  assert.equal(post.photos[0], 'https://pbs.twimg.com/media/migrated.jpg');
  assert.equal(post.replies, '29');
  assert.equal(post.likes, '63');
  assert.equal(post.views, '25');
  assert.ok(post.createdAtMs > 1700000000000, 'Snowflake ID provides exact createdAtMs when created_at is omitted');
  assert.ok(post.time.length > 0, 'Relative time label populated from Snowflake fallback');
});

test('mergeFeedLists upgrades truncated DOM fallback post when full GraphQL body arrives', () => {
  const domPost = new FeedModels.PostData();
  domPost.id = '1999999999999999001';
  domPost.body = '只要你的摄像头支持 RTSP 局域网推流（小米、萤石、海康、TP-Link';
  domPost.truncated = true;
  domPost.finalizeTokens();

  const gqlPost = new FeedModels.PostData();
  gqlPost.id = '1999999999999999001';
  gqlPost.body = '只要你的摄像头支持 RTSP 局域网推流（小米、萤石、海康、TP-Link 均可），直接接入本地 Frigate 即可实现全本地 AI 识别。';
  gqlPost.truncated = false;
  gqlPost.finalizeTokens();

  const merged = FeedModels.mergeFeedLists([domPost], [gqlPost], false);
  assert.equal(merged.length, 1);
  assert.equal(merged[0].truncated, false);
  assert.equal(merged[0].body, gqlPost.body);
  assert.ok(merged[0].rev > domPost.rev);
});

test('HomeTimeline resilience: parses empty promotedMetadata, novel entryTypes, extraneous tweet sub-object, and nested containers', () => {
  const t1 = makeTweet('2001000000000000001', 'alice', 'Organic with empty promotedMetadata');
  const t2 = makeTweet('2001000000000000002', 'bob', 'Novel entryType item');
  const t3 = makeTweet('2001000000000000003', 'carol', 'Tweet with extra tweet metadata field');
  t3.tweet = { metadataOnly: true };
  const t4 = makeTweet('2001000000000000004', 'dave', 'Wrapped in custom container');
  const ad = makeTweet('2001000000000000099', 'sponsor', 'Actual ad');

  const payload = {
    data: {
      home: {
        home_timeline_urt: {
          instructions: [{
            type: 'TimelineAddEntries',
            entries: [
              {
                entryId: 'tweet-2001000000000000001',
                content: {
                  entryType: 'TimelineTimelineItem',
                  itemContent: {
                    itemType: 'TimelineTweet',
                    promotedMetadata: {},
                    tweet_results: { result: t1 }
                  }
                }
              },
              {
                entryId: 'tweet-2001000000000000002',
                content: {
                  entryType: 'TimelineRichItemV2',
                  itemContent: {
                    tweet_results: { result: t2 }
                  }
                }
              },
              {
                entryId: 'tweet-2001000000000000003',
                content: {
                  entryType: 'TimelineTimelineItem',
                  itemContent: {
                    tweet_results: { result: t3 }
                  }
                }
              },
              {
                entryId: 'tweet-2001000000000000004',
                content: {
                  entryType: 'TimelineCustomCard',
                  payload: {
                    nested: {
                      tweet_results: { result: t4 }
                    }
                  }
                }
              },
              {
                entryId: 'tweet-2001000000000000099',
                content: {
                  entryType: 'TimelineTimelineItem',
                  itemContent: {
                    promotedMetadata: { impressionId: 'ad-123' },
                    tweet_results: { result: ad }
                  }
                }
              }
            ]
          }]
        }
      }
    }
  };

  const batch = GraphQLNormalizer.parseTimelineGraphQL('HomeTimeline', JSON.stringify(payload));
  assert.ok(batch);
  assert.deepEqual(Array.from(batch.posts, (p) => p.id), [
    '2001000000000000001',
    '2001000000000000002',
    '2001000000000000003',
    '2001000000000000004'
  ]);
});

test('Migrated media & entities: recovers photos/videos/t.co-stripping from unknown sub-objects and unified_card', () => {
  const migratedPhotoTweet = {
    __typename: 'Tweet',
    rest_id: '2002000000000000001',
    core: {
      user_results: {
        result: {
          core: { screen_name: 'jack', name: 'Jack' },
          avatar: { image_url: 'https://pbs.twimg.com/profile_images/1/jack_normal.jpg' }
        }
      }
    },
    tweet_content: {
      full_text: 'Tune in: https://t.co/link1 https://t.co/pic1',
      entities: {
        urls: [{ url: 'https://t.co/link1', expanded_url: 'https://example.com/live', display_url: 'example.com/live', indices: [9, 27] }]
      },
      media_entities: [{
        url: 'https://t.co/pic1',
        media_info: {
          __typename: 'ApiImage',
          original_img_url: 'https://pbs.twimg.com/media/migrated_pic1.jpg',
          original_img_width: 1600,
          original_img_height: 900
        }
      }]
    },
    legacy: { favorite_count: 10 }
  };

  const p1 = GraphQLNormalizer.parseTweetResult(migratedPhotoTweet);
  assert.ok(p1);
  assert.equal(p1.body, 'Tune in: example.com/live');
  assert.equal(p1.photos.length, 1);
  assert.equal(p1.photos[0], 'https://pbs.twimg.com/media/migrated_pic1.jpg');

  const unifiedCardVideoTweet = {
    __typename: 'Tweet',
    rest_id: '2002000000000000002',
    core: {
      user_results: {
        result: {
          core: { screen_name: 'viduser', name: 'VidUser' }
        }
      }
    },
    legacy: { full_text: 'Watch this video' },
    card: {
      legacy: {
        binding_values: [{
          key: 'unified_card',
          value: {
            string_value: JSON.stringify({
              media_entities: {
                '999': {
                  type: 'video',
                  media_url_https: 'https://pbs.twimg.com/ext_tw_video_thumb/999/pu/img/poster.jpg',
                  video_info: {
                    aspect_ratio: [16, 9],
                    duration_millis: 15000,
                    variants: [{ content_type: 'application/x-mpegURL', url: 'https://video.twimg.com/ext_tw_video/999/pu/pl/master.m3u8' }]
                  }
                }
              }
            })
          }
        }]
      }
    }
  };

  const p2 = GraphQLNormalizer.parseTweetResult(unifiedCardVideoTweet);
  assert.ok(p2);
  assert.equal(p2.video, true);
  assert.equal(p2.videoPoster, 'https://pbs.twimg.com/ext_tw_video_thumb/999/pu/img/poster.jpg');
  assert.equal(p2.videoSources[0], 'https://video.twimg.com/ext_tw_video/999/pu/pl/master.m3u8');
  assert.equal(p2.videoDuration, '0:15');
});

test('2026 X V2 Tweet schema: parses media_entities2, counts, details, perspective, quoted_tweet_results, and ignores empty wrappers', () => {
  const quotedV2 = {
    __typename: 'Tweet',
    rest_id: '2130900000000000001',
    core: {
      user_results: {
        result: {
          is_blue_verified: true,
          core: { screen_name: 'qauthor', name: 'Quoted Author' },
          avatar: { image_url: 'https://pbs.twimg.com/profile_images/2/q_normal.jpg' }
        }
      }
    },
    counts: { reply_count: 4, retweet_count: 2, quote_count: 1, favorite_count: 88, bookmark_count: 5 },
    details: {
      full_text: 'Quoted V2 video https://t.co/qvid',
      display_text_range: [0, 15],
      created_at_ms: 1796900000000
    },
    media_entities2: [{
      url: 'https://t.co/qvid',
      media_results: {
        result: {
          media_info: {
            __typename: 'ApiVideo',
            aspect_ratio: { numerator: 16, denominator: 9 },
            duration_millis: 42000,
            preview_image: { original_img_url: 'https://pbs.twimg.com/amplify_video_thumb/21309/img/poster.jpg' },
            variants: [
              { bit_rate: 832000, content_type: 'video/mp4', url: 'https://video.twimg.com/amplify_video/21309/vid/720.mp4' },
              { content_type: 'application/x-mpegURL', url: 'https://video.twimg.com/amplify_video/21309/pl/master.m3u8' },
              { bit_rate: 2176000, content_type: 'video/mp4', url: 'https://video.twimg.com/amplify_video/21309/vid/1080.mp4' }
            ]
          }
        }
      }
    }],
    legacy: { conversation_id_str: '2130900000000000001', entities: {}, lang: 'en' }
  };

  // Outer V2 tweet quoting quotedV2 (no own media; must NOT steal quoted media; must handle empty retweeted_tweet_results: {})
  const outerQuoteV2 = {
    __typename: 'Tweet',
    rest_id: '2130943120573624450',
    core: {
      user_results: {
        result: {
          core: { screen_name: 'Rainandust', name: '寻辰沐雨' },
          avatar: { image_url: 'https://pbs.twimg.com/profile_images/1/r_normal.jpg' }
        }
      }
    },
    counts: { reply_count: 19, retweet_count: 12, quote_count: 3, favorite_count: 256, bookmark_count: 41 },
    details: {
      full_text: 'AI 的浪潮终究会干掉所有不顺应时代的行业 https://t.co/s01VPBsW4t',
      display_text_range: [0, 22],
      created_at_ms: 1796910000000
    },
    perspective: { favorited: true, retweeted: false, bookmarked: true },
    views: { count: '112000' },
    media_entities2: [],
    retweeted_tweet_results: {},
    quoted_tweet_results: { result: quotedV2 },
    legacy: {
      conversation_id_str: '2130943120573624450',
      entities: {},
      lang: 'zh',
      quoted_status_permalink: { url: 'https://t.co/s01VPBsW4t' }
    }
  };

  const pOuter = GraphQLNormalizer.parseTweetResult(outerQuoteV2);
  assert.ok(pOuter, 'Empty retweeted_tweet_results {} must not drop tweet');
  assert.equal(pOuter.body, 'AI 的浪潮终究会干掉所有不顺应时代的行业');
  assert.equal(pOuter.photos.length, 0, 'Outer tweet must not steal quoted media');
  assert.equal(pOuter.video, false, 'Outer tweet must not steal quoted video');
  assert.equal(pOuter.replies, '19');
  assert.equal(pOuter.reposts, '15');
  assert.equal(pOuter.likes, '256');
  assert.equal(pOuter.bookmarks, '41');
  assert.equal(pOuter.views, '112K');
  assert.equal(pOuter.liked, true);
  assert.equal(pOuter.reposted, false);
  assert.equal(pOuter.bookmarked, true);
  assert.equal(pOuter.createdAtMs, 1796910000000);
  assert.equal(pOuter.quote, true);
  assert.ok(pOuter.quotedPost);
  assert.equal(pOuter.quotedPost.id, '2130900000000000001');
  assert.equal(pOuter.quotedPost.body, 'Quoted V2 video');
  assert.equal(pOuter.quotedPost.video, true);
  assert.equal(pOuter.quotedPost.videoPoster, 'https://pbs.twimg.com/amplify_video_thumb/21309/img/poster.jpg');
  assert.equal(pOuter.quotedPost.videoDuration, '0:42');
  assert.deepEqual(Array.from(pOuter.quotedPost.videoSources), [
    'https://video.twimg.com/amplify_video/21309/pl/master.m3u8',
    'https://video.twimg.com/amplify_video/21309/vid/1080.mp4',
    'https://video.twimg.com/amplify_video/21309/vid/720.mp4'
  ]);

  // Multi-photo V2 tweet where legacy.entities.media only has a 1-item stub — media_entities2 MUST win!
  const multiPhotoV2 = {
    __typename: 'Tweet',
    rest_id: '2130718904553197876',
    core: {
      user_results: {
        result: {
          core: { screen_name: 'photog', name: 'Photog' }
        }
      }
    },
    counts: { reply_count: 2, retweet_count: 1, favorite_count: 30 },
    details: {
      full_text: 'Two photos https://t.co/p2',
      created_at_ms: 1796915000000
    },
    media_entities2: [
      {
        url: 'https://t.co/p2',
        media_results: {
          result: {
            media_info: {
              __typename: 'ApiImage',
              original_img_url: 'https://pbs.twimg.com/media/v2_photo_1.jpg',
              original_img_width: 1200,
              original_img_height: 800
            }
          }
        }
      },
      {
        url: 'https://t.co/p2',
        media_results: {
          result: {
            media_info: {
              __typename: 'ApiImage',
              original_img_url: 'https://pbs.twimg.com/media/v2_photo_2.jpg',
              original_img_width: 1200,
              original_img_height: 1600
            }
          }
        }
      }
    ],
    legacy: {
      entities: {
        media: [{ type: 'photo', url: 'https://t.co/p2', media_url_https: 'https://pbs.twimg.com/media/v2_photo_1.jpg' }]
      }
    }
  };
  const pPhotos = GraphQLNormalizer.parseTweetResult(multiPhotoV2);
  assert.ok(pPhotos);
  assert.equal(pPhotos.body, 'Two photos');
  assert.deepEqual(Array.from(pPhotos.photos), [
    'https://pbs.twimg.com/media/v2_photo_1.jpg',
    'https://pbs.twimg.com/media/v2_photo_2.jpg'
  ]);
  assert.equal(pPhotos.photoRatios.length, 2);
  assert.ok(Math.abs(pPhotos.photoRatios[0] - 1.5) < 0.01);
  assert.ok(Math.abs(pPhotos.photoRatios[1] - 0.75) < 0.01);
});

test('2026 X V2 TweetDetail, TweetResultByRestId, V2 repost unwrapping, card image & IncrementalDataSource versionKeyOf', () => {
  // 1. V2 TweetResultByRestId
  const byRestPayload = {
    data: {
      tweetResult: {
        result: {
          __typename: 'Tweet',
          rest_id: '2130718475505316169',
          core: {
            user_results: {
              result: {
                core: { screen_name: 'LingPyktel', name: 'Ling Pyktel, PhD , MD' },
                avatar: { image_url: 'https://pbs.twimg.com/profile_images/10/lp_normal.jpg' }
              }
            }
          },
          counts: { reply_count: 257, retweet_count: 98, favorite_count: 868 },
          details: { full_text: 'Statement body', created_at_ms: 1796900000000 },
          views: { count: '276000' },
          legacy: { conversation_id_str: '2130718475505316169', lang: 'zh' }
        }
      }
    }
  };
  const focalOnly = GraphQLNormalizer.parseTweetByRestIdGraphQL(JSON.stringify(byRestPayload));
  assert.ok(focalOnly);
  assert.equal(focalOnly.id, '2130718475505316169');
  assert.equal(focalOnly.likes, '868');
  assert.equal(focalOnly.views, '276K');

  // 2. V2 TweetDetail with reply_to_results + item.content + V2 details/counts
  const detailPayload = {
    data: {
      threaded_conversation_with_injections_v2: {
        instructions: [{
          type: 'TimelineAddEntries',
          entries: [
            {
              entryId: 'tweet-2130718475505316169',
              content: {
                entryType: 'TimelineTimelineItem',
                itemContent: { tweet_results: { result: byRestPayload.data.tweetResult.result } }
              }
            },
            {
              entryId: 'conversationthread-9001',
              content: {
                entryType: 'TimelineTimelineModule',
                items: [
                  {
                    entryId: 'conversationthread-9001-tweet-9001',
                    item: {
                      content: {
                        tweet_results: {
                          result: {
                            __typename: 'Tweet',
                            rest_id: '9001',
                            core: {
                              user_results: {
                                result: {
                                  core: { screen_name: 'AllenXCornerman', name: 'Allen' },
                                  avatar: { image_url: 'https://pbs.twimg.com/profile_images/11/a_normal.jpg' }
                                }
                              }
                            },
                            reply_to_results: { rest_id: '2130718475505316169' },
                            counts: { reply_count: 1, favorite_count: 12 },
                            details: { full_text: 'First reply body', created_at_ms: 1796901000000 },
                            legacy: { conversation_id_str: '2130718475505316169', lang: 'en' }
                          }
                        }
                      }
                    }
                  },
                  {
                    entryId: 'conversationthread-9001-tweet-9002',
                    item: {
                      content: {
                        tweet_results: {
                          result: {
                            __typename: 'Tweet',
                            rest_id: '9002',
                            core: {
                              user_results: {
                                result: {
                                  core: { screen_name: 'LingPyktel', name: 'Ling Pyktel, PhD , MD' },
                                  avatar: { image_url: 'https://pbs.twimg.com/profile_images/10/lp_normal.jpg' }
                                }
                              }
                            },
                            reply_to_results: { rest_id: '9001' },
                            counts: { favorite_count: 5 },
                            details: { full_text: 'Nested author reply', created_at_ms: 1796902000000 },
                            legacy: { conversation_id_str: '2130718475505316169', lang: 'en' }
                          }
                        }
                      }
                    }
                  }
                ]
              }
            }
          ]
        }]
      }
    }
  };
  const thread = GraphQLNormalizer.parseTweetDetailGraphQL('2130718475505316169', JSON.stringify(detailPayload));
  assert.ok(thread);
  assert.equal(thread.focal.id, '2130718475505316169');
  assert.equal(thread.roots.length, 1);
  assert.equal(thread.roots[0].post.id, '9001');
  assert.equal(thread.roots[0].post.name, 'Allen');
  assert.equal(thread.roots[0].post.body, 'First reply body');
  assert.equal(thread.roots[0].children.length, 1);
  assert.equal(thread.roots[0].children[0].post.id, '9002');
  assert.equal(thread.roots[0].children[0].post.replyToId, '9001');

  // 3. V2 Retweet unwrapping via reposted_tweet_results + card image_value + card_url stripping
  const v2Repost = {
    __typename: 'Tweet',
    rest_id: '2131000000000000001',
    core: {
      user_results: { result: { core: { screen_name: 'reposter', name: 'Reposter' } } }
    },
    details: { full_text: 'RT @orig: Original card tweet https://t.co/card1' },
    reposted_tweet_results: {
      result: {
        __typename: 'Tweet',
        rest_id: '2131000000000000002',
        core: {
          user_results: { result: { core: { screen_name: 'orig', name: 'Original Author' } } }
        },
        counts: { favorite_count: 169 },
        details: { full_text: 'Original card tweet https://t.co/card1', created_at_ms: 1796905000000 },
        card: {
          legacy: {
            binding_values: [
              { key: 'title', value: { string_value: 'RPKI Status Dashboard' } },
              { key: 'domain', value: { string_value: 'rpki.example.org' } },
              { key: 'card_url', value: { string_value: 'https://t.co/card1' } },
              {
                key: 'summary_photo_image_original',
                value: { image_value: { url: 'https://pbs.twimg.com/card_img/12345/card.jpg', width: 1200, height: 630 } }
              }
            ]
          }
        },
        legacy: { entities: {} }
      }
    },
    legacy: {}
  };
  const pRt = GraphQLNormalizer.parseTweetResult(v2Repost);
  assert.ok(pRt);
  assert.equal(pRt.id, '2131000000000000002');
  assert.equal(pRt.context, 'Reposter 转帖');
  assert.equal(pRt.likes, '169');
  assert.equal(pRt.photos.length, 1);
  assert.equal(pRt.photos[0], 'https://pbs.twimg.com/card_img/12345/card.jpg');
  assert.ok(!pRt.body.includes('t.co/card1'), 'Redundant trailing card_url t.co stripped');
  assert.ok(pRt.body.includes('RPKI Status Dashboard (rpki.example.org)'));

  // 4. IncrementalDataSource with versionKeyOf suppresses duplicate-key CHANGE ops
  const DataSourceMod = loadEtsModule('entry/src/main/ets/core/IncrementalDataSource.ets');
  const ds = new DataSourceMod.IncrementalDataSource((x) => x.id, (x) => x.id + ':' + x.rev);
  const opsLog = [];
  ds.registerDataChangeListener({ onDatasetChange: (ops) => opsLog.push(ops) });
  ds.update([{ id: '1', rev: 0 }, { id: '2', rev: 0 }]);
  opsLog.length = 0;
  // Clone existing items with same rev + append item 3 -> MUST emit ONLY ADD, zero CHANGE!
  ds.update([{ id: '1', rev: 0 }, { id: '2', rev: 0 }, { id: '3', rev: 0 }]);
  assert.equal(opsLog.length, 1);
  assert.equal(opsLog[0].length, 1);
  assert.equal(opsLog[0][0].type, 'add');
  assert.equal(opsLog[0][0].index, 2);
});

test('VPS Bridge proxied video URLs are classified, ranked, and paired accurately by VideoQuality', () => {
  const VideoQuality = loadEtsModule('entry/src/main/ets/web/VideoQuality.ets');
  const wrap = (u) => 'https://relay.example.com/api/v1/media/proxy?url=' + encodeURIComponent(u) + '&token=qwb_1234567890abcdef';
  const m3u8 = wrap('https://video.twimg.com/amplify_video/2131626460477796352/pl/cO3xcfyApJue00c2.m3u8?tag=29&v=2cb');
  const mp4_1080 = wrap('https://video.twimg.com/amplify_video/2131626460477796352/vid/avc1/1920x1080/hi.mp4?tag=29');
  const mp4_720 = wrap('https://video.twimg.com/amplify_video/2131626460477796352/vid/avc1/1280x720/mid.mp4?tag=29');
  const mp4_360 = wrap('https://video.twimg.com/amplify_video/2131626460477796352/vid/avc1/640x360/lo.mp4?tag=29');
  const aud = wrap('https://video.twimg.com/amplify_video/2131626460477796352/pl/mp4a/64000/aud.m3u8');
  const standalone = wrap('https://video.twimg.com/amplify_video/2131626460477796352/pl/avc1/1280x720/vid.m3u8');

  assert.equal(VideoQuality.isAudioVideoSource(aud), true);
  assert.equal(VideoQuality.isAudioVideoSource(mp4_720), false);
  assert.equal(VideoQuality.isStandaloneVideoPlaylist(standalone), true);
  assert.equal(VideoQuality.isStandaloneVideoPlaylist(m3u8), false);
  assert.equal(VideoQuality.matchingHlsAudio(standalone, [standalone, aud]), aud);

  const autoOrder = VideoQuality.videoSourceOrder([m3u8, mp4_1080, mp4_720, mp4_360, aud], '', '');
  assert.equal(autoOrder.length, 4);
  assert.equal(autoOrder[0], mp4_720);
  assert.equal(autoOrder[1], mp4_360);
  assert.equal(autoOrder[2], mp4_1080);
  assert.equal(autoOrder[3], m3u8);
  assert.ok(!autoOrder.includes(aud));

  const p1080Order = VideoQuality.videoSourceOrder([m3u8, mp4_1080, mp4_720, mp4_360], '', 'p1080');
  assert.equal(p1080Order[0], mp4_1080);
});
