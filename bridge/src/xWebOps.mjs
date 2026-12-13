/**
 * Zero-dependency X 2026 x-web Relay GraphQL operation catalog & variable merger.
 * Extracted from xEngine.mjs so it can be unit-tested cleanly without Playwright.
 */

export const X_RELAY_DEFAULT_PVS = {
  __relay_internal__pv__xclientsfeaturesappviewerisloggedinrelayprovider: true,
  __relay_internal__pv__replydownvoteenabledrelayprovider: false,
  __relay_internal__pv__xclientsfeaturestweetcomponentspostctapostctafetchenabledrelayprovider: false,
  __relay_internal__pv__xclientsfeaturestweetcomponentsgrokanalyzepostrelayprovider: true,
  __relay_internal__pv__xclientsfeaturestranslationgroktranslatedpostenabledrelayprovider: true,
  __relay_internal__pv__xclientsfeaturestranslationnoteautotranslationenabledrelayprovider: true,
  __relay_internal__pv__composerv2enabledrelayprovider: false,
  __relay_internal__pv__xclientsfeaturestweetliveeventpostcontextliveeventpostcontextenabledrelayprovider: true,
  __relay_internal__pv__xclientsfeaturestweetsportspostcontextenabledrelayprovider: true,
  __relay_internal__pv__timelineuserbioautotranslationrelayprovider: true,
};

export const X_USER_RELAY_DEFAULT_PVS = {
  withIdentity: true,
  __relay_internal__pv__xclientsfeaturesappviewercansendmoneyrelayprovider: true,
  __relay_internal__pv__xclientsfeaturesappviewerisloggedinrelayprovider: true,
};

/**
 * Bootstrap X 2026 x-web Relay persisted query IDs.
 * Automatically overridden by Firefox live captures in SQLite `gql_endpoints`
 * and auto-refreshed from X's live JS bundle on HTTP 404 rotation.
 */
