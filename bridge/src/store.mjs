import { mkdirSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { deflateRawSync, inflateRawSync } from 'node:zlib';
import {
  isBogusDmTitle,
  isPlaceholderDmMessageText,
  pickBestAvatar,
} from './dmSanitizer.mjs';

const DEFAULT_COMPRESS_MIN_BYTES = 160;

/**
 * Recursively strips empty default fields ("", false, 0, null, undefined, [])
 * and derived recomputable `tokens` arrays from cached entity objects.
 * NEVER applied to `kv` config/GraphQL features where explicit false/0 matters.
 */
export function compactPayload(value) {
  if (value === null || value === undefined) return value;
  if (Array.isArray(value)) {
    const out = [];
    for (let i = 0; i < value.length; i++) {
      const item = value[i];
      if (item && typeof item === 'object') {
        out.push(compactPayload(item));
      } else {
        out.push(item);
      }
    }
    return out;
  }
  if (typeof value !== 'object') return value;

  const out = {};
  const keys = Object.keys(value);
  for (let i = 0; i < keys.length; i++) {
    const k = keys[i];
    if (k === 'tokens') continue; // Always recomputed by finalizeTokens() on hydration
    const v = value[k];
    if (v === '' || v === false || v === 0 || v === null || v === undefined) continue;
    if (Array.isArray(v)) {
      if (v.length === 0) continue;
      out[k] = compactPayload(v);
    } else if (typeof v === 'object') {
      const nested = compactPayload(v);
      if (Object.keys(nested).length > 0) {
        out[k] = nested;
      }
    } else {
      out[k] = v;
    }
  }
  return out;
}

/**
 * Compacts and optionally raw-deflates a cached JSON payload for SQLite storage.
 * Returns a Uint8Array/Buffer (raw deflate BLOB, zero base64 overhead) when smaller,
 * or compact JSON string otherwise.
 */
export function encodePayload(value, compress = true) {
  const jsonStr = JSON.stringify(compactPayload(value));
  if (compress && jsonStr.length >= DEFAULT_COMPRESS_MIN_BYTES) {
    const rawBuf = Buffer.from(jsonStr, 'utf8');
    const deflated = deflateRawSync(rawBuf, { level: 6 });
    if (deflated.length + 4 < rawBuf.length) {
      return deflated;
    }
  }
  return jsonStr;
}

/**
 * Decodes both new raw-deflate BLOB payloads, "z:<base64>" payloads, and legacy plain JSON TEXT rows.
 */
export function decodePayload(raw) {
  if (raw === null || raw === undefined) return null;
  try {
    if (typeof raw === 'string') {
      if (raw.startsWith('z:')) {
        return JSON.parse(inflateRawSync(Buffer.from(raw.slice(2), 'base64')).toString('utf8'));
      }
      return JSON.parse(raw);
    }
    if (raw instanceof Uint8Array) {
      return JSON.parse(inflateRawSync(raw).toString('utf8'));
    }
  } catch {}
  return null;
}

export const FEED_MAX_POSTS_PER_TAB = 4000;
export const NOTIF_MAX_PER_TAB = 2000;
export const PUSH_LOG_MAX = 500;
export const THREADS_MAX = 300;
export const PROFILES_MAX = 300;
export const OWN_PROFILE_TAB_MAX = 400;
export const OTHER_PROFILE_TAB_MAX = 120;
export const DM_CONVS_MAX = 200;
export const DM_MSGS_PER_CONV_MAX = 2000;
export const TRANSLATIONS_MAX = 4000;
export const EXPLORE_TABS_MAX = 12;
export const DB_MAX_BYTES_GUARD = 900 * 1024 * 1024; // Keep SQLite strictly under 1 GB

const DEFAULT_PUSH_CONFIG = {
  enabled: false,
  provider: 'qpush', // 'qpush' | 'meow' | 'webhook'
  qpushBase: 'https://push.qabc.net',
  qpushKey: '',
  qpushMode: 'auto', // 'auto' | 'qid' | 'key'
  qidSub: '',
  qidEmail: '',
  qidName: '',
  meowNick: '',
  webhookUrl: '',
  pollIntervalSec: 60,
  notifyMentionsReplies: true,
  notifyLikesReposts: false,
  notifyFollows: true,
  notifyDms: true,
};

export class BridgeStore {
  constructor(dataDir, opts = {}) {
    this.dataDir = dataDir;
    const envCompress = String(process.env.SQLITE_COMPRESS ?? '1').trim().toLowerCase();
    this.compressPayloads = opts.compressPayloads !== undefined
      ? Boolean(opts.compressPayloads)
      : (envCompress !== '0' && envCompress !== 'false' && envCompress !== 'off');
    mkdirSync(dataDir, { recursive: true });
    this.dbPath = join(dataDir, 'qwitter-bridge.sqlite');
    this.db = new DatabaseSync(this.dbPath);
    this.db.exec('PRAGMA journal_mode = WAL;');
    this.db.exec('PRAGMA synchronous = NORMAL;');
    this.db.exec('PRAGMA auto_vacuum = INCREMENTAL;');
    this.initSchema();
    this.migrateLegacyPayloadsOnce();
    this.purgePoisonedProfiles();
  }

  encode(value) {
    return encodePayload(value, this.compressPayloads);
  }

  decode(raw) {
    return decodePayload(raw);
  }

  migrateLegacyPayloadsOnce() {
    if (this.getKv('storage_compaction_v1', false)) return 0;
    const tables = [
      { table: 'feed_posts', pkCols: ['tab', 'post_id'] },
      { table: 'notifications', pkCols: ['tab', 'notif_id'] },
      { table: 'dm_conversations', pkCols: ['conv_id'] },
      { table: 'dm_messages', pkCols: ['conv_id', 'msg_id'] },
      { table: 'profiles', pkCols: ['handle_lower'] },
      { table: 'profile_tab_posts', pkCols: ['handle_lower', 'tab', 'post_id'] },
      { table: 'threads', pkCols: ['tweet_id'] },
      { table: 'explore_cache', pkCols: ['tab'] },
    ];
    let migrated = 0;
    try {
      this.db.exec('BEGIN');
      for (const spec of tables) {
        const selectCols = [...spec.pkCols, 'payload'].join(', ');
        const whereClause = spec.pkCols.map((c) => `${c} = ?`).join(' AND ');
        const rows = this.db.prepare(`SELECT ${selectCols} FROM ${spec.table} WHERE typeof(payload) = 'text'`).all();
        if (!rows.length) continue;
        const upd = this.db.prepare(`UPDATE ${spec.table} SET payload = ? WHERE ${whereClause}`);
        for (const r of rows) {
          const parsed = this.decode(r.payload);
          if (!parsed) continue;
          const next = this.encode(parsed);
          const pkVals = spec.pkCols.map((c) => r[c]);
          upd.run(next, ...pkVals);
          migrated++;
        }
      }
      this.db.exec('COMMIT');
      this.setKv('storage_compaction_v1', { doneAt: Date.now(), migrated, compressed: this.compressPayloads });
      if (migrated > 0) {
        try {
          this.db.exec('PRAGMA wal_checkpoint(TRUNCATE);');
          this.db.exec('VACUUM;');
          this.db.exec('PRAGMA wal_checkpoint(TRUNCATE);');
        } catch {}
      }
    } catch {
      try { this.db.exec('ROLLBACK'); } catch {}
    }
    return migrated;
  }

  initSchema() {
    this.db.exec(`
      CREATE TABLE IF NOT EXISTS kv (
        k TEXT PRIMARY KEY,
        v TEXT NOT NULL,
        updated_at INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS feed_posts (
        tab INTEGER NOT NULL,
        post_id TEXT NOT NULL,
        position INTEGER NOT NULL,
        created_at_ms INTEGER NOT NULL DEFAULT 0,
        updated_at INTEGER NOT NULL,
        payload TEXT NOT NULL,
        PRIMARY KEY (tab, post_id)
      );
      CREATE INDEX IF NOT EXISTS idx_feed_tab_pos ON feed_posts(tab, position);

      CREATE TABLE IF NOT EXISTS notifications (
        tab INTEGER NOT NULL,
        notif_id TEXT NOT NULL,
        timestamp_ms INTEGER NOT NULL DEFAULT 0,
        pushed INTEGER NOT NULL DEFAULT 0,
        payload TEXT NOT NULL,
        PRIMARY KEY (tab, notif_id)
      );
      CREATE INDEX IF NOT EXISTS idx_notif_tab_ts ON notifications(tab, timestamp_ms DESC);

      CREATE TABLE IF NOT EXISTS dm_conversations (
        conv_id TEXT PRIMARY KEY,
        sort_ts INTEGER NOT NULL DEFAULT 0,
        last_snippet TEXT NOT NULL DEFAULT '',
        pushed_ts INTEGER NOT NULL DEFAULT 0,
        payload TEXT NOT NULL
      );

      CREATE TABLE IF NOT EXISTS dm_messages (
        conv_id TEXT NOT NULL,
        msg_id TEXT NOT NULL,
        timestamp_ms INTEGER NOT NULL DEFAULT 0,
        payload TEXT NOT NULL,
        PRIMARY KEY (conv_id, msg_id)
      );
      CREATE INDEX IF NOT EXISTS idx_dm_msg_conv_ts ON dm_messages(conv_id, timestamp_ms ASC);

      CREATE TABLE IF NOT EXISTS dm_conv_sync (
        conv_id TEXT PRIMARY KEY,
        min_entry_id TEXT NOT NULL DEFAULT '',
        max_entry_id TEXT NOT NULL DEFAULT '',
        fully_synced INTEGER NOT NULL DEFAULT 0,
        pages_fetched INTEGER NOT NULL DEFAULT 0,
        updated_at INTEGER NOT NULL DEFAULT 0
      );

      CREATE TABLE IF NOT EXISTS translations (
        text_hash TEXT NOT NULL,
        target_lang TEXT NOT NULL,
        tweet_id TEXT NOT NULL DEFAULT '',
        source_lang TEXT NOT NULL DEFAULT '',
        translated_text TEXT NOT NULL DEFAULT '',
        same_language INTEGER NOT NULL DEFAULT 0,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (text_hash, target_lang)
      );
      CREATE INDEX IF NOT EXISTS idx_trans_tweet_lang ON translations(tweet_id, target_lang);
      CREATE INDEX IF NOT EXISTS idx_trans_updated ON translations(updated_at DESC);

      CREATE TABLE IF NOT EXISTS explore_cache (
        tab TEXT PRIMARY KEY,
        updated_at INTEGER NOT NULL,
        payload TEXT NOT NULL
      );

      CREATE TABLE IF NOT EXISTS profiles (
        handle_lower TEXT PRIMARY KEY,
        updated_at INTEGER NOT NULL,
        payload TEXT NOT NULL
      );

      CREATE TABLE IF NOT EXISTS profile_tab_posts (
        handle_lower TEXT NOT NULL,
        tab INTEGER NOT NULL,
        post_id TEXT NOT NULL,
        position INTEGER NOT NULL,
        created_at_ms INTEGER NOT NULL DEFAULT 0,
        updated_at INTEGER NOT NULL,
        payload TEXT NOT NULL,
        PRIMARY KEY (handle_lower, tab, post_id)
      );
      CREATE INDEX IF NOT EXISTS idx_prof_tab_pos ON profile_tab_posts(handle_lower, tab, position);

      CREATE TABLE IF NOT EXISTS profile_tab_meta (
        handle_lower TEXT NOT NULL,
        tab INTEGER NOT NULL,
        bottom_cursor TEXT NOT NULL DEFAULT '',
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (handle_lower, tab)
      );

      CREATE TABLE IF NOT EXISTS threads (
        tweet_id TEXT PRIMARY KEY,
        updated_at INTEGER NOT NULL,
        payload TEXT NOT NULL
      );

      CREATE TABLE IF NOT EXISTS push_log (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        created_at INTEGER NOT NULL,
        kind TEXT NOT NULL,
        title TEXT NOT NULL,
        ok INTEGER NOT NULL,
        detail TEXT NOT NULL
      );
    `);
  }

  getKv(key, fallback = null) {
    const row = this.db.prepare('SELECT v FROM kv WHERE k = ?').get(key);
    if (!row) return fallback;
    try {
      return JSON.parse(row.v);
    } catch {
      return fallback;
    }
  }

  setKv(key, value) {
    const now = Date.now();
    this.db.prepare(`
      INSERT INTO kv (k, v, updated_at) VALUES (?, ?, ?)
      ON CONFLICT(k) DO UPDATE SET v = excluded.v, updated_at = excluded.updated_at
    `).run(key, JSON.stringify(value), now);
  }

  deleteKv(key) {
    this.db.prepare('DELETE FROM kv WHERE k = ?').run(key);
  }

  getCookies() {
    return this.getKv('session_cookies', []);
  }

  setCookies(cookies) {
    this.setKv('session_cookies', Array.isArray(cookies) ? cookies : []);
  }

  getSessionMeta() {
    return this.getKv('session_meta', {
      signedIn: false,
      handle: '',
      name: '',
      avatar: '',
      syncedAt: 0,
      lastVerifiedAt: 0,
    });
  }

  setSessionMeta(meta) {
    const cur = this.getSessionMeta();
    this.setKv('session_meta', { ...cur, ...meta });
  }

  clearSession() {
    this.deleteKv('session_cookies');
    this.deleteKv('xchat_e2ee_state');
    this.setKv('session_meta', {
      signedIn: false,
      handle: '',
      name: '',
      avatar: '',
      syncedAt: 0,
      lastVerifiedAt: 0,
    });
    this.db.exec(`
      DELETE FROM feed_posts;
      DELETE FROM notifications;
      DELETE FROM dm_conversations;
      DELETE FROM dm_messages;
      DELETE FROM dm_conv_sync;
      DELETE FROM profile_tab_posts;
      DELETE FROM profile_tab_meta;
      DELETE FROM explore_cache;
    `);
  }

  // ── GraphQL Auto-Captured QueryId / Features Registry ───────────────
  getGraphqlEndpoints() {
    const map = this.getKv('gql_endpoints', {});
    return map && typeof map === 'object' ? map : {};
  }

  saveGraphqlEndpoint(opName, entry) {
    if (!opName || !entry || !entry.queryId) return;
    const all = this.getGraphqlEndpoints();
    const prev = all[opName] || {};
    all[opName] = {
      op: entry.op || prev.op || opName,
      queryId: String(entry.queryId),
      method: entry.method || prev.method || 'GET',
      features: entry.features || prev.features || null,
      fieldToggles: entry.fieldToggles || prev.fieldToggles || null,
      sampleVariables: entry.sampleVariables || prev.sampleVariables || null,
      updatedAt: Date.now(),
    };
    this.setKv('gql_endpoints', all);
  }

  deleteGraphqlEndpoint(opName) {
    if (!opName) return;
    const all = this.getGraphqlEndpoints();
    if (all[opName]) {
      delete all[opName];
      this.setKv('gql_endpoints', all);
    }
  }

  // ── QID Push Tokens (stored separately so GET /push/config never leaks secrets) ──
  getQidPushTokens() {
    return this.getKv('qid_push_tokens', {
      sub: '',
      email: '',
      name: '',
      idToken: '',
      accessToken: '',
      refreshToken: '',
      expiresAtMs: 0,
      updatedAt: 0,
    });
  }

  setQidPushTokens(patch) {
    const cur = this.getQidPushTokens();
    const next = {
      ...cur,
      ...(patch && typeof patch === 'object' ? patch : {}),
      updatedAt: Date.now(),
    };
    this.setKv('qid_push_tokens', next);
    if (next.sub) {
      const cfg = this.getPushConfig();
      this.setKv('push_config', {
        ...cfg,
        qidSub: next.sub,
        qidEmail: next.email || cfg.qidEmail || '',
        qidName: next.name || cfg.qidName || '',
      });
    }
    return next;
  }

  clearQidPushTokens() {
    this.deleteKv('qid_push_tokens');
    const cfg = this.getPushConfig();
    this.setKv('push_config', { ...cfg, qidSub: '', qidEmail: '', qidName: '' });
  }

  getPushConfig() {
    const saved = this.getKv('push_config', {});
    return { ...DEFAULT_PUSH_CONFIG, ...(saved && typeof saved === 'object' ? saved : {}) };
  }

  setPushConfig(patch) {
    const next = { ...this.getPushConfig(), ...(patch && typeof patch === 'object' ? patch : {}) };
    next.enabled = !!next.enabled;
    next.provider = ['qpush', 'meow', 'webhook'].includes(next.provider) ? next.provider : 'qpush';
    next.qpushMode = ['auto', 'qid', 'key'].includes(next.qpushMode) ? next.qpushMode : 'auto';
    next.qpushBase = String(next.qpushBase || 'https://push.qabc.net').trim().replace(/\/+$/, '');
    next.qpushKey = String(next.qpushKey || '').trim();
    next.qidSub = String(next.qidSub || '').trim();
    next.qidEmail = String(next.qidEmail || '').trim();
    next.qidName = String(next.qidName || '').trim();
    next.meowNick = String(next.meowNick || '').trim();
    next.webhookUrl = String(next.webhookUrl || '').trim();
    next.pollIntervalSec = Math.max(30, Math.min(3600, Number(next.pollIntervalSec) || 60));
    next.notifyMentionsReplies = next.notifyMentionsReplies !== false;
    next.notifyLikesReposts = !!next.notifyLikesReposts;
    next.notifyFollows = next.notifyFollows !== false;
    next.notifyDms = next.notifyDms !== false;
    this.setKv('push_config', next);
    return next;
  }

  // ── Home Feed (up to 4,000 posts per tab) ───────────────────────────
  getFeedPosts(tab, limit = 80, offset = 0) {
    const rows = this.db.prepare(
      'SELECT payload FROM feed_posts WHERE tab = ? ORDER BY position ASC LIMIT ? OFFSET ?'
    ).all(tab, Math.max(1, Math.min(FEED_MAX_POSTS_PER_TAB, limit)), Math.max(0, offset));
    const out = [];
    for (const r of rows) {
      const obj = this.decode(r.payload);
      if (obj) out.push(obj);
    }
    return out;
  }

  getFeedCount(tab) {
    const row = this.db.prepare('SELECT COUNT(*) AS cnt FROM feed_posts WHERE tab = ?').get(tab);
    return row ? Number(row.cnt) : 0;
  }

  getFeedUpdatedAt(tab) {
    const row = this.db.prepare('SELECT MAX(updated_at) AS ts FROM feed_posts WHERE tab = ?').get(tab);
    return row && row.ts ? Number(row.ts) : 0;
  }

  getFeedCursor(tab) {
    return String(this.getKv(`feed_cursor_${tab}`, '') || '');
  }

  setFeedCursor(tab, cursor) {
    if (cursor) this.setKv(`feed_cursor_${tab}`, String(cursor));
  }

  replaceFeedPosts(tab, posts, maxKeep = FEED_MAX_POSTS_PER_TAB) {
    const now = Date.now();
    const sliced = posts.slice(0, maxKeep);
    this.db.exec('BEGIN');
    try {
      this.db.prepare('DELETE FROM feed_posts WHERE tab = ?').run(tab);
      const ins = this.db.prepare(`
        INSERT INTO feed_posts (tab, post_id, position, created_at_ms, updated_at, payload)
        VALUES (?, ?, ?, ?, ?, ?)
      `);
      for (let i = 0; i < sliced.length; i++) {
        const p = sliced[i];
        if (!p || !p.id) continue;
        ins.run(tab, String(p.id), i, Number(p.createdAtMs) || 0, now, this.encode(p));
      }
      this.db.exec('COMMIT');
    } catch (err) {
      this.db.exec('ROLLBACK');
      throw err;
    }
  }

  // ── Notifications (up to 2,000 items per tab) ───────────────────────
  getNotifications(tab, limit = 80, offset = 0) {
    const rows = this.db.prepare(
      'SELECT payload FROM notifications WHERE tab = ? ORDER BY timestamp_ms DESC LIMIT ? OFFSET ?'
    ).all(tab, Math.max(1, Math.min(NOTIF_MAX_PER_TAB, limit)), Math.max(0, Number(offset) || 0));
    const out = [];
    for (const r of rows) {
      const obj = this.decode(r.payload);
      if (obj) out.push(obj);
    }
    return out;
  }

  getNotificationsCount(tab = 0) {
    const row = this.db.prepare('SELECT COUNT(*) AS cnt FROM notifications WHERE tab = ?').get(tab);
    return row ? Number(row.cnt) : 0;
  }

  upsertNotifications(tab, items, markAllPushed = false) {
    const newlyInserted = [];
    const checkStmt = this.db.prepare('SELECT pushed FROM notifications WHERE tab = ? AND notif_id = ?');
    const upsertStmt = this.db.prepare(`
      INSERT INTO notifications (tab, notif_id, timestamp_ms, pushed, payload)
      VALUES (?, ?, ?, ?, ?)
      ON CONFLICT(tab, notif_id) DO UPDATE SET
        timestamp_ms = excluded.timestamp_ms,
        payload = excluded.payload
    `);
    this.db.exec('BEGIN');
    try {
      for (const item of items) {
        if (!item || !item.id) continue;
        const existing = checkStmt.get(tab, String(item.id));
        const pushedFlag = markAllPushed ? 1 : (existing ? Number(existing.pushed) : 0);
        upsertStmt.run(tab, String(item.id), Number(item.timestampMs) || 0, pushedFlag, this.encode(item));
        if (!existing && !markAllPushed) {
          newlyInserted.push(item);
        }
      }
      this.db.prepare(`
        DELETE FROM notifications WHERE tab = ? AND notif_id NOT IN (
          SELECT notif_id FROM notifications WHERE tab = ? ORDER BY timestamp_ms DESC LIMIT ?
        )
      `).run(tab, tab, NOTIF_MAX_PER_TAB);
      this.db.exec('COMMIT');
    } catch (err) {
      this.db.exec('ROLLBACK');
      throw err;
    }
    return newlyInserted;
  }

  markNotificationPushed(tab, notifId) {
    this.db.prepare('UPDATE notifications SET pushed = 1 WHERE tab = ? AND notif_id = ?').run(tab, String(notifId));
  }

  // ── Direct Messages (200 convs × 500 msgs) ──────────────────────────
  getDmConversations(limit = 60) {
    const rows = this.db.prepare(
      'SELECT payload FROM dm_conversations ORDER BY sort_ts DESC LIMIT ?'
    ).all(Math.max(1, Math.min(DM_CONVS_MAX, limit)));
    const out = [];
    for (const r of rows) {
      const obj = this.decode(r.payload);
      if (obj) out.push(obj);
    }
    return out;
  }

  upsertDmConversations(convs, markAllPushed = false) {
    const newlyUpdated = [];
    const sel = this.db.prepare('SELECT sort_ts, last_snippet, pushed_ts, payload FROM dm_conversations WHERE conv_id = ?');
    const ins = this.db.prepare(`
      INSERT INTO dm_conversations (conv_id, sort_ts, last_snippet, pushed_ts, payload)
      VALUES (?, ?, ?, ?, ?)
      ON CONFLICT(conv_id) DO UPDATE SET
        sort_ts = excluded.sort_ts,
        last_snippet = excluded.last_snippet,
        pushed_ts = MAX(dm_conversations.pushed_ts, excluded.pushed_ts),
        payload = excluded.payload
    `);
    this.db.exec('BEGIN');
    try {
      for (const rawC of convs) {
        if (!rawC || !rawC.id) continue;
        const cid = String(rawC.id);
        const prev = sel.get(cid);
        const prevObj = prev ? this.decode(prev.payload) : null;
        const c = { ...rawC };
        if (prevObj) {
          c.avatar = pickBestAvatar(c.avatar, prevObj.avatar);
          if (!c.handle && prevObj.handle) c.handle = prevObj.handle;
          if (isBogusDmTitle(c.title) && !isBogusDmTitle(prevObj.title)) {
            c.title = prevObj.title;
          }
          if (!c.isGroup && prevObj.isGroup) c.isGroup = true;
          if (!c.snippet && prevObj.snippet) c.snippet = prevObj.snippet;
          if (!c.time && prevObj.time) c.time = prevObj.time;
        } else {
          c.avatar = pickBestAvatar(c.avatar);
        }
        const sortTs = Number(c.sortTimestampMs) || 0;
        const snippet = String(c.snippet || '');
        const pushedTs = markAllPushed ? sortTs : (prev ? Number(prev.pushed_ts) : 0);
        ins.run(cid, sortTs, snippet, pushedTs, this.encode(c));
        if (!markAllPushed && c.unread && sortTs > pushedTs && (!prev || prev.last_snippet !== snippet || sortTs > Number(prev.sort_ts))) {
          newlyUpdated.push(c);
        }
      }
      this.db.prepare(`
        DELETE FROM dm_conversations WHERE conv_id NOT IN (
          SELECT conv_id FROM dm_conversations ORDER BY sort_ts DESC LIMIT ?
        )
      `).run(DM_CONVS_MAX);
      this.db.exec('COMMIT');
    } catch (err) {
      this.db.exec('ROLLBACK');
      throw err;
    }
    return newlyUpdated;
  }

  deleteDmConversation(convId) {
    const cid = String(convId || '').trim();
    if (!cid) return;
    this.db.exec('BEGIN');
    try {
      this.db.prepare('DELETE FROM dm_conversations WHERE conv_id = ?').run(cid);
      this.db.prepare('DELETE FROM dm_messages WHERE conv_id = ?').run(cid);
      this.db.prepare('DELETE FROM dm_conv_sync WHERE conv_id = ?').run(cid);
      this.db.exec('COMMIT');
    } catch (err) {
      this.db.exec('ROLLBACK');
      throw err;
    }
  }

  migrateDmConversationId(oldId, newId) {
    const src = String(oldId || '').trim();
    const dst = String(newId || '').trim();
    if (!src || !dst || src === dst) return;
    const rows = this.db.prepare('SELECT msg_id, timestamp_ms, payload FROM dm_messages WHERE conv_id = ?').all(src);
    const insMsg = this.db.prepare(`
      INSERT OR IGNORE INTO dm_messages (conv_id, msg_id, timestamp_ms, payload)
      VALUES (?, ?, ?, ?)
    `);
    this.db.exec('BEGIN');
    try {
      for (const r of rows) {
        const msg = this.decode(r.payload);
        if (!msg) continue;
        if (!msg.mediaUrl && !msg.sharedTweetPath && isPlaceholderDmMessageText(msg.text)) continue;
        msg.conversationId = dst;
        insMsg.run(dst, String(r.msg_id), Number(r.timestamp_ms) || 0, this.encode(msg));
      }
      this.db.prepare('DELETE FROM dm_conversations WHERE conv_id = ?').run(src);
      this.db.prepare('DELETE FROM dm_messages WHERE conv_id = ?').run(src);
      this.db.prepare('DELETE FROM dm_conv_sync WHERE conv_id = ?').run(src);
      this.db.exec('COMMIT');
    } catch (err) {
      this.db.exec('ROLLBACK');
      throw err;
    }
  }

  cleanupBogusDmMessages() {
    const rows = this.db.prepare("SELECT conv_id, msg_id, payload FROM dm_messages WHERE msg_id LIKE 'm:%'").all();
    const toDelete = [];
    for (const r of rows) {
      const m = this.decode(r.payload);
      if (!m || (!m.mediaUrl && !m.sharedTweetPath && isPlaceholderDmMessageText(m.text))) {
        toDelete.push([r.conv_id, r.msg_id]);
      }
    }
    if (toDelete.length === 0) return 0;
    const del = this.db.prepare('DELETE FROM dm_messages WHERE conv_id = ? AND msg_id = ?');
    this.db.exec('BEGIN');
    try {
      for (const [cid, mid] of toDelete) del.run(cid, mid);
      this.db.exec('COMMIT');
    } catch (err) {
      this.db.exec('ROLLBACK');
      throw err;
    }
    return toDelete.length;
  }

  replaceXChatDomMessages(convId, messages) {
    const cid = String(convId);
    const delDom = this.db.prepare("DELETE FROM dm_messages WHERE conv_id = ? AND msg_id LIKE 'm:%'");
    const ins = this.db.prepare(`
      INSERT INTO dm_messages (conv_id, msg_id, timestamp_ms, payload)
      VALUES (?, ?, ?, ?)
      ON CONFLICT(conv_id, msg_id) DO UPDATE SET
        timestamp_ms = excluded.timestamp_ms,
        payload = excluded.payload
    `);
    this.db.exec('BEGIN');
    try {
      delDom.run(cid);
      for (const m of messages) {
        if (!m || !m.id) continue;
        ins.run(cid, String(m.id), Number(m.timestampMs) || 0, this.encode(m));
      }
      this.db.prepare(`
        DELETE FROM dm_messages WHERE conv_id = ? AND msg_id NOT IN (
          SELECT msg_id FROM dm_messages WHERE conv_id = ? ORDER BY timestamp_ms DESC LIMIT ?
        )
      `).run(cid, cid, DM_MSGS_PER_CONV_MAX);
      this.db.exec('COMMIT');
    } catch (err) {
      this.db.exec('ROLLBACK');
      throw err;
    }
  }

  getDmRestMessageStats(convId) {
    const cid = String(convId || '');
    const rows = this.db.prepare(
      "SELECT timestamp_ms, payload FROM dm_messages WHERE conv_id = ? AND msg_id NOT LIKE 'm:%' ORDER BY timestamp_ms DESC LIMIT 80"
    ).all(cid);
    let maxRestTs = 0;
    const recentTexts = new Set();
    for (const r of rows) {
      const ts = Number(r.timestamp_ms) || 0;
      if (ts > maxRestTs) maxRestTs = ts;
      const obj = this.decode(r.payload);
      const t = String(obj?.text || '').trim();
      if (t) recentTexts.add(t);
    }
    return { maxRestTs, recentTexts, restCount: rows.length };
  }

  markDmPushed(convId, sortTs) {
    this.db.prepare('UPDATE dm_conversations SET pushed_ts = ? WHERE conv_id = ?').run(Number(sortTs) || Date.now(), String(convId));
  }

  getDmConversation(convId) {
    const cid = String(convId || '').trim();
    if (!cid) return null;
    const row = this.db.prepare('SELECT payload FROM dm_conversations WHERE conv_id = ?').get(cid);
    return row ? this.decode(row.payload) : null;
  }

  markDmConversationRead(convId) {
    const cid = String(convId || '').trim();
    if (!cid) return;
    const existing = this.getDmConversation(cid);
    if (existing && existing.unread) {
      existing.unread = false;
      this.db.prepare('UPDATE dm_conversations SET payload = ? WHERE conv_id = ?').run(this.encode(existing), cid);
    }
  }

  deleteDmMessage(convId, msgId) {
    const cid = String(convId || '').trim();
    const mid = String(msgId || '').trim();
    if (!cid || !mid) return;
    this.db.prepare('DELETE FROM dm_messages WHERE conv_id = ? AND msg_id = ?').run(cid, mid);
  }

  getDmMessages(convId, limit = 120, beforeTs = 0) {
    const cid = String(convId);
    const cleanLimit = Math.max(1, Math.min(DM_MSGS_PER_CONV_MAX, Number(limit) || 120));
    const cleanBefore = Number(beforeTs) || 0;
    const rows = cleanBefore > 0
      ? this.db.prepare(
          'SELECT payload FROM dm_messages WHERE conv_id = ? AND timestamp_ms < ? ORDER BY timestamp_ms DESC LIMIT ?'
        ).all(cid, cleanBefore, cleanLimit)
      : this.db.prepare(
          'SELECT payload FROM dm_messages WHERE conv_id = ? ORDER BY timestamp_ms DESC LIMIT ?'
        ).all(cid, cleanLimit);
    const out = [];
    for (let i = rows.length - 1; i >= 0; i--) {
      const obj = this.decode(rows[i].payload);
      if (obj) out.push(obj);
    }
    return out;
  }

  getDmMessageCount(convId) {
    const row = this.db.prepare('SELECT COUNT(*) AS cnt FROM dm_messages WHERE conv_id = ?').get(String(convId));
    return row ? Number(row.cnt) : 0;
  }

  hasDmMessagesBefore(convId, beforeTs) {
    if (!beforeTs || beforeTs <= 0) return false;
    const row = this.db.prepare(
      'SELECT 1 AS has_row FROM dm_messages WHERE conv_id = ? AND timestamp_ms < ? LIMIT 1'
    ).get(String(convId), Number(beforeTs));
    return Boolean(row);
  }

  getDmSyncState(convId) {
    const row = this.db.prepare(
      'SELECT min_entry_id, max_entry_id, fully_synced, pages_fetched, updated_at FROM dm_conv_sync WHERE conv_id = ?'
    ).get(String(convId));
    if (!row) {
      return {
        minEntryId: '',
        maxEntryId: '',
        fullySynced: false,
        pagesFetched: 0,
        updatedAt: 0,
      };
    }
    return {
      minEntryId: String(row.min_entry_id || ''),
      maxEntryId: String(row.max_entry_id || ''),
      fullySynced: Number(row.fully_synced) === 1,
      pagesFetched: Number(row.pages_fetched) || 0,
      updatedAt: Number(row.updated_at) || 0,
    };
  }

  setDmSyncState(convId, patch = {}) {
    const cid = String(convId);
    const prev = this.getDmSyncState(cid);
    const minEntryId = patch.minEntryId !== undefined ? String(patch.minEntryId || '') : prev.minEntryId;
    const maxEntryId = patch.maxEntryId !== undefined ? String(patch.maxEntryId || '') : prev.maxEntryId;
    const fullySynced = patch.fullySynced !== undefined ? (patch.fullySynced ? 1 : 0) : (prev.fullySynced ? 1 : 0);
    const pagesFetched = patch.pagesFetched !== undefined ? Number(patch.pagesFetched) || 0 : prev.pagesFetched;
    const now = Date.now();
    this.db.prepare(`
      INSERT INTO dm_conv_sync (conv_id, min_entry_id, max_entry_id, fully_synced, pages_fetched, updated_at)
      VALUES (?, ?, ?, ?, ?, ?)
      ON CONFLICT(conv_id) DO UPDATE SET
        min_entry_id = excluded.min_entry_id,
        max_entry_id = excluded.max_entry_id,
        fully_synced = excluded.fully_synced,
        pages_fetched = excluded.pages_fetched,
        updated_at = excluded.updated_at
    `).run(cid, minEntryId, maxEntryId, fullySynced, pagesFetched, now);
    return this.getDmSyncState(cid);
  }

  upsertDmMessages(convId, messages) {
    const cid = String(convId);
    const ins = this.db.prepare(`
      INSERT INTO dm_messages (conv_id, msg_id, timestamp_ms, payload)
      VALUES (?, ?, ?, ?)
      ON CONFLICT(conv_id, msg_id) DO UPDATE SET
        timestamp_ms = excluded.timestamp_ms,
        payload = excluded.payload
    `);
    this.db.exec('BEGIN');
    try {
      for (const m of messages) {
        if (!m || !m.id) continue;
        ins.run(cid, String(m.id), Number(m.timestampMs) || 0, this.encode(m));
      }
      this.db.prepare(`
        DELETE FROM dm_messages WHERE conv_id = ? AND msg_id NOT IN (
          SELECT msg_id FROM dm_messages WHERE conv_id = ? ORDER BY timestamp_ms DESC LIMIT ?
        )
      `).run(cid, cid, DM_MSGS_PER_CONV_MAX);
      this.db.exec('COMMIT');
    } catch (err) {
      this.db.exec('ROLLBACK');
      throw err;
    }
  }

  // ── Profiles & Profile Tab Posts (300 profiles; own tabs up to 400 posts each) ──
  saveProfile(handle, profileData) {
    if (!handle) return;
    const hLower = String(handle).replace(/^@/, '').trim().toLowerCase();
    const profHandle = String(profileData?.handle || '').replace(/^@/, '').trim().toLowerCase();
    if (!hLower || (profHandle && profHandle !== hLower)) return;
    this.db.prepare(`
      INSERT INTO profiles (handle_lower, updated_at, payload) VALUES (?, ?, ?)
      ON CONFLICT(handle_lower) DO UPDATE SET updated_at = excluded.updated_at, payload = excluded.payload
    `).run(hLower, Date.now(), this.encode(profileData));
    this.db.prepare(`
      DELETE FROM profiles WHERE handle_lower NOT IN (
        SELECT handle_lower FROM profiles ORDER BY updated_at DESC LIMIT ?
      )
    `).run(PROFILES_MAX);
  }

  getProfile(handle) {
    if (!handle) return null;
    const hLower = String(handle).replace(/^@/, '').trim().toLowerCase();
    const row = this.db.prepare('SELECT updated_at, payload FROM profiles WHERE handle_lower = ?').get(hLower);
    if (!row) return null;
    const data = this.decode(row.payload);
    if (!data) return null;
    const storedHandle = String(data.handle || '').replace(/^@/, '').trim().toLowerCase();
    if (storedHandle && storedHandle !== hLower) {
      // Auto-evict poisoned cross-handle cache entry
      this.deleteProfileCache(hLower);
      return null;
    }
    return { updatedAt: Number(row.updated_at), data };
  }

  deleteProfileCache(handle) {
    const hLower = String(handle || '').replace(/^@/, '').trim().toLowerCase();
    if (!hLower) return;
    this.db.prepare('DELETE FROM profiles WHERE handle_lower = ?').run(hLower);
    this.db.prepare('DELETE FROM profile_tab_posts WHERE handle_lower = ?').run(hLower);
    this.db.prepare('DELETE FROM profile_tab_meta WHERE handle_lower = ?').run(hLower);
  }

  clearProfileTabCache(handle, tab) {
    const hLower = String(handle || '').replace(/^@/, '').trim().toLowerCase();
    if (!hLower) return;
    const cleanTab = Number(tab) || 0;
    this.db.prepare('DELETE FROM profile_tab_posts WHERE handle_lower = ? AND tab = ?').run(hLower, cleanTab);
    this.db.prepare('DELETE FROM profile_tab_meta WHERE handle_lower = ? AND tab = ?').run(hLower, cleanTab);
  }

  purgePoisonedProfiles() {
    try {
      const rows = this.db.prepare('SELECT handle_lower, payload FROM profiles').all();
      let purged = 0;
      for (const r of rows) {
        const data = this.decode(r.payload);
        const storedHandle = String(data?.handle || '').replace(/^@/, '').trim().toLowerCase();
        if (!data || (storedHandle && storedHandle !== String(r.handle_lower || '').toLowerCase())) {
          this.deleteProfileCache(r.handle_lower);
          purged++;
        }
      }
      return purged;
    } catch {
      return 0;
    }
  }

  patchProfileRelationship(handle, patch = {}) {
    const existing = this.getProfile(handle);
    if (!existing || !existing.data) return;
    const next = { ...existing.data };
    if (patch.isFollowing !== undefined) next.isFollowing = Boolean(patch.isFollowing);
    if (patch.isMuting !== undefined) next.isMuting = Boolean(patch.isMuting);
    if (patch.isBlocking !== undefined) next.isBlocking = Boolean(patch.isBlocking);
    this.saveProfile(handle, next);
  }

  getProfileTabPosts(handle, tab = 0, limit = 60, offset = 0) {
    const hLower = String(handle || '').replace(/^@/, '').trim().toLowerCase();
    if (!hLower) return [];
    const rows = this.db.prepare(
      'SELECT payload FROM profile_tab_posts WHERE handle_lower = ? AND tab = ? ORDER BY position ASC LIMIT ? OFFSET ?'
    ).all(hLower, Number(tab) || 0, Math.max(1, Math.min(OWN_PROFILE_TAB_MAX, limit)), Math.max(0, offset));
    const out = [];
    for (const r of rows) {
      const obj = this.decode(r.payload);
      if (obj) out.push(obj);
    }
    return out;
  }

  getProfileTabCount(handle, tab = 0) {
    const hLower = String(handle || '').replace(/^@/, '').trim().toLowerCase();
    if (!hLower) return 0;
    const row = this.db.prepare(
      'SELECT COUNT(*) AS cnt FROM profile_tab_posts WHERE handle_lower = ? AND tab = ?'
    ).get(hLower, Number(tab) || 0);
    return row ? Number(row.cnt) : 0;
  }

  getProfileTabMeta(handle, tab = 0) {
    const hLower = String(handle || '').replace(/^@/, '').trim().toLowerCase();
    if (!hLower) return { bottomCursor: '', updatedAt: 0 };
    const row = this.db.prepare(
      'SELECT bottom_cursor, updated_at FROM profile_tab_meta WHERE handle_lower = ? AND tab = ?'
    ).get(hLower, Number(tab) || 0);
    return row ? { bottomCursor: String(row.bottom_cursor || ''), updatedAt: Number(row.updated_at) || 0 } : { bottomCursor: '', updatedAt: 0 };
  }

  replaceProfileTabPosts(handle, tab, posts, bottomCursor = '', maxKeep = OWN_PROFILE_TAB_MAX) {
    const hLower = String(handle || '').replace(/^@/, '').trim().toLowerCase();
    if (!hLower) return;
    const cleanTab = Number(tab) || 0;
    const now = Date.now();
    const sliced = posts.slice(0, maxKeep);
    this.db.exec('BEGIN');
    try {
      this.db.prepare('DELETE FROM profile_tab_posts WHERE handle_lower = ? AND tab = ?').run(hLower, cleanTab);
      const ins = this.db.prepare(`
        INSERT INTO profile_tab_posts (handle_lower, tab, post_id, position, created_at_ms, updated_at, payload)
        VALUES (?, ?, ?, ?, ?, ?, ?)
      `);
      for (let i = 0; i < sliced.length; i++) {
        const p = sliced[i];
        if (!p || !p.id) continue;
        ins.run(hLower, cleanTab, String(p.id), i, Number(p.createdAtMs) || 0, now, this.encode(p));
      }
      this.db.prepare(`
        INSERT INTO profile_tab_meta (handle_lower, tab, bottom_cursor, updated_at)
        VALUES (?, ?, ?, ?)
        ON CONFLICT(handle_lower, tab) DO UPDATE SET
          bottom_cursor = CASE WHEN excluded.bottom_cursor != '' THEN excluded.bottom_cursor ELSE profile_tab_meta.bottom_cursor END,
          updated_at = excluded.updated_at
      `).run(hLower, cleanTab, String(bottomCursor || ''), now);
      // Trim old profile tab caches beyond PROFILES_MAX handles
      this.db.prepare(`
        DELETE FROM profile_tab_posts WHERE handle_lower NOT IN (
          SELECT handle_lower FROM profile_tab_meta ORDER BY updated_at DESC LIMIT ?
        )
      `).run(PROFILES_MAX);
      this.db.prepare(`
        DELETE FROM profile_tab_meta WHERE handle_lower NOT IN (
          SELECT handle_lower FROM profile_tab_meta ORDER BY updated_at DESC LIMIT ?
        )
      `).run(PROFILES_MAX);
      this.db.exec('COMMIT');
    } catch (err) {
      this.db.exec('ROLLBACK');
      throw err;
    }
  }

  // ── Threads (auto-trimmed to 300 most recent) ───────────────────────
  saveThread(tweetId, threadPayload) {
    if (!tweetId) return;
    this.db.prepare(`
      INSERT INTO threads (tweet_id, updated_at, payload) VALUES (?, ?, ?)
      ON CONFLICT(tweet_id) DO UPDATE SET updated_at = excluded.updated_at, payload = excluded.payload
    `).run(String(tweetId), Date.now(), this.encode(threadPayload));
    this.db.prepare(`
      DELETE FROM threads WHERE tweet_id NOT IN (
        SELECT tweet_id FROM threads ORDER BY updated_at DESC LIMIT ?
      )
    `).run(THREADS_MAX);
  }

  getThread(tweetId) {
    if (!tweetId) return null;
    const row = this.db.prepare('SELECT updated_at, payload FROM threads WHERE tweet_id = ?').get(String(tweetId));
    if (!row) return null;
    const data = this.decode(row.payload);
    return data ? { updatedAt: Number(row.updated_at), data } : null;
  }

  invalidateThread(tweetId) {
    if (!tweetId) return;
    this.db.prepare('DELETE FROM threads WHERE tweet_id = ?').run(String(tweetId));
  }

  updateCachedPostMutation(tweetId, patch = {}) {
    const id = String(tweetId || '').trim();
    if (!id) return;
    const applyPatch = (post) => {
      if (!post || String(post.id || '') !== id) return false;
      let changed = false;
      if (patch.liked !== undefined && Boolean(post.liked) !== Boolean(patch.liked)) {
        post.liked = Boolean(patch.liked);
        changed = true;
      }
      if (patch.reposted !== undefined && Boolean(post.reposted) !== Boolean(patch.reposted)) {
        post.reposted = Boolean(patch.reposted);
        changed = true;
      }
      if (patch.bookmarked !== undefined && Boolean(post.bookmarked) !== Boolean(patch.bookmarked)) {
        post.bookmarked = Boolean(patch.bookmarked);
        changed = true;
      }
      return changed;
    };

    try {
      const feedRows = this.db.prepare('SELECT tab, post_id, payload FROM feed_posts WHERE post_id = ?').all(id);
      for (const r of feedRows) {
        const obj = this.decode(r.payload);
        if (obj && applyPatch(obj)) {
          this.db.prepare('UPDATE feed_posts SET payload = ? WHERE tab = ? AND post_id = ?').run(this.encode(obj), r.tab, r.post_id);
        }
      }
      const profRows = this.db.prepare('SELECT handle_lower, tab, post_id, payload FROM profile_tab_posts WHERE post_id = ?').all(id);
      for (const r of profRows) {
        const obj = this.decode(r.payload);
        if (obj && applyPatch(obj)) {
          this.db.prepare('UPDATE profile_tab_posts SET payload = ? WHERE handle_lower = ? AND tab = ? AND post_id = ?')
            .run(this.encode(obj), r.handle_lower, r.tab, r.post_id);
        }
      }
      const threadRow = this.db.prepare('SELECT tweet_id, payload FROM threads WHERE tweet_id = ?').get(id);
      if (threadRow) {
        const th = this.decode(threadRow.payload);
        if (th && th.focal && applyPatch(th.focal)) {
          this.db.prepare('UPDATE threads SET payload = ? WHERE tweet_id = ?').run(this.encode(th), id);
        }
      }
    } catch {}
  }

  deleteCachedPostById(tweetId) {
    const id = String(tweetId || '').trim();
    if (!id) return;
    try {
      this.db.prepare('DELETE FROM feed_posts WHERE post_id = ?').run(id);
      this.db.prepare('DELETE FROM profile_tab_posts WHERE post_id = ?').run(id);
      this.db.prepare('DELETE FROM threads WHERE tweet_id = ?').run(id);
    } catch {}
  }

  pruneCachedPostsByHandle(handle) {
    const hLower = String(handle || '').replace(/^@/, '').trim().toLowerCase();
    if (!hLower) return;
    try {
      const feedRows = this.db.prepare('SELECT tab, post_id, payload FROM feed_posts').all();
      const delFeed = this.db.prepare('DELETE FROM feed_posts WHERE tab = ? AND post_id = ?');
      this.db.exec('BEGIN');
      try {
        for (const r of feedRows) {
          const obj = this.decode(r.payload);
          if (obj && String(obj.handle || '').toLowerCase() === hLower) {
            delFeed.run(r.tab, r.post_id);
          }
        }
        this.db.exec('COMMIT');
      } catch (err) {
        this.db.exec('ROLLBACK');
        throw err;
      }
    } catch {}
  }

  getThreadsCount() {
    const row = this.db.prepare('SELECT COUNT(*) AS cnt FROM threads').get();
    return row ? Number(row.cnt) : 0;
  }

  getProfilesCount() {
    const row = this.db.prepare('SELECT COUNT(*) AS cnt FROM profiles').get();
    return row ? Number(row.cnt) : 0;
  }

  // ── Cloud Browser Translation Cache (auto-trimmed to 4,000 entries) ──
  getTranslation(textHash, targetLang) {
    if (!textHash || !targetLang) return null;
    const row = this.db.prepare(
      'SELECT tweet_id, source_lang, translated_text, same_language, updated_at FROM translations WHERE text_hash = ? AND target_lang = ?'
    ).get(String(textHash), String(targetLang));
    if (!row) return null;
    return {
      tweetId: String(row.tweet_id || ''),
      sourceLang: String(row.source_lang || ''),
      translatedText: String(row.translated_text || ''),
      sameLanguage: Number(row.same_language) === 1,
      updatedAt: Number(row.updated_at) || 0,
    };
  }

  getTranslationByTweetId(tweetId, targetLang) {
    if (!tweetId || !targetLang) return null;
    const row = this.db.prepare(
      'SELECT text_hash, source_lang, translated_text, same_language, updated_at FROM translations WHERE tweet_id = ? AND target_lang = ? ORDER BY updated_at DESC LIMIT 1'
    ).get(String(tweetId), String(targetLang));
    if (!row) return null;
    return {
      textHash: String(row.text_hash || ''),
      sourceLang: String(row.source_lang || ''),
      translatedText: String(row.translated_text || ''),
      sameLanguage: Number(row.same_language) === 1,
      updatedAt: Number(row.updated_at) || 0,
    };
  }

  saveTranslation(textHash, targetLang, tweetId, sourceLang, translatedText, sameLanguage = false) {
    if (!textHash || !targetLang) return;
    this.db.prepare(`
      INSERT INTO translations (text_hash, target_lang, tweet_id, source_lang, translated_text, same_language, updated_at)
      VALUES (?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(text_hash, target_lang) DO UPDATE SET
        tweet_id = CASE WHEN excluded.tweet_id != '' THEN excluded.tweet_id ELSE translations.tweet_id END,
        source_lang = excluded.source_lang,
        translated_text = excluded.translated_text,
        same_language = excluded.same_language,
        updated_at = excluded.updated_at
    `).run(
      String(textHash),
      String(targetLang),
      String(tweetId || ''),
      String(sourceLang || ''),
      String(translatedText || ''),
      sameLanguage ? 1 : 0,
      Date.now()
    );
    this.db.prepare(`
      DELETE FROM translations WHERE rowid NOT IN (
        SELECT rowid FROM translations ORDER BY updated_at DESC LIMIT ?
      )
    `).run(TRANSLATIONS_MAX);
  }

  getTranslationsCount() {
    const row = this.db.prepare('SELECT COUNT(*) AS cnt FROM translations').get();
    return row ? Number(row.cnt) : 0;
  }

  findCachedPostBody(tweetId) {
    const cleanId = String(tweetId || '').replace(/[^0-9]/g, '');
    if (!cleanId) return '';
    const f = this.db.prepare('SELECT payload FROM feed_posts WHERE post_id = ? LIMIT 1').get(cleanId);
    if (f) {
      const p = this.decode(f.payload);
      if (p && p.body) return String(p.body);
    }
    const th = this.getThread(cleanId);
    if (th && th.data && th.data.focal && th.data.focal.body) {
      return String(th.data.focal.body);
    }
    const pr = this.db.prepare('SELECT payload FROM profile_tab_posts WHERE post_id = ? LIMIT 1').get(cleanId);
    if (pr) {
      const p = this.decode(pr.payload);
      if (p && p.body) return String(p.body);
    }
    return '';
  }

  // ── Official Explore / Default Search Page Cache ────────────────────
  getExploreCache(tab = 'for_you') {
    const cleanTab = String(tab || 'for_you').toLowerCase().trim() || 'for_you';
    const row = this.db.prepare('SELECT updated_at, payload FROM explore_cache WHERE tab = ?').get(cleanTab);
    if (!row) return null;
    const data = this.decode(row.payload);
    return data ? { updatedAt: Number(row.updated_at) || 0, data } : null;
  }

  saveExploreCache(tab, payload) {
    const cleanTab = String(tab || 'for_you').toLowerCase().trim() || 'for_you';
    this.db.prepare(`
      INSERT INTO explore_cache (tab, updated_at, payload) VALUES (?, ?, ?)
      ON CONFLICT(tab) DO UPDATE SET updated_at = excluded.updated_at, payload = excluded.payload
    `).run(cleanTab, Date.now(), this.encode(payload));
    this.db.prepare(`
      DELETE FROM explore_cache WHERE tab NOT IN (
        SELECT tab FROM explore_cache ORDER BY updated_at DESC LIMIT ?
      )
    `).run(EXPLORE_TABS_MAX);
  }

  // ── Push Log (auto-trimmed to 500 most recent) ──────────────────────
  logPush(kind, title, ok, detail) {
    this.db.prepare(
      'INSERT INTO push_log (created_at, kind, title, ok, detail) VALUES (?, ?, ?, ?, ?)'
    ).run(Date.now(), String(kind), String(title).slice(0, 120), ok ? 1 : 0, String(detail || '').slice(0, 240));
    this.db.prepare(
      'DELETE FROM push_log WHERE id NOT IN (SELECT id FROM push_log ORDER BY id DESC LIMIT ?)'
    ).run(PUSH_LOG_MAX);
  }

  getRecentPushLogs(limit = 20) {
    return this.db.prepare(
      'SELECT created_at, kind, title, ok, detail FROM push_log ORDER BY id DESC LIMIT ?'
    ).all(Math.max(1, Math.min(PUSH_LOG_MAX, limit)));
  }

  getDbSizeBytes() {
    let total = 0;
    for (const suffix of ['', '-wal', '-shm']) {
      try {
        total += statSync(this.dbPath + suffix).size;
      } catch {}
    }
    return total;
  }

  enforceStorageBudget(maxBytes = DB_MAX_BYTES_GUARD) {
    try {
      this.db.exec('PRAGMA wal_checkpoint(TRUNCATE);');
    } catch {}
    let size = this.getDbSizeBytes();
    if (size <= maxBytes) return size;
    // Emergency prune if database ever grows near 1 GB
    try {
      this.db.prepare('DELETE FROM threads WHERE tweet_id NOT IN (SELECT tweet_id FROM threads ORDER BY updated_at DESC LIMIT 100)').run();
      this.db.prepare('DELETE FROM feed_posts WHERE tab = 0 AND position >= 2000').run();
      this.db.prepare('DELETE FROM feed_posts WHERE tab = 1 AND position >= 2000').run();
      this.db.exec('PRAGMA incremental_vacuum;');
      this.db.exec('PRAGMA wal_checkpoint(TRUNCATE);');
    } catch {}
    return this.getDbSizeBytes();
  }

  close() {
    try { this.db.close(); } catch {}
  }
}
