# Qwitter Personal Relay Bridge (`qwitter-bridge`)

Self-hosted personal X relay, cloud login, and Q Push server for **Qwitter (HarmonyOS)**.
Runs an isolated Playwright Firefox session + SQLite cache + Caddy automatic HTTPS (Let's Encrypt auto-issuance & renewal) + Q Push/MeoW/Webhook daemon on your own VPS, so Qwitter on your HarmonyOS device runs with **0 background WebViews** and **never needs to log in to X inside a mobile WebView**.

## One-Click Standalone Deployment (Terminal)

### 1. With Custom Domain + Automatic HTTPS (Recommended — Cloudflare Compatible)

First point an `A` record for your domain (e.g. `relay.example.com`) to your VPS IP (supports both direct DNS / Cloudflare grey cloud AND Cloudflare orange cloud proxy; if using orange cloud, set Cloudflare SSL/TLS to **Full** or **Full (Strict)**).

Then run on your VPS:

```bash
curl -fsSL https://raw.githubusercontent.com/llnode/hmos-qwitter/main/bridge/install.sh | sudo bash -s -- --domain relay.example.com
```

### 2. IP-Only Deployment (No Domain Yet)

```bash
curl -fsSL https://raw.githubusercontent.com/llnode/hmos-qwitter/main/bridge/install.sh | sudo bash
```

### 3. Upgrade an Existing IP-Only VPS to Domain + HTTPS (Zero Data Loss)

Preserves your existing `BRIDGE_TOKEN`, SQLite cache, X session, and QID push tokens:

```bash
curl -fsSL https://raw.githubusercontent.com/llnode/hmos-qwitter/main/bridge/install.sh | sudo bash -s -- --domain relay.example.com --upgrade-domain
```

## Key Endpoints

- `GET /api/v1/health` / `GET /health` — Public health check
- `GET /api/v1/status` — Session, domain/HTTPS, SQLite storage, GraphQL cache & Q Push status (Bearer auth)
- `POST /api/v1/auth/login/start` / `submit` / `cancel` — Direct Cloud X Login on VPS Firefox (with 2FA & secondary challenge support; stops cleanly on CAPTCHA)
- `POST /api/v1/session/sync` / `logout` — Optional local cookie sync & logout
- `GET /api/v1/feed/home`, `/api/v1/tweet/:id`, `/api/v1/profile/:handle`, `/api/v1/search` — Pure HTTP GraphQL fast path + Firefox fallback
- `GET /api/v1/notifications`, `/api/v1/dm/conversations`, `/api/v1/dm/conversations/:id/messages`, `POST /api/v1/dm/send`, `POST/DELETE /api/v1/dm/reaction`
- `POST /api/v1/qid/sync`, `/api/v1/qid/exchange-vps-token`, `GET/PUT /api/v1/push/config`, `POST /api/v1/push/test`
- `GET /api/v1/media/proxy?url=...&token=...` — Strict `*.twimg.com` allowlist with HTTP Range & HLS `.m3u8` rewriting