export const DEFAULT_X_WEB_OPS = {
  UserByScreenName: {
    op: 'UserByScreenName',
    queryId: 'BKJFtpkeMOWKyNLeHcdMiQ',
    method: 'GET',
    sampleVariables: { screenName: '', ...X_USER_RELAY_DEFAULT_PVS },
  },
  UserTweets: {
    op: 'UserOriginalsTimeline',
    queryId: 'BiAc51GbTBse9CTNo59n1w',
    method: 'GET',
    sampleVariables: { screenName: '', count: 20, sortByMostLiked: false, ...X_RELAY_DEFAULT_PVS },
  },
  UserTweetsAndReplies: {
    op: 'UserRepliesTimeline',
    queryId: '8xj652xnt6ItZ0sCdh6ulQ',
    method: 'GET',
    sampleVariables: { screenName: '', count: 20, ...X_RELAY_DEFAULT_PVS },
  },
  UserMedia: {
    op: 'UserPhotoTimeline',
    queryId: '2YqvvuCx19cfJeSPwWT-4A',
    method: 'GET',
    sampleVariables: { screenName: '', count: 20, ...X_RELAY_DEFAULT_PVS },
  },
  UserVideos: {
    op: 'UserVideoTimeline',
    queryId: 'KTNK3Geqo1tPTyoESPgGrg',
    method: 'GET',
    sampleVariables: { screenName: '', count: 20, ...X_RELAY_DEFAULT_PVS },
  },
  UserHighlights: {
    op: 'UserHighlightsTweets',
    queryId: 'OtWVXpOI4jHW7JeKiqldEg',
    method: 'GET',
    sampleVariables: { screenName: '', count: 20, ...X_RELAY_DEFAULT_PVS },
  },
  Likes: {
    op: 'likesQuery',
    queryId: '7sult8ldoqmg6jZxIyoJLA',
    method: 'GET',
    sampleVariables: { userId: '', count: 20, ...X_RELAY_DEFAULT_PVS },
  },
  Bookmarks: {
    op: 'BookmarkTimeline',
    queryId: 'H8fbyXUuihgv28taXPRdvA',
    method: 'GET',
    sampleVariables: { count: 20, ...X_RELAY_DEFAULT_PVS },
  },
  FavoriteTweet: {
    op: 'FavoriteTweet',
    queryId: 'gWHQmsY1Atd_XuOoMR2v5A',
    method: 'POST',
    sampleVariables: { tweetId: '' },
  },
  UnfavoriteTweet: {
    op: 'likeButtonControlUnfavoriteMutation',
    queryId: 'jd_5MSDRzKH4MJ3c4BmrqQ',
    method: 'POST',
    sampleVariables: { tweetId: '' },
  },
  CreateRetweet: {
    op: 'CreateRetweet',
    queryId: 'lBRHQaQKWQwF0eaGzH209w',
    method: 'POST',
    sampleVariables: { tweetId: '' },
  },
  DeleteRetweet: {
    op: 'retweetButtonUnretweetMutation',
    queryId: 'TSIYEnua4u_yleM5nrWzFw',
    method: 'POST',
    sampleVariables: { tweetId: '' },
  },
  CreateBookmark: {
    op: 'BookmarkAdd',
    queryId: '9559L3Eb62SZndMSVHIeNw',
    method: 'POST',
    sampleVariables: { tweetId: '' },
  },
  DeleteBookmark: {
    op: 'BookmarkDelete',
    queryId: 'jTTS9lZmxUq-eYwmY8pHiA',
    method: 'POST',
    sampleVariables: { tweetId: '' },
  },
  DeleteTweet: {
    op: 'deleteTweetMutation',
    queryId: '6DqoQrCrai4VWFRVzm9pDg',
    method: 'POST',
    sampleVariables: { tweetId: '' },
  },
  CreateTweet: {
    op: 'CreateTweet',
    queryId: '6RZkBTvi5m6wHTjLwhrE4Q',
    method: 'POST',
    sampleVariables: { isEdit: false, ...X_RELAY_DEFAULT_PVS },
  },
  GetUsersByIdsForXChat: {
    op: 'GetUsersByIdsForXChat',
    queryId: 'o1KTamQTcmgk9_UloGqojg',
    method: 'GET',
    sampleVariables: { ids: [], with_social_proof: false },
  },
  GetInitialXChatPageQuery: {
    op: 'GetInitialXChatPageQuery',
    queryId: '_jHcigOlikd12C1d1JBFdw',
    method: 'GET',
    sampleVariables: {
      max_local_sequence_id: '0',
      query_settings: {
        conversation_event_limit: 200,
        inbox_conversation_event_limit: 5,
        inbox_conversation_limit: 100,
        user_event_limit: 500,
      },
      message_pull_version: 0,
    },
  },
  GetInboxPageRequestQuery: {
    op: 'GetInboxPageRequestQuery',
    queryId: '51X8VHbcAYaFekAZEoIjew',
    method: 'GET',
    sampleVariables: {
      continue_cursor: { cursor_id: '100', graph_snapshot_id: '' },
      query_settings: {
        conversation_event_limit: 200,
        inbox_conversation_event_limit: 5,
        inbox_conversation_limit: 100,
        user_event_limit: 500,
      },
    },
  },
};

