import crypto from 'node:crypto';
import { existsSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { BridgeStore } from './store.mjs';
import { XBridgeEngine, probeXCookiesIdentity } from './xEngine.mjs';

const MAX_ACCOUNTS = 8;
const QID_USERINFO_TTL_MS = 60 * 1000;

export function normalizeAccountId(raw) {
  const clean = String(raw || '')
    .trim()
    .replace(/^@+/, '')
    .toLowerCase()
    .replace(/[^a-z0-9_.-]/g, '');
  if (!clean || clean === '.' || clean === '..') return '';
  return clean.slice(0, 32);
}

/**
 * Coordinates Playwright Firefox instances across multiple isolated X accounts so at most ONE
 * headless Firefox process is active at a time (saving ~350-450 MB RAM per additional account),
 * while pure HTTP GraphQL fast-path traffic stays 100% concurrent and isolated per account!
 */
export class SharedBrowserCoordinator {
  constructor() {
    this.activeOwner = '';
    this.closeActiveFn = null;
    this.chain = Promise.resolve();
  }

  acquireFor(ownerId, closeFn) {
    const run = async () => {
      if (this.activeOwner && this.activeOwner !== ownerId && typeof this.closeActiveFn === 'function') {
        try {
          await this.closeActiveFn();
        } catch {}
      }
      this.activeOwner = ownerId;
      this.closeActiveFn = closeFn;
    };
    const next = this.chain.then(run, run);
    this.chain = next.catch(() => {});
    return next;
  }

  releaseIfOwner(ownerId) {
    if (this.activeOwner === ownerId) {
      this.activeOwner = '';
      this.closeActiveFn = null;
    }
  }
}

/**
 * Multi-account isolation manager for Qwitter Private Relay Server (VPS).
 * - Preserves existing `/data/bridge.sqlite` + `/data/firefox-profile` as the legacy primary account (zero data loss).
 * - Isolates each additional X account (`2..N`) into `/data/accounts/<accountId>/` with its own SQLite DB,
 *   cookies, feed/notification/DM/profile cache, and Firefox E2EE profile.
 * - Shares VPS-wide owner state (QID tokens, Q Push config, translation cache) on `rootStore`.
 */
export class AccountManager {
  constructor(dataDir, engineOpts = {}) {
    this.dataDir = dataDir;
    this.accountsRootDir = join(dataDir, 'accounts');
    this.registryPath = join(dataDir, 'accounts.json');
    this.engineOpts = { ...engineOpts };

    mkdirSync(dataDir, { recursive: true });
    mkdirSync(this.accountsRootDir, { recursive: true });

    this.rootStore = new BridgeStore(dataDir);
    this.browserCoordinator = new SharedBrowserCoordinator();
    this.stores = new Map();
    this.engines = new Map();
    this.qidVerifyCache = new Map();
    this.healIdentitiesPromise = null;
    this.lastIdentityHealAt = 0;
    this.maintenanceTimer = null;
    this.maintenanceStartupTimer = null;

    this.registry = this.loadOrBootstrapRegistry();
    this.rootEngine = this.createEngineForEntry(
      this.registry.accounts.find((a) => a.legacyRoot) || { id: 'primary', legacyRoot: true },
      this.rootStore
    );

    // Pre-instantiate engines for registered accounts (lightweight: no Firefox launched until needed!)
    for (const acc of this.registry.accounts) {
      this.ensureAccountEngine(acc.id);
    }
  }

  loadOrBootstrapRegistry() {
    if (existsSync(this.registryPath)) {
      try {
        const parsed = JSON.parse(readFileSync(this.registryPath, 'utf8'));
        if (parsed && Array.isArray(parsed.accounts)) {
          const cleanAccounts = parsed.accounts
            .filter((a) => a && normalizeAccountId(a.id))
            .map((a) => ({
              id: normalizeAccountId(a.id),
              handle: String(a.handle || '').replace(/^@/, '').trim(),
              name: String(a.name || '').trim(),
              avatar: String(a.avatar || '').trim(),
              userId: String(a.userId || '').trim(),
              legacyRoot: Boolean(a.legacyRoot),
              addedAt: Number(a.addedAt) || Date.now(),
              lastUsedAt: Number(a.lastUsedAt) || Date.now(),
            }));
          const def = normalizeAccountId(parsed.defaultAccountId);
          const validDef = cleanAccounts.some((a) => a.id === def)
            ? def
            : (cleanAccounts[0]?.id || '');
          return { defaultAccountId: validDef, accounts: cleanAccounts };
        }
      } catch {}
    }

    // Bootstrap from legacy single-account rootStore if already signed in
    const meta = this.rootStore.getSessionMeta();
    const cookies = this.rootStore.getCookies();
    const hasAuth = Boolean(meta.signedIn || cookies.some((c) => c && c.name === 'auth_token' && c.value));
    if (hasAuth) {
      const twidCookie = cookies.find((c) => c && c.name === 'twid' && c.value);
      const twidMatch = twidCookie ? decodeURIComponent(String(twidCookie.value)).match(/(\d{3,24})/) : null;
      const userId = String(meta.userId || (twidMatch ? twidMatch[1] : '')).trim();
      const handle = String(meta.handle || '').replace(/^@/, '').trim();
      const id = normalizeAccountId(handle) || (userId ? `uid_${userId}` : 'primary');
      const reg = {
        defaultAccountId: id,
        accounts: [
          {
            id,
            handle,
            name: String(meta.name || '').trim(),
            avatar: String(meta.avatar || '').trim(),
            userId,
            legacyRoot: true,
            addedAt: Number(meta.syncedAt) || Date.now(),
            lastUsedAt: Date.now(),
          },
        ],
      };
      this.saveRegistry(reg);
      return reg;
    }

    const empty = { defaultAccountId: '', accounts: [] };
    this.saveRegistry(empty);
    return empty;
  }

  saveRegistry(reg = this.registry) {
    this.registry = reg;
    const tmpPath = `${this.registryPath}.tmp`;
    writeFileSync(tmpPath, JSON.stringify(reg, null, 2), 'utf8');
    renameSync(tmpPath, this.registryPath);
  }

  getRootStore() {
    return this.rootStore;
  }

  createEngineForEntry(entry, accountStore) {
    const id = entry.id;
    const engine = new XBridgeEngine(accountStore, {
      ...this.engineOpts,
      accountId: id,
      sharedStore: this.rootStore,
      browserCoordinator: this.browserCoordinator,
      onSessionIdentityUpdated: (meta) => {
        this.syncRegistryEntryFromMeta(engine.accountId, meta);
      },
      onCloudLoginFinalize: async ({ cookies, identity, addAccount }) => {
        return await this.upsertAccountFromCookies({
          cookies,
          handleHint: identity?.handle || '',
          nameHint: identity?.name || '',
          avatarHint: identity?.avatar || '',
          userIdHint: identity?.userId || '',
          setDefault: true,
          mode: addAccount === false ? 'replace' : 'add',
        });
      },
    });
    this.stores.set(id, accountStore);
    this.engines.set(id, engine);
    return engine;
  }

  syncRegistryEntryFromMeta(accountId, meta) {
    if (!meta || !accountId) return;
    const entry = this.registry.accounts.find((a) => a.id === accountId);
    if (!entry) return;
    let changed = false;
    const cleanHandle = String(meta.handle || '').replace(/^@/, '').trim();
    if (cleanHandle && entry.handle !== cleanHandle) {
      entry.handle = cleanHandle;
      changed = true;
    }
    if (meta.name && entry.name !== meta.name) {
      entry.name = String(meta.name).trim();
      changed = true;
    }
    if (meta.avatar && entry.avatar !== meta.avatar) {
      entry.avatar = String(meta.avatar).trim();
      changed = true;
    }
    if (meta.userId && entry.userId !== meta.userId) {
      entry.userId = String(meta.userId).trim();
      changed = true;
    }
    if (changed) {
      this.saveRegistry();
    }
  }

  ensureAccountEngine(accountId) {
    const cleanId = normalizeAccountId(accountId);
    if (!cleanId) return this.rootEngine;
    if (this.engines.has(cleanId)) {
      return this.engines.get(cleanId);
    }
    const entry = this.registry.accounts.find((a) => a.id === cleanId);
    if (!entry) {
      throw new Error('account_not_found');
    }
    if (entry.legacyRoot) {
      this.stores.set(cleanId, this.rootStore);
      this.engines.set(cleanId, this.rootEngine);
      return this.rootEngine;
    }
    const dir = join(this.accountsRootDir, cleanId);
    mkdirSync(dir, { recursive: true });
    const store = new BridgeStore(dir);
    return this.createEngineForEntry(entry, store);
  }

  findAccountEntry(idOrHandle) {
    const clean = normalizeAccountId(idOrHandle);
    if (!clean) return null;
    return (
      this.registry.accounts.find((a) => a.id === clean) ||
      this.registry.accounts.find((a) => a.handle && a.handle.toLowerCase() === clean) ||
      this.registry.accounts.find((a) => a.userId && (`uid_${a.userId}` === clean || a.userId === clean)) ||
      null
    );
  }

  /**
   * Strict per-request account isolation resolver:
   * - If caller passes `X-Qwitter-Account` / `?account=`, MUST match a registered account or throw `account_not_found`.
   * - If omitted, uses the default active account (or `rootEngine` if no account is signed in yet).
   */
  resolveEngine(requestedAccount = '') {
    const cleanReq = String(requestedAccount || '').trim().replace(/^@+/, '');
    if (cleanReq) {
      const entry = this.findAccountEntry(cleanReq);
      if (!entry) {
        throw new Error('account_not_found');
      }
      return this.ensureAccountEngine(entry.id);
    }
    if (this.registry.defaultAccountId) {
      const entry = this.findAccountEntry(this.registry.defaultAccountId);
      if (entry) {
        return this.ensureAccountEngine(entry.id);
      }
    }
    if (this.registry.accounts.length > 0) {
      return this.ensureAccountEngine(this.registry.accounts[0].id);
    }
    return this.rootEngine;
  }

  getActiveAccountId(requestedAccount = '') {
    const cleanReq = String(requestedAccount || '').trim().replace(/^@+/, '');
    if (cleanReq) {
      const entry = this.findAccountEntry(cleanReq);
      return entry ? entry.id : '';
    }
    return this.registry.defaultAccountId || this.registry.accounts[0]?.id || '';
  }

  getCloudLoginEngine() {
    // Cloud login runs in an isolated vanilla Firefox context and delegates finalization to AccountManager
    return this.rootEngine;
  }

  hasAccountsNeedingIdentityHeal() {
    for (const entry of this.registry.accounts) {
      if (!entry.handle || !entry.name || entry.id.startsWith('uid_')) {
        return true;
      }
      try {
        const eng = this.ensureAccountEngine(entry.id);
        const meta = eng.store.getSessionMeta();
        if (!meta.handle || !meta.name) return true;
      } catch {}
    }
    return false;
  }

  async healMissingAccountIdentities({ force = false } = {}) {
    if (!force && !this.hasAccountsNeedingIdentityHeal()) {
      return false;
    }
    if (!force && Date.now() - this.lastIdentityHealAt < 20_000) {
      return false;
    }
    if (this.healIdentitiesPromise) {
      return this.healIdentitiesPromise;
    }
    this.healIdentitiesPromise = (async () => {
      this.lastIdentityHealAt = Date.now();
      const probeFn = typeof this.engineOpts.probeIdentity === 'function'
        ? this.engineOpts.probeIdentity
        : probeXCookiesIdentity;
      let anyChanged = false;
      let schedulerNeedsSync = false;

      for (const entry of this.registry.accounts.slice()) {
        let eng;
        try {
          eng = this.ensureAccountEngine(entry.id);
        } catch {
          continue;
        }
        const curMeta = eng.store.getSessionMeta();
        const needsHeal = force || !entry.handle || !entry.name || entry.id.startsWith('uid_') || !curMeta.handle || !curMeta.name;
        if (!needsHeal) continue;

        const cookies = eng.store.getCookies();
        if (!cookies.some((c) => c && c.name === 'auth_token' && c.value)) continue;

        const probed = await probeFn(cookies, this.engineOpts.upstreamProxy || '').catch(() => null);
        if (!probed || (!probed.handle && !probed.name && !probed.avatar && !probed.userId)) continue;

        const patch = { signedIn: true, lastVerifiedAt: Date.now() };
        if (probed.handle) patch.handle = probed.handle;
        if (probed.name) patch.name = probed.name;
        if (probed.avatar && (!curMeta.avatar || curMeta.avatar.includes('_normal.'))) patch.avatar = probed.avatar;
        if (probed.userId) patch.userId = probed.userId;
        eng.store.setSessionMeta(patch);

        const nextMeta = eng.store.getSessionMeta();
        if (nextMeta.handle && entry.handle !== nextMeta.handle) {
          entry.handle = nextMeta.handle;
          anyChanged = true;
        }
        if (nextMeta.name && entry.name !== nextMeta.name) {
          entry.name = nextMeta.name;
          anyChanged = true;
        }
        if (nextMeta.avatar && entry.avatar !== nextMeta.avatar) {
          entry.avatar = nextMeta.avatar;
          anyChanged = true;
        }
        if (nextMeta.userId && entry.userId !== nextMeta.userId) {
          entry.userId = nextMeta.userId;
          anyChanged = true;
        }

        // Upgrade temporary `uid_<numeric>` accountId to real normalized handle (e.g. `qlymail`)
        // while keeping `findAccountEntry("uid_<numeric>")` backward-compatible via `entry.userId`!
        if (entry.id.startsWith('uid_') && entry.handle) {
          const nextId = normalizeAccountId(entry.handle);
          const oldId = entry.id;
          if (nextId && nextId !== oldId && !this.registry.accounts.some((a) => a.id === nextId)) {
            if (entry.legacyRoot) {
              this.stores.delete(oldId);
              this.engines.delete(oldId);
              entry.id = nextId;
              this.rootEngine.accountId = nextId;
              this.stores.set(nextId, this.rootStore);
              this.engines.set(nextId, this.rootEngine);
              if (this.registry.defaultAccountId === oldId) {
                this.registry.defaultAccountId = nextId;
              }
              anyChanged = true;
              schedulerNeedsSync = true;
            } else {
              const oldDir = join(this.accountsRootDir, oldId);
              const newDir = join(this.accountsRootDir, nextId);
              if (!existsSync(newDir)) {
                eng.stopSchedulers();
                await eng.closeBrowser().catch(() => {});
                this.browserCoordinator.releaseIfOwner(oldId);
                try { eng.store.close(); } catch {}
                this.stores.delete(oldId);
                this.engines.delete(oldId);
                try {
                  renameSync(oldDir, newDir);
                  entry.id = nextId;
                  if (this.registry.defaultAccountId === oldId) {
                    this.registry.defaultAccountId = nextId;
                  }
                  this.saveRegistry();
                  this.ensureAccountEngine(nextId);
                  anyChanged = true;
                  schedulerNeedsSync = true;
                } catch {
                  // Roll back map registration if rename failed
                  this.ensureAccountEngine(oldId);
                }
              }
            }
          }
        }
      }

      if (anyChanged) {
        this.saveRegistry();
      }
      if (schedulerNeedsSync) {
        this.syncActiveScheduler();
      }
      return anyChanged;
    })().finally(() => {
      this.healIdentitiesPromise = null;
    });
    return this.healIdentitiesPromise;
  }

  startSchedulers() {
    this.syncActiveScheduler();
    if (this.hasAccountsNeedingIdentityHeal()) {
      this.healMissingAccountIdentities().catch(() => {});
    }
    if (this.maintenanceStartupTimer) clearTimeout(this.maintenanceStartupTimer);
    if (this.maintenanceTimer) clearInterval(this.maintenanceTimer);
    // Global maintenance across ALL accounts (default AND non-default):
    // truncates SQLite WAL files and enforces idle Firefox sleep / RSS caps everywhere.
    this.maintenanceStartupTimer = setTimeout(() => {
      this.maintenanceStartupTimer = null;
      this.runGlobalMaintenance().catch(() => {});
    }, 5000);
    this.maintenanceTimer = setInterval(() => {
      this.runGlobalMaintenance().catch(() => {});
    }, 60 * 1000);
  }

  async runGlobalMaintenance(opts = {}) {
    const seenEngines = new Set();
    const seenStores = new Set();
    const allEngines = [...this.engines.values(), this.rootEngine];
    for (const eng of allEngines) {
      if (!eng || seenEngines.has(eng)) continue;
      seenEngines.add(eng);
      if (eng.store) seenStores.add(eng.store);
      await eng.runMemoryWatchdog(opts).catch(() => {});
    }
    const allStores = [...this.stores.values(), this.rootStore];
    for (const st of allStores) {
      if (!st || seenStores.has(st)) continue;
      seenStores.add(st);
      try {
        st.enforceStorageBudget();
      } catch {}
    }
  }

  syncActiveScheduler() {
    const defId = this.registry.defaultAccountId || this.registry.accounts[0]?.id || '';
    for (const [id, eng] of this.engines.entries()) {
      if (id === defId) {
        eng.startSchedulers();
      } else {
        eng.stopSchedulers();
      }
    }
    if (!defId) {
      this.rootEngine.startSchedulers();
    }
  }

  listAccounts() {
    const out = [];
    for (const entry of this.registry.accounts) {
      let signedIn = false;
      let e2eeUnlocked = false;
      let feedCount = 0;
      let dmCount = 0;
      let meta = null;
      try {
        const eng = this.ensureAccountEngine(entry.id);
        meta = eng.store.getSessionMeta();
        signedIn = Boolean(meta.signedIn && eng.store.getCookies().some((c) => c && c.name === 'auth_token' && c.value));
        e2eeUnlocked = eng.isXChatUnlocked();
        feedCount = eng.store.getFeedCount(0) + eng.store.getFeedCount(1);
        dmCount = eng.store.getDmConversations(200).length;
      } catch {}
      out.push({
        accountId: entry.id,
        handle: (meta?.handle || entry.handle || '').replace(/^@/, ''),
        name: meta?.name || entry.name || '',
        avatar: meta?.avatar || entry.avatar || '',
        userId: meta?.userId || entry.userId || '',
        signedIn,
        e2eeUnlocked,
        isDefault: entry.id === this.registry.defaultAccountId,
        addedAt: entry.addedAt || 0,
        lastUsedAt: entry.lastUsedAt || 0,
        feedCount,
        dmCount,
      });
    }
    return {
      defaultAccountId: this.registry.defaultAccountId || '',
      accounts: out,
    };
  }

  switchDefaultAccount(idOrHandle) {
    const entry = this.findAccountEntry(idOrHandle);
    if (!entry) {
      throw new Error('account_not_found');
    }
    this.registry.defaultAccountId = entry.id;
    entry.lastUsedAt = Date.now();
    this.saveRegistry();
    this.syncActiveScheduler();
    const eng = this.ensureAccountEngine(entry.id);
    return {
      ok: true,
      accountId: entry.id,
      defaultAccountId: entry.id,
      session: eng.store.getSessionMeta(),
      status: eng.getStatus(),
      accounts: this.listAccounts().accounts,
    };
  }

  async upsertAccountFromCookies({
    cookies = [],
    handleHint = '',
    nameHint = '',
    avatarHint = '',
    userIdHint = '',
    setDefault = true,
    mode = 'add',
  } = {}) {
    if (!Array.isArray(cookies) || cookies.length === 0) {
      throw new Error('missing_cookies');
    }
    const cleanCookies = cookies
      .filter((c) => c && c.name && c.value && c.name !== '__cf_bm')
      .map((c) => ({
        name: String(c.name),
        value: String(c.value),
        domain: c.domain || '.x.com',
        path: c.path || '/',
        httpOnly: Boolean(c.httpOnly),
        secure: c.secure !== false,
        sameSite: c.sameSite || 'None',
      }));
    if (!cleanCookies.some((c) => c.name === 'auth_token' && c.value)) {
      throw new Error('missing_auth_token_cookie');
    }

    // Identify the true X account owner of the incoming cookies WITHOUT touching any existing account!
    const probeFn = typeof this.engineOpts.probeIdentity === 'function'
      ? this.engineOpts.probeIdentity
      : probeXCookiesIdentity;
    const probed = await probeFn(cleanCookies, this.engineOpts.upstreamProxy || '').catch(() => ({}));
    const resolvedHandle = String(probed.handle || handleHint || '').replace(/^@/, '').trim();
    const resolvedUserId = String(probed.userId || userIdHint || '').trim();
    const resolvedName = String(probed.name || nameHint || '').trim();
    const resolvedAvatar = String(probed.avatar || avatarHint || '').trim();

    // Match existing account by userId first (immune to handle rename), then handle, then incoming auth_token
    let existing =
      (resolvedUserId && this.registry.accounts.find((a) => a.userId && a.userId === resolvedUserId)) ||
      (resolvedHandle && this.registry.accounts.find((a) => a.handle && a.handle.toLowerCase() === resolvedHandle.toLowerCase())) ||
      null;

    // Also detect if an existing account has the exact same auth_token or was a placeholder 'primary' without handle
    const incomingAuth = cleanCookies.find((c) => c.name === 'auth_token')?.value || '';
    if (!existing && incomingAuth) {
      for (const acc of this.registry.accounts) {
        try {
          const eng = this.ensureAccountEngine(acc.id);
          const curAuth = eng.store.getCookies().find((c) => c && c.name === 'auth_token')?.value || '';
          if (curAuth && curAuth === incomingAuth) {
            existing = acc;
            break;
          }
        } catch {}
      }
    }

    let targetEntry = existing;
    if (!targetEntry) {
      if (this.registry.accounts.length >= MAX_ACCOUNTS) {
        throw new Error('max_accounts_reached');
      }
      const baseId =
        normalizeAccountId(resolvedHandle) ||
        (resolvedUserId ? `uid_${resolvedUserId}` : `acc_${Date.now().toString(36)}`);
      let candidateId = baseId;
      let suffix = 2;
      while (this.registry.accounts.some((a) => a.id === candidateId)) {
        candidateId = `${baseId.slice(0, 28)}_${suffix++}`;
      }
      const useLegacyRoot =
        this.registry.accounts.length === 0 ||
        !this.registry.accounts.some((a) => a.legacyRoot);

      targetEntry = {
        id: candidateId,
        handle: resolvedHandle,
        name: resolvedName,
        avatar: resolvedAvatar,
        userId: resolvedUserId,
        legacyRoot: useLegacyRoot,
        addedAt: Date.now(),
        lastUsedAt: Date.now(),
      };
      this.registry.accounts.push(targetEntry);
      if (useLegacyRoot && this.rootEngine) {
        this.rootEngine.accountId = candidateId;
      }
    } else {
      if (resolvedHandle) targetEntry.handle = resolvedHandle;
      if (resolvedName) targetEntry.name = resolvedName;
      if (resolvedAvatar) targetEntry.avatar = resolvedAvatar;
      if (resolvedUserId) targetEntry.userId = resolvedUserId;
      targetEntry.lastUsedAt = Date.now();
    }

    if (setDefault !== false || !this.registry.defaultAccountId) {
      this.registry.defaultAccountId = targetEntry.id;
    }
    this.saveRegistry();

    const engine = this.ensureAccountEngine(targetEntry.id);
    const syncResult = await engine.syncSession({
      cookies: cleanCookies,
      handle: targetEntry.handle,
      name: targetEntry.name,
      avatar: targetEntry.avatar,
      userId: targetEntry.userId,
      preserveCacheIfSameUser: true,
    });

    // Refresh entry with any richer handle/name/avatar learned during syncSession
    const finalMeta = syncResult.session || engine.store.getSessionMeta();
    this.syncRegistryEntryFromMeta(targetEntry.id, finalMeta);
    this.syncActiveScheduler();

    return {
      ok: true,
      status: 'signed_in',
      accountId: targetEntry.id,
      defaultAccountId: this.registry.defaultAccountId,
      session: finalMeta,
      seededPosts: syncResult.seededPosts || 0,
      accounts: this.listAccounts().accounts,
    };
  }

  async removeAccount(idOrHandle) {
    const entry = this.findAccountEntry(idOrHandle);
    if (!entry) {
      throw new Error('account_not_found');
    }
    const eng = this.engines.get(entry.id);
    if (eng) {
      eng.stopSchedulers();
      await eng.logoutSession().catch(() => {});
    }
    this.browserCoordinator.releaseIfOwner(entry.id);

    if (!entry.legacyRoot) {
      const st = this.stores.get(entry.id);
      if (st && st !== this.rootStore) {
        try { st.close(); } catch {}
      }
      this.stores.delete(entry.id);
      this.engines.delete(entry.id);
      try {
        rmSync(join(this.accountsRootDir, entry.id), { recursive: true, force: true });
      } catch {}
    } else {
      // Keep rootEngine/rootStore alive for shared QID/push/translations, just clear its X session
      this.engines.delete(entry.id);
      this.stores.delete(entry.id);
    }

    this.registry.accounts = this.registry.accounts.filter((a) => a.id !== entry.id);
    if (this.registry.defaultAccountId === entry.id) {
      this.registry.defaultAccountId = this.registry.accounts[0]?.id || '';
    }
    this.saveRegistry();
    this.syncActiveScheduler();

    return {
      ok: true,
      removedAccountId: entry.id,
      defaultAccountId: this.registry.defaultAccountId,
      accounts: this.listAccounts().accounts,
    };
  }

  /**
   * Verifies a QID OAuth2 Bearer token against QID Issuer `/oauth2/userinfo`
   * and enforces exact `sub` match against this VPS's bound QID owner.
   */
  async verifyQidOwnerToken(bearerToken, { fetcher = fetch, issuer = process.env.QID_ISSUER || 'https://account.qabc.net' } = {}) {
    const token = String(bearerToken || '').trim();
    if (!token || token.length < 12) {
      return { ok: false, status: 401, error: 'missing_qid_token' };
    }
    const pushCfg = this.rootStore.getPushConfig();
    const qidTokens = this.rootStore.getQidPushTokens();
    const boundSub = String(pushCfg.qidSub || qidTokens.sub || '').trim();
    if (!boundSub) {
      return { ok: false, status: 403, error: 'qid_not_bound_on_vps' };
    }

    const tokenHash = crypto.createHash('sha256').update(token).digest('hex');
    const cached = this.qidVerifyCache.get(tokenHash);
    if (cached && cached.expiresAt > Date.now()) {
      if (cached.sub !== boundSub) {
        return { ok: false, status: 403, error: 'qid_sub_mismatch' };
      }
      return { ok: true, sub: cached.sub, email: cached.email, name: cached.name };
    }

    const cleanIssuer = String(issuer || 'https://account.qabc.net').replace(/\/+$/, '');
    let resp;
    try {
      resp = await fetcher(`${cleanIssuer}/oauth2/userinfo`, {
        method: 'GET',
        headers: {
          Authorization: `Bearer ${token}`,
          Accept: 'application/json',
        },
        signal: AbortSignal.timeout(8000),
      });
    } catch {
      return { ok: false, status: 502, error: 'qid_userinfo_unreachable' };
    }

    if (!resp || !resp.ok) {
      return { ok: false, status: 401, error: 'invalid_qid_token' };
    }
    const info = await resp.json().catch(() => ({}));
    const sub = String(info?.sub || '').trim();
    if (!sub) {
      return { ok: false, status: 401, error: 'invalid_qid_userinfo' };
    }
    this.qidVerifyCache.set(tokenHash, {
      sub,
      email: String(info?.email || '').trim(),
      name: String(info?.name || info?.preferred_username || '').trim(),
      expiresAt: Date.now() + QID_USERINFO_TTL_MS,
    });
    while (this.qidVerifyCache.size > 64) {
      const oldest = this.qidVerifyCache.keys().next();
      if (oldest.done) break;
      this.qidVerifyCache.delete(oldest.value);
    }

    if (sub !== boundSub) {
      return { ok: false, status: 403, error: 'qid_sub_mismatch' };
    }
    return {
      ok: true,
      sub,
      email: String(info?.email || '').trim(),
      name: String(info?.name || info?.preferred_username || '').trim(),
    };
  }

  async shutdown() {
    if (this.maintenanceStartupTimer) {
      clearTimeout(this.maintenanceStartupTimer);
      this.maintenanceStartupTimer = null;
    }
    if (this.maintenanceTimer) {
      clearInterval(this.maintenanceTimer);
      this.maintenanceTimer = null;
    }
    const seen = new Set();
    for (const eng of this.engines.values()) {
      if (seen.has(eng)) continue;
      seen.add(eng);
      await eng.shutdown().catch(() => {});
    }
    if (!seen.has(this.rootEngine)) {
      await this.rootEngine.shutdown().catch(() => {});
    }
    const seenStores = new Set();
    for (const st of this.stores.values()) {
      if (seenStores.has(st)) continue;
      seenStores.add(st);
      try { st.close(); } catch {}
    }
    if (!seenStores.has(this.rootStore)) {
      try { this.rootStore.close(); } catch {}
    }
  }
}
