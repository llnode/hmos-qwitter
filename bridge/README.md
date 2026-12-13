# Qwitter Personal Relay Bridge (`qwitter-bridge` v1.6.7)

Self-hosted personal X relay, multi-account isolator, cloud browser translator, and 24/7 Q Push daemon for **Qwitter (HarmonyOS)**.
Runs on your own Linux VPS with **no paid X Developer API required** — combining pure HTTP GraphQL fast paths, an on-demand Playwright Firefox session, compressed SQLite storage, Caddy automatic HTTPS, and zero-SSH Cloud API OTA self-updates.

## Highlights

- **Zero Background WebViews on Mobile**: Offloads X web sessions to your private VPS with pure HTTP GraphQL fast paths for Home, Tweet Detail & Replies, Profiles (including Likes & 400-post own-profile tab pre-caching), Search, and Explore.
- **Strict Multi-Account Isolation (Up to 8 X Accounts)**: Each X account lives in its own isolated SQLite database, cookie store, and Firefox profile (`/data/accounts/<accountId>/`). All business endpoints enforce `X-Qwitter-Account` (or `?account=`) isolation and return `404 account_not_found` on mismatch. At most one Firefox browser runs across all accounts via `SharedBrowserCoordinator`.
- **Dual Login Paths**: Direct Cloud X Login on VPS Firefox (supporting 2026 X verification method pickers & 2FA) and local WebView multi-account cookie sync with automatic identity resolution via X's live `/i/api/1.1/account/multi/list.json`.
- **Full Cloud Interactions & Native-Grade XChat E2EE DMs**: Likes, reposts, bookmarks, compose/reply/quote (with photo/video upload), delete, follow/unfollow, mute/block, REST & E2EE DM send/media/reactions (both quick-bar and full emoji picker)/delete/read-receipts, XChat E2EE PIN unlock, pure-HTTP `GetInitialXChatPageQuery` catalog sync with avatar/name healing, instant SQLite-cached conversation open, and background chronological scroll-up history backfill.
- **Cloud Browser Translation**: Translates non-target-language tweets via headless browser with SQLite caching.
- **Zero-SSH Cloud API OTA Updates (`bootstrap.mjs` + `POST /api/v1/system/upgrade`)**: Validates uploaded tarballs, enforces dependency compatibility, runs `node --check` on every `.mjs` module before atomic swap into `/data/live-app`, hot-reloads in ~300 ms, and auto-rolls back if a new release crashes within 8 seconds.
- **Slim & Self-Healing Footprint**: Minimal `node:22-bookworm-slim` + Firefox-only image (~80% smaller than full Playwright images), `init: true` zombie-process reaping, automatic 5-minute idle Firefox sleep (`BROWSER_IDLE_SLEEP_SEC=300`, dropping idle container RAM to ~60 MiB), process-tree `/proc/*/smaps_rollup` PSS watchdog (`MAX_BROWSER_RSS_MB=900`), cross-account SQLite WAL truncation (`PRAGMA wal_checkpoint(TRUNCATE)`), payload deflate compression, and automatic host build-cache pruning (`--keep-storage=512mb`).

## One-Click Standalone Deployment (Terminal)

### 1. With Custom Domain + Automatic HTTPS (Recommended — Cloudflare Compatible)

Point an `A` record for your domain (e.g. `relay.example.com`) to your VPS IP. Supports direct DNS (grey cloud) AND Cloudflare proxy (orange cloud) under **Automatic / Flexible / Full / Full (Strict)** SSL/TLS modes without requiring Strict-only changes.

```bash
curl -fsSL https://raw.githubusercontent.com/llnode/hmos-qwitter/main/bridge/install.sh | sudo bash -s -- --domain relay.example.com
```

### 2. IP-Only Deployment (No Domain Yet)

```bash
curl -fsSL https://raw.githubusercontent.com/llnode/hmos-qwitter/main/bridge/install.sh | sudo bash
```

### 3. Upgrade Existing IP-Only VPS to Domain + HTTPS (Zero Data Loss)

```bash
curl -fsSL https://raw.githubusercontent.com/llnode/hmos-qwitter/main/bridge/install.sh | sudo bash -s -- --domain relay.example.com --upgrade-domain
```

### 4. In-Place Service Upgrade (Preserves `.env`, Multi-Account Data, Cache & HTTPS Certs)

```bash
curl -fsSL https://raw.githubusercontent.com/llnode/hmos-qwitter/main/bridge/install.sh | sudo bash -s -- --upgrade-service
```

## Key API Endpoints

All authenticated endpoints require `Authorization: Bearer <BRIDGE_TOKEN>` (except `/api/v1/health` and QID-authenticated `/api/v1/qid/accounts`). Per-account endpoints accept `X-Qwitter-Account: <accountId>` (or `?account=`).

- **Health & System OTA**
  - `GET /api/v1/health` — Public health, version & `otaCapable` / `otaActive` status
  - `GET /api/v1/status` — Active account, cache stats, multi-account list & Q Push status
  - `POST /api/v1/system/upgrade` — Zero-SSH Cloud API OTA upgrade (`Content-Type: application/gzip` or JSON `{ bundleBase64 }` / `{ source: "github" }`)
- **Multi-Account Management & QID Read API**
  - `GET /api/v1/accounts` — List all isolated X accounts on this VPS
  - `POST /api/v1/accounts/switch` — Switch default active account (`{ "accountId": "<id>" }`)
  - `DELETE /api/v1/accounts/:id` / `POST /api/v1/accounts/remove` — Remove a single account without affecting others
  - `GET /api/v1/qid/accounts` — Read cloud X accounts authenticated by QID OAuth2 Bearer token (verified against QID `userinfo` & exact bound `sub`) or `BRIDGE_TOKEN`
- **Authentication**
  - `POST /api/v1/auth/login/start` / `submit` / `cancel` — Direct Cloud X Login on VPS Firefox (with 2FA & choice screens)
  - `POST /api/v1/session/sync` / `logout` — Multi-account cookie sync (`mode: "add"`) & per-account logout
- **Feeds, Profiles, Search, Explore & Translation**
  - `GET /api/v1/feed/home`, `/api/v1/tweet/:id`, `/api/v1/profile/:handle` (`tab=0..5`), `/api/v1/search`, `/api/v1/explore`
  - `POST /api/v1/translate` — Cloud browser translation with SQLite cache
- **Cloud X Interactions & Media**
  - `POST /api/v1/actions/like`, `repost`, `bookmark`, `follow`, `mute`, `block`, `compose`, `delete`, `media/upload`
  - `GET /api/v1/media/proxy?url=...&token=...` — Strict allowlisted media proxy with HTTP Range & HLS `.m3u8` rewriting
- **Notifications, Direct Messages & Push**
  - `GET /api/v1/notifications`
  - `GET /api/v1/dm/conversations`, `/api/v1/dm/conversations/:id/messages`, `POST /api/v1/dm/send`, `POST/DELETE /api/v1/dm/reaction`, `POST /api/v1/dm/delete`, `POST /api/v1/dm/mark-read`, `POST /api/v1/dm/unlock`
  - `POST /api/v1/qid/sync`, `/api/v1/qid/exchange-vps-token`, `GET/PUT /api/v1/push/config`, `POST /api/v1/push/test`