export function classifyApiUrl(rawUrl) {
  try {
    const u = new URL(rawUrl);
    const p = u.pathname;
    const gql = p.match(/\/(?:i\/api\/)?graphql\/[^/]+\/([^/?#]+)/);
    if (gql) {
      const op = gql[1];
      if (/^HomeTimeline/i.test(op)) return 'HomeTimeline';
      if (/^HomeLatestTimeline/i.test(op)) return 'HomeLatestTimeline';
      if (/^TweetDetail/i.test(op)) return 'TweetDetail';
      if (/^TweetResultByRestId/i.test(op)) return 'TweetResultByRestId';
      if (/^UserByScreenName/i.test(op)) return 'UserByScreenName';
      if (/^UserTweetsAndReplies|^UserReplies/i.test(op)) return 'UserTweetsAndReplies';
      if (/^UserVideoTimeline/i.test(op)) return 'UserVideos';
      if (/^UserMedia|^UserPhotoTimeline/i.test(op)) return 'UserMedia';
      if (/^UserHighlights/i.test(op)) return 'UserHighlights';
      if (/^likesQuery$|^Likes$|^UserLikes/i.test(op)) return 'Likes';
      if (/^UserTweets|^UserOriginalsTimeline/i.test(op)) return 'UserTweets';
      if (/^BookmarkTimeline|^Bookmarks$/i.test(op)) return 'Bookmarks';
      if (/^SearchTimeline|^SearchByRawQuery/i.test(op)) return 'SearchTimeline';
      if (/^NotificationsTimeline/i.test(op)) return 'NotificationsTimeline';
      if (/^NotificationsVerifiedTimeline/i.test(op)) return 'NotificationsVerifiedTimeline';
      if (/^NotificationsMentionsTimeline/i.test(op)) return 'NotificationsMentionsTimeline';
      if (/^Viewer/i.test(op) || /^earlyActiveUser/i.test(op)) return 'Viewer';
      if (/^ImmersiveMedia/i.test(op)) return 'ImmersiveMedia';
      if (/^FavoriteTweet/i.test(op)) return 'FavoriteTweet';
      if (/^UnfavoriteTweet|^likeButtonControlUnfavoriteMutation/i.test(op)) return 'UnfavoriteTweet';
      if (/^CreateRetweet/i.test(op)) return 'CreateRetweet';
      if (/^DeleteRetweet|^retweetButtonUnretweetMutation/i.test(op)) return 'DeleteRetweet';
      if (/^CreateBookmark|^BookmarkAdd/i.test(op)) return 'CreateBookmark';
      if (/^DeleteBookmark|^BookmarkDelete/i.test(op)) return 'DeleteBookmark';
      if (/^DeleteTweet|^deleteTweetMutation/i.test(op)) return 'DeleteTweet';
      if (/^CreateTweet/i.test(op)) return 'CreateTweet';
      if (/^GetUsersByIdsForXChat/i.test(op)) return 'GetUsersByIdsForXChat';
      if (/^GetInitialXChatPageQuery/i.test(op)) return 'GetInitialXChatPageQuery';
      if (/^GetInboxPageRequestQuery/i.test(op)) return 'GetInboxPageRequestQuery';
      return op;
    }
    const notif = p.match(/\/(?:i\/api\/)?2\/notifications\/(all|verified|mentions)\.json/i);
    if (notif) return 'NotificationsV2:' + notif[1].toLowerCase();
    if (/\/(?:i\/api\/)?1\.1\/dm\/inbox_initial_state\.json$/i.test(p)) return 'DmInboxInitial';
    if (/\/(?:i\/api\/)?1\.1\/dm\/inbox_timeline\/[^/]+\.json$/i.test(p)) return 'DmInboxTimeline';
    if (/\/(?:i\/api\/)?1\.1\/dm\/conversation\/[^/]+\.json$/i.test(p)) return 'DmConversation';
  } catch {}
  return '';
}

export function profileTabOpName(tab) {
  const n = Number(tab) || 0;
  if (n === 1) return 'UserTweetsAndReplies';
  if (n === 2) return 'UserMedia';
  if (n === 3) return 'UserHighlights';
  if (n === 4) return 'UserVideos';
  if (n === 5) return 'Likes';
  return 'UserTweets';
}

const USER_IDENTITY_KEYS = ['screenName', 'screen_name', 'userId', 'user_id', 'restId'];
const TWEET_IDENTITY_KEYS = ['tweetId', 'tweet_id', 'source_tweet_id', 'focalTweetId', 'focal_tweet_id'];
const QUERY_IDENTITY_KEYS = ['rawQuery', 'raw_query'];

/**
 * Merges dynamic request overrides with captured `sampleVariables` while strictly preventing
 * cross-entity leakage (e.g., a previously captured `screenName: "borgbot"` can NEVER leak
 * into a request targeting `@elonmusk` even if the caller only passed `userId` or `screenName`).
 */
export function mergeVariablesWithSample(sample, overrides = {}) {
  const cleanOverrides = { ...(overrides && typeof overrides === 'object' ? overrides : {}) };
  if (!sample || typeof sample !== 'object') {
    // When no sample schema is known, prefer screenName over userId if both are provided
    if (cleanOverrides.screenName && cleanOverrides.userId) {
      delete cleanOverrides.userId;
    }
    return cleanOverrides;
  }

  const merged = { ...sample };
  delete merged.cursor;
  delete merged.seenTweetIds;

  const sampleHasScreenCamel = 'screenName' in sample;
  const sampleHasScreenSnake = 'screen_name' in sample;
  const sampleHasUserIdCamel = 'userId' in sample;
  const sampleHasUserIdSnake = 'user_id' in sample;
  const sampleHasRestId = 'restId' in sample;

  const overrideHasUserEntity = USER_IDENTITY_KEYS.some((k) => cleanOverrides[k] !== undefined && cleanOverrides[k] !== '');
  if (overrideHasUserEntity) {
    // Always clear stale user identity fields from sample first!
    for (const k of USER_IDENTITY_KEYS) {
      delete merged[k];
    }
    const screenVal = cleanOverrides.screenName || cleanOverrides.screen_name || '';
    const uidVal = cleanOverrides.userId || cleanOverrides.user_id || cleanOverrides.restId || '';
    for (const k of USER_IDENTITY_KEYS) {
      delete cleanOverrides[k];
    }
    if (sampleHasScreenCamel && screenVal) {
      merged.screenName = screenVal;
    } else if (sampleHasScreenSnake && screenVal) {
      merged.screen_name = screenVal;
    } else if (sampleHasUserIdCamel && uidVal) {
      merged.userId = uidVal;
    } else if (sampleHasUserIdSnake && uidVal) {
      merged.user_id = uidVal;
    } else if (sampleHasRestId && uidVal) {
      merged.restId = uidVal;
    } else if (screenVal) {
      merged.screenName = screenVal;
    } else if (uidVal) {
      merged.userId = uidVal;
    }
  }

  const overrideHasTweetEntity = TWEET_IDENTITY_KEYS.some((k) => cleanOverrides[k] !== undefined && cleanOverrides[k] !== '');
  if (overrideHasTweetEntity) {
    for (const k of TWEET_IDENTITY_KEYS) {
      if (k in merged) delete merged[k];
    }
  }

  const overrideHasQueryEntity = QUERY_IDENTITY_KEYS.some((k) => cleanOverrides[k] !== undefined && cleanOverrides[k] !== '');
  if (overrideHasQueryEntity) {
    for (const k of QUERY_IDENTITY_KEYS) {
      if (k in merged) delete merged[k];
    }
  }

  const aliasPairs = [
    ['focalTweetId', 'focal_tweet_id'],
    ['tweetId', 'tweet_id'],
    ['rawQuery', 'raw_query'],
  ];
  for (const [kA, kB] of aliasPairs) {
    if (kA in cleanOverrides && !(kA in sample) && (kB in sample)) {
      cleanOverrides[kB] = cleanOverrides[kA];
      delete cleanOverrides[kA];
    } else if (kB in cleanOverrides && !(kB in sample) && (kA in sample)) {
      cleanOverrides[kA] = cleanOverrides[kB];
      delete cleanOverrides[kB];
    }
  }

  for (const [k, v] of Object.entries(cleanOverrides)) {
    if (v !== undefined) merged[k] = v;
  }
  return merged;
}

/**
 * Parses a GraphQL mutation response body and classifies success / already-applied / error.
 */
export function inspectGraphqlMutationResponse(bodyText, action = '') {
  if (!bodyText || typeof bodyText !== 'string') {
    return { ok: false, already: false, error: 'empty_response', tweetId: '' };
  }
  let parsed = null;
  try {
    parsed = JSON.parse(bodyText);
  } catch {
    return { ok: false, already: false, error: 'invalid_json', tweetId: '' };
  }
  const errors = Array.isArray(parsed?.errors) ? parsed.errors : [];
  const data = parsed?.data && typeof parsed.data === 'object' ? parsed.data : null;

  // Idempotent X API error codes: 139 (already favorited), 327 (already retweeted), 144 (tweet gone on unlike/delete)
  const idempotentCodes = new Set([139, 327]);
  if (action === 'unlike' || action === 'unretweet' || action === 'unbookmark' || action === 'delete') {
    idempotentCodes.add(144);
  }

  const createdId = extractCreatedTweetId(parsed);
  if (errors.length > 0) {
    const firstErr = errors[0] || {};
    const code = Number(firstErr.code) || 0;
    const msg = String(firstErr.message || 'graphql_error');
    if (idempotentCodes.has(code) || /already\s+(favorited|liked|retweeted|bookmarked)/i.test(msg)) {
      return { ok: true, already: true, error: '', tweetId: createdId };
    }
    // If data actually populated the created tweet despite a minor non-fatal field error, treat as ok
    if (createdId && (action === 'tweet' || action === 'reply' || action === 'quote')) {
      return { ok: true, already: false, error: '', tweetId: createdId };
    }
    return { ok: false, already: false, error: msg, tweetId: createdId };
  }

  if (data && Object.keys(data).length > 0) {
    return { ok: true, already: false, error: '', tweetId: createdId };
  }
  return { ok: false, already: false, error: 'empty_graphql_data', tweetId: '' };
}

export function extractCreatedTweetId(parsedOrText) {
  let parsed = parsedOrText;
  if (typeof parsedOrText === 'string') {
    try {
      parsed = JSON.parse(parsedOrText);
    } catch {
      return '';
    }
  }
  const ct = parsed?.data?.create_tweet;
  const res = ct?.tweet_results?.result || ct?.tweet_result?.result;
  const id = res?.rest_id || res?.tweet?.rest_id || '';
  return id ? String(id) : '';
}
