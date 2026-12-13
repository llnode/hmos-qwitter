const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { test } = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const { stripTypeScriptTypes } = require('node:module');

function loadEtsModule(relPath, deps = {}) {
  const src = readFileSync(join(__dirname, '..', relPath), 'utf8');
  let js = stripTypeScriptTypes(src, { mode: 'transform' });
  js = js
    .replace(/import\s+\{([^}]+)\}\s+from\s+['"]([^'"]+)['"];?/g, (_m, names, spec) => {
      return `const {${names}} = __require(${JSON.stringify(spec)});`;
    })
    .replace(/export\s+type\s+[^;]+;/g, '')
    .replace(/export\s+interface\s+\w+\s*\{[\s\S]*?\}/g, '')
    .replace(/export\s+const\s+(\w+)/g, 'const $1')
    .replace(/export\s+function\s+(\w+)/g, 'function $1')
    .replace(/export\s+class\s+(\w+)/g, 'class $1');
  const exportNames = Array.from(new Set(Array.from(src.matchAll(/export\s+(?:class|function|const)\s+(\w+)/g), (m) => m[1])));
  js += '\n' + exportNames.map((n) => `exports.${n} = ${n};`).join('\n');
  const exports = {};
  const ctx = {
    exports,
    __require: (spec) => {
      if (deps[spec]) return deps[spec];
      throw new Error('Unmocked import: ' + spec);
    },
    Date, Math, Number, String, Array, Object, Set, Map, JSON, RegExp, console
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
const NotificationsNormalizer = loadEtsModule('entry/src/main/ets/core/NotificationsNormalizer.ets', {
  './FeedModels': FeedModels,
  './GraphQLNormalizer': GraphQLNormalizer,
  './TextTokenizer': TextTokenizer
});
const DirectMessageNormalizer = loadEtsModule('entry/src/main/ets/core/DirectMessageNormalizer.ets');

test('Notifications REST v2 parses full list of grouped likes, follows, and reply tweets with avatars & target paths', () => {
  const payload = {
    globalObjects: {
      users: {
        '10': { id_str: '10', name: 'Alice', screen_name: 'alice', profile_image_url_https: 'https://pbs.twimg.com/profile_images/10/a_normal.jpg' },
        '11': { id_str: '11', name: 'Bob', screen_name: 'bob', profile_image_url_https: 'https://pbs.twimg.com/profile_images/11/b_normal.jpg' }
      },
      tweets: {
        '9001': { id_str: '9001', user_id_str: '10', full_text: 'My original post', created_at: 'Sat Dec 05 11:00:00 +0000 2026' },
        '9002': { id_str: '9002', user_id_str: '11', full_text: 'Great point!', in_reply_to_status_id_str: '9001', in_reply_to_screen_name: 'alice', created_at: 'Sat Dec 05 11:30:00 +0000 2026' }
      },
      notifications: {
        'n1': {
          id: 'n1',
          timestampMs: '1764936000000',
          icon: { id: 'heart_icon' },
          message: { text: 'Alice 和 Bob 喜欢了你的帖子' },
          template: {
            aggregateUserActionsV1: {
              fromUsers: [{ user: { id: '10' } }, { user: { id: '11' } }],
              targetObjects: [{ tweet: { id: '9001' } }]
            }
          }
        },
        'n2': {
          id: 'n2',
          timestampMs: '1764935000000',
          icon: { id: 'person_icon' },
          message: { text: 'Bob 关注了你' },
          template: {
            aggregateUserActionsV1: {
              fromUsers: [{ user: { id: '11' } }],
              targetObjects: []
            }
          }
        }
      }
    },
    timeline: {
      instructions: [
        { markEntriesUnreadGreaterThanSortIndex: { sortIndex: '200' } },
        {
          addEntries: {
            entries: [
              { sortIndex: '300', content: { item: { content: { notification: { id: 'n1' } } } } },
              { sortIndex: '250', content: { item: { content: { tweet: { id: '9002' } } } } },
              { sortIndex: '150', content: { item: { content: { notification: { id: 'n2' } } } } },
              { sortIndex: '0', content: { operation: { cursor: { cursorType: 'Bottom', value: 'CUR_BOT' } } } }
            ]
          }
        }
      ]
    }
  };

  const batch = NotificationsNormalizer.parseNotificationsV2Rest('/notifications', JSON.stringify(payload));
  assert.ok(batch);
  assert.equal(batch.items.length, 3);
  assert.equal(batch.bottomCursor, 'CUR_BOT');

  assert.equal(batch.items[0].kind, 'like');
  assert.equal(batch.items[0].actorAvatars.length, 2);
  assert.equal(batch.items[0].targetPath, '/alice/status/9001');
  assert.equal(batch.items[0].body, 'My original post');
  assert.equal(batch.items[0].unread, true);

  assert.equal(batch.items[1].kind, 'reply');
  assert.equal(batch.items[1].targetPath, '/bob/status/9002');
  assert.equal(batch.items[1].body, 'Great point!');

  assert.equal(batch.items[2].kind, 'follow');
  assert.equal(batch.items[2].targetPath, '/bob');
  assert.equal(batch.items[2].unread, false);
});

test('Notifications GraphQL NotificationsTimeline parses both structured notifications and mention tweets', () => {
  const payload = {
    data: {
      viewer_v2: {
        user_results: {
          result: {
            notification_timeline: {
              timeline: {
                instructions: [{
                  type: 'TimelineAddEntries',
                  entries: [
                    {
                      entryId: 'notification-1',
                      content: {
                        entryType: 'TimelineTimelineItem',
                        itemContent: {
                          itemType: 'TimelineNotification',
                          id: 'notif-1',
                          notification_icon: 'retweet_icon',
                          timestamp_ms: '1764936000000',
                          rich_message: { text: 'Carol 转帖了你的帖子' },
                          template: {
                            from_users: [{
                              user_results: {
                                result: {
                                  core: { screen_name: 'carol', name: 'Carol' },
                                  avatar: { image_url: 'https://pbs.twimg.com/profile_images/20/c_normal.jpg' }
                                }
                              }
                            }],
                            target_objects: [{
                              tweet_results: {
                                result: {
                                  __typename: 'Tweet',
                                  rest_id: '888',
                                  core: { user_results: { result: { core: { screen_name: 'me', name: 'Me' } } } },
                                  legacy: { id_str: '888', full_text: 'Hello world' }
                                }
                              }
                            }]
                          }
                        }
                      }
                    }
                  ]
                }]
              }
            }
          }
        }
      }
    }
  };

  const batch = NotificationsNormalizer.parseNotificationsGraphQL('/notifications', JSON.stringify(payload));
  assert.ok(batch);
  assert.equal(batch.items.length, 1);
  assert.equal(batch.items[0].kind, 'repost');
  assert.equal(batch.items[0].targetPath, '/me/status/888');
  assert.equal(batch.items[0].actorAvatars[0], 'https://pbs.twimg.com/profile_images/20/c_bigger.jpg');
});

test('DirectMessageNormalizer parses full multi-conversation inbox_initial_state without 2-item truncation', () => {
  const conversations = {};
  const users = { '1': { id_str: '1', name: 'Me', screen_name: 'me', profile_image_url_https: 'https://pbs.twimg.com/profile_images/1/me_normal.jpg' } };
  const entries = [];
  for (let i = 2; i <= 16; i++) {
    const uid = String(i);
    const cid = `1-${uid}`;
    users[uid] = {
      id_str: uid,
      name: `Friend ${i}`,
      screen_name: `friend_${i}`,
      profile_image_url_https: `https://pbs.twimg.com/profile_images/${uid}/p_normal.jpg`
    };
    conversations[cid] = {
      conversation_id: cid,
      type: 'ONE_TO_ONE',
      sort_timestamp: String(1764930000000 + i * 1000),
      sort_event_id: String(500 + i),
      last_read_event_id: i === 16 ? '400' : String(500 + i),
      participants: [{ user_id: '1' }, { user_id: uid }]
    };
    entries.push({
      message: {
        id: String(500 + i),
        time: String(1764930000000 + i * 1000),
        conversation_id: cid,
        sender_id: uid,
        message_data: { text: `Message from friend ${i}` }
      }
    });
  }

  const parsed = DirectMessageNormalizer.parseDmRestPayload(JSON.stringify({
    inbox_initial_state: { cursor: 'DM_NEXT', conversations, users, entries }
  }), '1', 'me');

  assert.ok(parsed);
  assert.equal(parsed.conversations.length, 15, 'All 15 conversations extracted');
  assert.equal(parsed.conversations[0].title, 'Friend 16', 'Newest conversation sorted first');
  assert.equal(parsed.conversations[0].unread, true);
  assert.equal(parsed.conversations[0].snippet, 'Message from friend 16');
  assert.equal(parsed.conversations[14].title, 'Friend 2');
  assert.equal(parsed.messagesByConversation.get('1-16').length, 1);
  assert.equal(parsed.messagesByConversation.get('1-16')[0].outgoing, false);
});

test('Audit P1: mergeDmConversations lets incoming unread=false and newer snippet win without mutating inputs', () => {
  const existing = new DirectMessageNormalizer.DmConversation();
  existing.id = '1-2';
  existing.title = 'Alice';
  existing.snippet = 'Old unread message';
  existing.unread = true;
  existing.sortTimestampMs = 1000;

  const incoming = new DirectMessageNormalizer.DmConversation();
  incoming.id = '1-2';
  incoming.title = 'Alice';
  incoming.snippet = 'Read latest reply';
  incoming.unread = false;
  incoming.sortTimestampMs = 2000;

  const merged = DirectMessageNormalizer.mergeDmConversations([existing], [incoming]);
  assert.equal(merged.length, 1);
  assert.equal(merged[0].unread, false);
  assert.equal(merged[0].snippet, 'Read latest reply');
  assert.equal(merged[0].sortTimestampMs, 2000);
  assert.equal(existing.unread, true, 'Original object not mutated in place');
});

test('Audit P1: Notifications REST v2 compares different-length numeric sortIndex accurately and decodes HTML entities', () => {
  const payload = {
    globalObjects: {
      users: { '10': { id_str: '10', name: 'Alice', screen_name: 'alice' } },
      tweets: {
        '9001': { id_str: '9001', user_id_str: '10', full_text: 'Tom &amp; Jerry &gt; All https://t.co/pic', entities: { media: [{ url: 'https://t.co/pic', media_url_https: 'https://pbs.twimg.com/media/abc.jpg' }] } }
      },
      notifications: {
        'n1000': {
          id: 'n1000',
          timestampMs: '1764936000000',
          icon: { id: 'heart_icon' },
          message: { text: 'Alice liked' },
          template: { aggregateUserActionsV1: { fromUsers: [{ user: { id: '10' } }], targetObjects: [{ tweet: { id: '9001' } }] } }
        }
      }
    },
    timeline: {
      instructions: [
        { markEntriesUnreadGreaterThanSortIndex: { sortIndex: '999' } },
        {
          addEntries: {
            entries: [
              { sortIndex: '1000', content: { item: { content: { notification: { id: 'n1000' } } } } }
            ]
          }
        }
      ]
    }
  };
  const batch = NotificationsNormalizer.parseNotificationsV2Rest('/notifications', JSON.stringify(payload));
  assert.ok(batch);
  assert.equal(batch.items.length, 1);
  assert.equal(batch.items[0].unread, true, '1000 > 999 numerically even though "1000" < "999" lexicographically');
  assert.equal(batch.items[0].body, 'Tom & Jerry > All', 'HTML entities decoded and media t.co stripped');
});

test('Round-2 regressions: DM senderId/senderHandle survive merge & Notifications refresh updates duplicates', () => {
  const m1 = new DirectMessageNormalizer.DmMessage();
  m1.id = '501';
  m1.conversationId = '1-2';
  m1.senderId = '10';
  m1.senderHandle = 'alice';
  m1.senderName = 'Alice';
  m1.text = 'Hello';
  m1.timestampMs = 1000;

  const mergedDm = DirectMessageNormalizer.mergeDmMessages([], [m1]);
  assert.equal(mergedDm.length, 1);
  assert.equal(mergedDm[0].senderId, '10');
  assert.equal(mergedDm[0].senderHandle, 'alice');

  const oldNotif = new NotificationsNormalizer.NotificationItem();
  oldNotif.id = 'n:1';
  oldNotif.headline = 'Alice liked';
  oldNotif.unread = true;

  const freshNotif = new NotificationsNormalizer.NotificationItem();
  freshNotif.id = 'n:1';
  freshNotif.headline = 'Alice and 2 others liked';
  freshNotif.unread = false;

  const mergedNotif = NotificationsNormalizer.mergeNotificationLists([oldNotif], [freshNotif], false);
  assert.equal(mergedNotif.length, 1);
  assert.equal(mergedNotif[0].unread, false);
  assert.equal(mergedNotif[0].headline, 'Alice and 2 others liked');

  const nonTimeline = NotificationsNormalizer.parseNotificationsGraphQL('/notifications', JSON.stringify({ data: { unread_count: 3 } }));
  assert.equal(nonTimeline, null, 'Non-timeline notification queries must return null');
});

test('Notifications GraphQL parses plural notifications_timeline, TimelineTimelineModule items, and aggregate_user_actions_v1', () => {
  const payload = {
    data: {
      viewer_v2: {
        user_results: {
          result: {
            notifications_timeline: {
              timeline: {
                instructions: [
                  {
                    type: 'TimelineAddEntries',
                    entries: [
                      {
                        entryId: 'module-1',
                        content: {
                          entryType: 'TimelineTimelineModule',
                          items: [
                            {
                              item: {
                                itemContent: {
                                  __typename: 'TimelineNotification',
                                  id: 'notif-mod-1',
                                  notification_icon: 'heart_icon',
                                  rich_message: { text: 'Alice liked your post' },
                                  timestamp_ms: '1764936000000',
                                  template: {
                                    aggregate_user_actions_v1: {
                                      from_users: [
                                        {
                                          user_results: {
                                            result: {
                                              core: { name: 'Alice', screen_name: 'alice' },
                                              avatar: { image_url: 'https://pbs.twimg.com/profile_images/1/a_normal.jpg' }
                                            }
                                          }
                                        }
                                      ]
                                    }
                                  }
                                }
                              }
                            }
                          ]
                        }
                      }
                    ]
                  }
                ]
              }
            }
          }
        }
      }
    }
  };
  const batch = NotificationsNormalizer.parseNotificationsGraphQL('/notifications', JSON.stringify(payload));
  assert.ok(batch);
  assert.equal(batch.items.length, 1);
  assert.equal(batch.items[0].id, 'n:notif-mod-1');
  assert.equal(batch.items[0].kind, 'like');
  assert.equal(batch.items[0].actorHandle, 'alice');
  assert.equal(batch.items[0].actorAvatars[0], 'https://pbs.twimg.com/profile_images/1/a_bigger.jpg');
});

test('XChat users GraphQL extracts avatars/handles & mergeDmMessages prepends older virtualized slices chronologically', () => {
  const xchatUsersPayload = {
    data: {
      users_by_ids: [
        {
          result: {
            __typename: 'User',
            rest_id: '141659609',
            core: { name: 'Me', screen_name: 'me_user' },
            avatar: { image_url: 'https://pbs.twimg.com/profile_images/141659609/me_normal.jpg' }
          }
        },
        {
          result: {
            __typename: 'User',
            rest_id: '1233394116',
            core: { name: 'Peer Friend', screen_name: 'peer_friend' },
            avatar: { image_url: 'https://pbs.twimg.com/profile_images/1233394116/peer_normal.jpg' }
          }
        }
      ]
    }
  };
  const users = DirectMessageNormalizer.parseXChatUsersGraphQL(JSON.stringify(xchatUsersPayload));
  assert.equal(users.length, 2);
  const peer = users.find((u) => u.id === '1233394116');
  assert.ok(peer);
  assert.equal(peer.handle, 'peer_friend');
  assert.equal(peer.name, 'Peer Friend');
  assert.equal(peer.avatar, 'https://pbs.twimg.com/profile_images/1233394116/peer_bigger.jpg');

  assert.deepEqual(Array.from(DirectMessageNormalizer.extractParticipantUserIds('141659609-1233394116')), ['141659609', '1233394116']);
  assert.deepEqual(Array.from(DirectMessageNormalizer.extractParticipantUserIds('c:141659609:1233394116')), ['141659609', '1233394116']);

  // Virtualized DOM scroll-up: existing has newest 3 [m3, m4, m5], scrolling up reads older [m1, m2, m3]
  const mkDomMsg = (id, text) => {
    const m = new DirectMessageNormalizer.DmMessage();
    m.id = id;
    m.conversationId = '141659609-1233394116';
    m.text = text;
    return m;
  };
  const existing = [mkDomMsg('m:3', 'msg 3'), mkDomMsg('m:4', 'msg 4'), mkDomMsg('m:5', 'msg 5')];
  const olderSlice = [mkDomMsg('m:1', 'msg 1'), mkDomMsg('m:2', 'msg 2'), mkDomMsg('m:3', 'msg 3')];
  const mergedAuto = DirectMessageNormalizer.mergeDmMessages(existing, olderSlice, false);
  assert.deepEqual(Array.from(mergedAuto, (m) => m.id), ['m:1', 'm:2', 'm:3', 'm:4', 'm:5'],
    'Overlap-anchored older DOM slice prepends in exact chronological order');
  const mergedExplicit = DirectMessageNormalizer.mergeDmMessages(existing, [mkDomMsg('m:0', 'msg 0')], true);
  assert.deepEqual(Array.from(mergedExplicit, (m) => m.id), ['m:0', 'm:3', 'm:4', 'm:5'],
    'Explicit prepend puts non-overlapping older messages before existing');
});

test('DirectMessageNormalizer parses official reactions, reaction_create/delete, stickers, GIFs, link cards, quoted replies & jumbo emojis', () => {
  const payload = {
    inbox_initial_state: {
      conversations: {
        '1-2': {
          conversation_id: '1-2',
          type: 'ONE_TO_ONE',
          sort_timestamp: '1764936050000',
          participants: [{ user_id: '1' }, { user_id: '2' }]
        }
      },
      users: {
        '1': { id_str: '1', name: 'Me', screen_name: 'me' },
        '2': { id_str: '2', name: 'Alice', screen_name: 'alice' }
      },
      entries: [
        {
          message: {
            id: '100',
            time: '1764936000000',
            conversation_id: '1-2',
            message_reactions: [
              { id: 'r1', reaction_key: 'emoji', emoji_reaction: '💙', sender_id: '2', time: '1764936005000' },
              { id: 'r2', reaction_key: 'funny', sender_id: '1', time: '1764936006000' }
            ],
            message_data: {
              sender_id: '1',
              text: 'Check this link https://t.co/xyz',
              edit_count: 1,
              entities: {
                urls: [{ url: 'https://t.co/xyz', expanded_url: 'https://example.com/post', display_url: 'example.com/post' }]
              },
              attachment: {
                card: {
                  url: 'https://t.co/xyz',
                  binding_values: {
                    title: { string_value: 'Example Post Title' },
                    description: { string_value: 'Great article summary' },
                    vanity_url: { string_value: 'example.com' },
                    card_url: { string_value: 'https://example.com/post' },
                    summary_photo_image_large: { image_value: { url: 'https://pbs.twimg.com/card_img/1/photo.jpg' } }
                  }
                }
              }
            }
          }
        },
        {
          reaction_create: {
            id: 'r3',
            message_id: '100',
            conversation_id: '1-2',
            reaction_key: 'excited',
            sender_id: '2',
            time: '1764936010000'
          }
        },
        {
          message: {
            id: '101',
            time: '1764936020000',
            conversation_id: '1-2',
            message_data: {
              sender_id: '2',
              text: '',
              reply_data: {
                id: '100',
                sender_id: '1',
                text: 'Check this link'
              },
              attachment: {
                animated_sticker: {
                  name: 'Party Parrot',
                  media_url_https: 'https://pbs.twimg.com/stickers/party.png'
                }
              }
            }
          }
        },
        {
          message: {
            id: '102',
            time: '1764936030000',
            conversation_id: '1-2',
            message_data: {
              sender_id: '2',
              text: '',
              attachment: {
                animated_gif: {
                  media_url_https: 'https://pbs.twimg.com/tweet_video_thumb/gif1.jpg'
                }
              }
            }
          }
        }
      ]
    }
  };

  const parsed = DirectMessageNormalizer.parseDmRestPayload(JSON.stringify(payload), '1', 'me');
  assert.ok(parsed);
  const msgs = parsed.messagesByConversation.get('1-2');
  assert.equal(msgs.length, 3);

  const m100 = msgs[0];
  assert.equal(m100.edited, true);
  assert.equal(m100.cardTitle, 'Example Post Title');
  assert.equal(m100.cardDomain, 'example.com');
  assert.equal(m100.cardUrl, 'https://example.com/post');
  assert.equal(m100.reactions.length, 3);
  assert.equal(m100.reactions[0].emoji, '💙');
  assert.equal(m100.reactions[1].emoji, '😂');
  assert.equal(m100.reactions[1].mine, true);
  assert.equal(m100.reactions[2].emoji, '🔥');

  // Toggle own reaction off and add a new one
  const toggledOff = DirectMessageNormalizer.toggleReactionOnMessage(m100, '😂', '1');
  assert.equal(toggledOff.added, false);
  assert.equal(toggledOff.next.reactions.length, 2);
  const toggledOn = DirectMessageNormalizer.toggleReactionOnMessage(toggledOff.next, '❤️', '1');
  assert.equal(toggledOn.added, true);
  assert.equal(toggledOn.next.reactions.length, 3);

  const m101 = msgs[1];
  assert.equal(m101.isSticker, true);
  assert.equal(m101.stickerName, 'Party Parrot');
  assert.equal(m101.replyToMessageId, '100');
  assert.equal(m101.replyToSenderName, '你');
  assert.equal(m101.replyToText, 'Check this link');

  const m102 = msgs[2];
  assert.equal(m102.isGif, true);

  assert.equal(DirectMessageNormalizer.isJumboEmojiOnly('🔥'), true);
  assert.equal(DirectMessageNormalizer.isJumboEmojiOnly('❤️😂🔥'), true);
  assert.equal(DirectMessageNormalizer.isJumboEmojiOnly('hello 🔥'), false);
  assert.equal(DirectMessageNormalizer.isJumboEmojiOnly('123'), false);
});
