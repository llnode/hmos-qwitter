#!/usr/bin/env bash
# Qwitter Personal Relay Bridge — One-Click Installer & Domain HTTPS Upgrader
# Supports:
#   1. Standalone manual install on any Linux VPS (Debian / Ubuntu / CentOS / Rocky / Alma / Alpine):
#        curl -fsSL https://raw.githubusercontent.com/llnode/hmos-qwitter/main/bridge/install.sh | sudo bash
#      Or with custom domain & automatic Let's Encrypt HTTPS + auto-renewal (Cloudflare compatible):
#        curl -fsSL https://raw.githubusercontent.com/llnode/hmos-qwitter/main/bridge/install.sh | sudo bash -s -- --domain relay.example.com
#   2. Legacy IP-only VPS upgrade to Domain + HTTPS (preserves SQLite cache, X session, QID tokens & BRIDGE_TOKEN):
#        curl -fsSL https://raw.githubusercontent.com/llnode/hmos-qwitter/main/bridge/install.sh | sudo bash -s -- --domain relay.example.com --upgrade-domain
#   3. In-app Qwitter SSH Installer mode (uses uploaded --bundle tarball for zero external GitHub dependency).

set -euo pipefail

INSTALL_DIR="${INSTALL_DIR:-/opt/qwitter-bridge}"
REPO_ARCHIVE_URL="${REPO_ARCHIVE_URL:-https://github.com/llnode/hmos-qwitter/archive/refs/heads/main.tar.gz}"
DOMAIN=""
PORT="8787"
PORT_SET="0"
UPGRADE_DOMAIN="0"
UPGRADE_SERVICE="0"
NON_INTERACTIVE="0"
BUNDLE_PATH=""
KEEP_HTTP_PORT="0"

log()  { printf '[qwitter-installer] %s\n' "$*"; }
step() { printf '[qwitter-installer][STEP] %s\n' "$*"; }
warn() { printf '[qwitter-installer][WARN] %s\n' "$*" >&2; }
fail() { printf '[qwitter-installer][ERROR] %s\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
  case "$1" in
    --domain|-d)
      DOMAIN="${2:-}"
      shift 2
      ;;
    --port|-p)
      PORT="${2:-8787}"
      PORT_SET="1"
      shift 2
      ;;
    --dir)
      INSTALL_DIR="${2:-/opt/qwitter-bridge}"
      shift 2
      ;;
    --bundle)
      BUNDLE_PATH="${2:-}"
      shift 2
      ;;
    --upgrade-domain|--enable-https)
      UPGRADE_DOMAIN="1"
      shift
      ;;
    --upgrade-service|--upgrade)
      UPGRADE_SERVICE="1"
      NON_INTERACTIVE="1"
      shift
      ;;
    --keep-http-port)
      KEEP_HTTP_PORT="1"
      shift
      ;;
    --non-interactive|-y)
      NON_INTERACTIVE="1"
      shift
      ;;
    --help|-h)
      cat <<'USAGE'
Qwitter Bridge 一键部署与 HTTPS 域名升级脚本

用法:
  bash install.sh [选项]

选项:
  --domain, -d <域名>    绑定域名并开启 Caddy 自动 HTTPS（Let's Encrypt 自动签发与轮换，支持 Cloudflare 代理）
  --upgrade-domain       为已部署的 IP 模式 VPS 补绑域名与 HTTPS（保留已有 Token、缓存与登录态）
  --port, -p <端口>      HTTP 监听端口（仅未绑域名时对外暴露，默认 8787）
  --keep-http-port       开启 HTTPS 时仍保留 8787 端口对外可访问（默认仅绑定 127.0.0.1）
  --bundle <tar.gz>      使用本地离线源码包部署（Qwitter App 内置安装器使用）
  --non-interactive, -y  非交互模式
USAGE
      exit 0
      ;;
    *)
      warn "忽略未知参数: $1"
      shift
      ;;
  esac
done

# Normalize & strictly validate domain (prevent command injection / Caddyfile injection)
normalize_domain() {
  local raw="$1"
  raw="$(printf '%s' "$raw" | tr '[:upper:]' '[:lower:]' | sed -E 's#^https?://##; s#/.*$##; s/:.*$//; s/^[[:space:]]+//; s/[[:space:]]+$//; s/\.$//')"
  if [ -z "$raw" ]; then
    printf ''
    return 0
  fi
  if ! printf '%s' "$raw" | grep -Eq '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$'; then
    fail "域名格式无效: $raw"
  fi
  printf '%s' "$raw"
}

DOMAIN="$(normalize_domain "$DOMAIN")"

if ! printf '%s' "$PORT" | grep -Eq '^[0-9]{2,5}$' || [ "$PORT" -lt 1 ] || [ "$PORT" -gt 65535 ]; then
  fail "端口号无效: $PORT"
fi

# Escalate to root if needed
if [ "$(id -u)" -ne 0 ]; then
  if command -v sudo >/dev/null 2>&1; then
    SUDO="sudo"
  else
    fail "需要 root 权限或 sudo 才能安装 Docker 与部署服务。"
  fi
else
  SUDO=""
fi

# Interactive prompt when run manually on a TTY without flags
if [ "$NON_INTERACTIVE" != "1" ] && [ -z "$DOMAIN" ] && [ -t 0 ]; then
  printf '\n==========================================================\n'
  printf '  Qwitter 私人中继服务器（VPS）一键部署向导\n'
  printf '==========================================================\n'
  printf '提示：填写域名后将自动配置 Caddy + Let'\''s Encrypt HTTPS 证书\n'
  printf '与自动轮换，并支持接入 Cloudflare 代理保护（灰云 / 橙云均可）。\n'
  printf '留空则按纯 IP:8787 模式部署（后续也可随时运行 --upgrade-domain 补绑）。\n\n'
  printf '请输入要绑定的域名（可选，直接回车跳过）: '
  read -r INPUT_DOMAIN || true
  DOMAIN="$(normalize_domain "${INPUT_DOMAIN:-}")"
fi

if [ "$UPGRADE_DOMAIN" = "1" ] && [ -z "$DOMAIN" ]; then
  fail "补绑 HTTPS 必须通过 --domain 指定域名。"
fi

step "1/6 检查运行环境与基础工具"
detect_public_ip() {
  local ip=""
  for svc in "https://api.ipify.org" "https://ifconfig.me/ip" "https://ipv4.icanhazip.com"; do
    ip="$(curl -4 -fsSL --max-time 5 "$svc" 2>/dev/null | tr -d '[:space:]' || true)"
    if printf '%s' "$ip" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$'; then
      printf '%s' "$ip"
      return 0
    fi
  done
  hostname -I 2>/dev/null | awk '{print $1}' || true
}

ensure_curl_tar() {
  if command -v curl >/dev/null 2>&1 && command -v tar >/dev/null 2>&1; then
    return 0
  fi
  if command -v apt-get >/dev/null 2>&1; then
    $SUDO apt-get update -qq
    $SUDO apt-get install -y -qq curl tar ca-certificates openssl
  elif command -v dnf >/dev/null 2>&1; then
    $SUDO dnf install -y -q curl tar ca-certificates openssl
  elif command -v yum >/dev/null 2>&1; then
    $SUDO yum install -y -q curl tar ca-certificates openssl
  elif command -v apk >/dev/null 2>&1; then
    $SUDO apk add --no-cache curl tar ca-certificates openssl bash
  fi
}
ensure_curl_tar

PUBLIC_IP="$(detect_public_ip)"
log "检测到服务器 IP: ${PUBLIC_IP:-unknown}"

step "2/6 检查并安装 Docker 与 Docker Compose"
if ! command -v docker >/dev/null 2>&1; then
  log "未检测到 Docker，正在自动安装…"
  curl -fsSL https://get.docker.com | $SUDO sh
fi

if command -v systemctl >/dev/null 2>&1; then
  $SUDO systemctl enable --now docker >/dev/null 2>&1 || true
elif command -v service >/dev/null 2>&1; then
  $SUDO service docker start >/dev/null 2>&1 || true
fi

COMPOSE_CMD=""
if $SUDO docker compose version >/dev/null 2>&1; then
  COMPOSE_CMD="$SUDO docker compose"
elif command -v docker-compose >/dev/null 2>&1; then
  COMPOSE_CMD="$SUDO docker-compose"
else
  log "正在安装 Docker Compose 插件…"
  if command -v apt-get >/dev/null 2>&1; then
    $SUDO apt-get update -qq
    $SUDO apt-get install -y -qq docker-compose-plugin || true
  elif command -v dnf >/dev/null 2>&1; then
    $SUDO dnf install -y -q docker-compose-plugin || true
  fi
  if $SUDO docker compose version >/dev/null 2>&1; then
    COMPOSE_CMD="$SUDO docker compose"
  else
    fail "Docker Compose 不可用，请先安装 docker-compose-plugin。"
  fi
fi
log "Docker 就绪 ($($SUDO docker --version 2>/dev/null || echo ok))"

step "3/6 准备 Qwitter Bridge 服务端代码 ($INSTALL_DIR)"
$SUDO mkdir -p "$INSTALL_DIR/data"

if [ -n "$BUNDLE_PATH" ] && [ -f "$BUNDLE_PATH" ]; then
  log "解压已上传的 Qwitter Bridge 源码包…"
  $SUDO tar -xzf "$BUNDLE_PATH" -C "$INSTALL_DIR"
elif [ -f "$INSTALL_DIR/src/server.mjs" ] && [ -f "$INSTALL_DIR/Caddyfile" ] && [ "$UPGRADE_DOMAIN" = "1" ]; then
  log "检测到已有完整部署，保留现有机型配置并升级域名 HTTPS…"
else
  SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || true)"
  if [ -n "$SCRIPT_DIR" ] && [ -f "$SCRIPT_DIR/src/server.mjs" ] && [ -f "$SCRIPT_DIR/Caddyfile" ]; then
    if [ "$SCRIPT_DIR" != "$INSTALL_DIR" ]; then
      log "从本地目录复制服务端代码至 $INSTALL_DIR…"
      $SUDO cp -r "$SCRIPT_DIR/src" "$SCRIPT_DIR/shared" "$SCRIPT_DIR/Dockerfile" "$SCRIPT_DIR/package.json" \
        "$SCRIPT_DIR/docker-compose.yml" "$SCRIPT_DIR/docker-compose.https.yml" "$SCRIPT_DIR/Caddyfile" "$SCRIPT_DIR/install.sh" "$INSTALL_DIR/"
    fi
  else
    log "正在从 GitHub 拉取最新 Qwitter Bridge 源码…"
    TMP_DIR="$(mktemp -d)"
    trap 'rm -rf "$TMP_DIR"' EXIT
    curl -fsSL "$REPO_ARCHIVE_URL" -o "$TMP_DIR/repo.tar.gz"
    tar -xzf "$TMP_DIR/repo.tar.gz" -C "$TMP_DIR"
    SRC_BRIDGE="$(find "$TMP_DIR" -maxdepth 2 -type d -name bridge | head -n 1)"
    if [ -z "$SRC_BRIDGE" ] || [ ! -f "$SRC_BRIDGE/src/server.mjs" ]; then
      fail "未能从仓库归档中找到 bridge/ 目录。"
    fi
    $SUDO cp -r "$SRC_BRIDGE/src" "$SRC_BRIDGE/shared" "$SRC_BRIDGE/Dockerfile" "$SRC_BRIDGE/package.json" \
      "$SRC_BRIDGE/docker-compose.yml" "$SRC_BRIDGE/docker-compose.https.yml" "$SRC_BRIDGE/Caddyfile" "$SRC_BRIDGE/install.sh" "$INSTALL_DIR/"
    rm -rf "$TMP_DIR"
    trap - EXIT
  fi
fi

step "4/6 生成/更新环境配置与访问密钥 (.env)"
ENV_FILE="$INSTALL_DIR/.env"
EXISTING_TOKEN=""
EXISTING_DOMAIN=""
EXISTING_PORT=""
EXISTING_BIND_ADDR=""
if [ -f "$ENV_FILE" ]; then
  EXISTING_TOKEN="$($SUDO grep -E '^BRIDGE_TOKEN=' "$ENV_FILE" | head -n 1 | cut -d= -f2- | tr -d '[:space:]' || true)"
  EXISTING_DOMAIN="$($SUDO grep -E '^BRIDGE_DOMAIN=' "$ENV_FILE" | head -n 1 | cut -d= -f2- | tr -d '[:space:]' || true)"
  EXISTING_PORT="$($SUDO grep -E '^BRIDGE_PORT=' "$ENV_FILE" | head -n 1 | cut -d= -f2- | tr -d '[:space:]' || true)"
  EXISTING_BIND_ADDR="$($SUDO grep -E '^BRIDGE_BIND_ADDR=' "$ENV_FILE" | head -n 1 | cut -d= -f2- | tr -d '[:space:]' || true)"
fi

if [ -z "$DOMAIN" ] && [ -n "$EXISTING_DOMAIN" ]; then
  if [ "$UPGRADE_SERVICE" = "1" ] || [ "$NON_INTERACTIVE" = "1" ]; then
    DOMAIN="$(normalize_domain "$EXISTING_DOMAIN")"
    log "保留已有域名与 HTTPS 配置（${DOMAIN}），无损原地升级。"
  fi
fi

if [ "$PORT_SET" != "1" ] && [ -n "$EXISTING_PORT" ] && printf '%s' "$EXISTING_PORT" | grep -Eq '^[0-9]{2,5}$'; then
  PORT="$EXISTING_PORT"
fi

if [ -n "$EXISTING_TOKEN" ] && [ "${#EXISTING_TOKEN}" -ge 16 ]; then
  BRIDGE_TOKEN="$EXISTING_TOKEN"
  log "保留已有访问令牌（BRIDGE_TOKEN），无损迁移缓存与登录态。"
else
  if command -v openssl >/dev/null 2>&1; then
    BRIDGE_TOKEN="qwb_$(openssl rand -hex 20)"
  else
    BRIDGE_TOKEN="qwb_$(head -c 20 /dev/urandom | od -An -tx1 | tr -d ' \n')"
  fi
  log "已生成新的强随机访问令牌。"
fi

upsert_env() {
  local key="$1"
  local val="$2"
  $SUDO touch "$ENV_FILE"
  if $SUDO grep -qE "^${key}=" "$ENV_FILE"; then
    $SUDO sed -i.bak -E "s|^${key}=.*|${key}=${val}|" "$ENV_FILE"
    $SUDO rm -f "${ENV_FILE}.bak"
  else
    printf '%s=%s\n' "$key" "$val" | $SUDO tee -a "$ENV_FILE" >/dev/null
  fi
}

upsert_env "BRIDGE_TOKEN" "$BRIDGE_TOKEN"
upsert_env "BRIDGE_PORT" "$PORT"
if [ "$UPGRADE_SERVICE" != "1" ] || ! $SUDO grep -qE '^FEED_POLL_INTERVAL_SEC=' "$ENV_FILE" 2>/dev/null; then
  upsert_env "FEED_POLL_INTERVAL_SEC" "60"
fi
if [ "$UPGRADE_SERVICE" != "1" ] || ! $SUDO grep -qE '^PUSH_POLL_INTERVAL_SEC=' "$ENV_FILE" 2>/dev/null; then
  upsert_env "PUSH_POLL_INTERVAL_SEC" "60"
fi
if [ "$UPGRADE_SERVICE" != "1" ] || ! $SUDO grep -qE '^MAX_BROWSER_RSS_MB=' "$ENV_FILE" 2>/dev/null; then
  upsert_env "MAX_BROWSER_RSS_MB" "900"
fi
if [ "$UPGRADE_SERVICE" != "1" ] || ! $SUDO grep -qE '^BROWSER_IDLE_SLEEP_SEC=' "$ENV_FILE" 2>/dev/null; then
  upsert_env "BROWSER_IDLE_SLEEP_SEC" "300"
fi

if [ -n "$DOMAIN" ]; then
  upsert_env "BRIDGE_DOMAIN" "$DOMAIN"
  if [ "$KEEP_HTTP_PORT" = "1" ]; then
    upsert_env "BRIDGE_BIND_ADDR" "0.0.0.0"
  elif [ "$UPGRADE_SERVICE" = "1" ] && [ -n "$EXISTING_BIND_ADDR" ]; then
    upsert_env "BRIDGE_BIND_ADDR" "$EXISTING_BIND_ADDR"
  else
    upsert_env "BRIDGE_BIND_ADDR" "127.0.0.1"
  fi
else
  upsert_env "BRIDGE_DOMAIN" ""
  upsert_env "BRIDGE_BIND_ADDR" "0.0.0.0"
fi
$SUDO chmod 600 "$ENV_FILE"

# Open host firewall ports if ufw or firewalld is active
if command -v ufw >/dev/null 2>&1 && $SUDO ufw status 2>/dev/null | grep -qi "Status: active"; then
  if [ -n "$DOMAIN" ]; then
    $SUDO ufw allow 80/tcp >/dev/null 2>&1 || true
    $SUDO ufw allow 443/tcp >/dev/null 2>&1 || true
    $SUDO ufw allow 443/udp >/dev/null 2>&1 || true
  else
    $SUDO ufw allow "${PORT}/tcp" >/dev/null 2>&1 || true
  fi
elif command -v firewall-cmd >/dev/null 2>&1 && $SUDO firewall-cmd --state >/dev/null 2>&1; then
  if [ -n "$DOMAIN" ]; then
    $SUDO firewall-cmd --permanent --add-service=http >/dev/null 2>&1 || true
    $SUDO firewall-cmd --permanent --add-service=https >/dev/null 2>&1 || true
  else
    $SUDO firewall-cmd --permanent --add-port="${PORT}/tcp" >/dev/null 2>&1 || true
  fi
  $SUDO firewall-cmd --reload >/dev/null 2>&1 || true
fi

step "5/6 构建并启动容器服务与自动 HTTPS 证书轮换"
cd "$INSTALL_DIR"
if [ -n "$DOMAIN" ]; then
  log "启动 qwitter-bridge + Caddy（自动签发 Let's Encrypt 证书并每 60 天自动轮换）…"
  $COMPOSE_CMD -f docker-compose.yml -f docker-compose.https.yml up -d --build --remove-orphans
else
  log "启动 qwitter-bridge（IP:${PORT} 模式）…"
  $COMPOSE_CMD -f docker-compose.yml up -d --build --remove-orphans
fi

step "6/6 健康检查与 DNS / HTTPS 连通性验证"
LOCAL_OK="0"
for _ in $(seq 1 20); do
  if curl -fsS --max-time 3 "http://127.0.0.1:${PORT}/api/v1/health" >/dev/null 2>&1; then
    LOCAL_OK="1"
    break
  fi
  sleep 1
done

if [ "$LOCAL_OK" != "1" ]; then
  warn "qwitter-bridge 本地健康检查未通过，输出最近日志："
  $COMPOSE_CMD logs --tail=30 qwitter-bridge >&2 || true
  fail "服务启动失败，请检查容器日志。"
fi
log "qwitter-bridge 核心服务已就绪。"

log "自动清理悬空 Docker 镜像与多余构建缓存（保留最近 512MB）…"
$SUDO docker image prune -f >/dev/null 2>&1 || true
$SUDO docker builder prune -f --keep-storage=512mb >/dev/null 2>&1 || $SUDO docker builder prune -f --filter "until=24h" >/dev/null 2>&1 || true

HTTPS_VERIFIED="false"
SERVER_URL="http://${PUBLIC_IP:-127.0.0.1}:${PORT}"
if [ -n "$DOMAIN" ]; then
  SERVER_URL="https://${DOMAIN}"
  log "正在等待 Caddy 为 ${DOMAIN} 签发并验证 HTTPS 证书（最多等待 45 秒）…"
  for i in $(seq 1 15); do
    if curl -fsS --max-time 5 "https://${DOMAIN}/api/v1/health" >/dev/null 2>&1; then
      HTTPS_VERIFIED="true"
      log "✓ HTTPS 证书已签发并生效：${SERVER_URL}"
      break
    fi
    sleep 3
  done
  if [ "$HTTPS_VERIFIED" != "true" ]; then
    warn "暂未通过公网 HTTPS 验证（可能 DNS 尚未全局生效或端口 80/443 被云安全组拦截）。Caddy 会持续在后台自动重试签发证书。"
  fi
fi

cat <<EOF

==========================================================
  Qwitter Bridge 部署完成！
==========================================================
  服务地址 : ${SERVER_URL}
  访问令牌 : ${BRIDGE_TOKEN}
  HTTPS    : $([ -n "$DOMAIN" ] && echo "已配置（Caddy Let's Encrypt 自动签发与轮换）" || echo "未启用（纯 IP 模式）")
  证书校验 : $([ "$HTTPS_VERIFIED" = "true" ] && echo "已通过" || ([ -n "$DOMAIN" ] && echo "等待 DNS/安全组生效，Caddy 将自动完成签发" || echo "不适用"))
==========================================================
  Cloudflare 提示：
  - 支持直接解析到 VPS IP（灰云），也支持开启代理保护（橙云）。
  - Cloudflare「SSL/TLS」保持「自动（Automatic）」「灵活（Flexible）」或「完全（Full）」均可直接兼容，无需改为严格模式，不影响同域名其他业务。
  - 后续若需从 IP 模式升级为域名 HTTPS，运行：
      sudo bash ${INSTALL_DIR}/install.sh --domain your-domain.com --upgrade-domain
==========================================================
EOF

INSTALLED_VERSION="$($SUDO grep -E "BRIDGE_VERSION\s*=" "$INSTALL_DIR/src/server.mjs" 2>/dev/null | head -n 1 | sed -E "s/.*['\"]([0-9]+\.[0-9]+\.[0-9]+)['\"].*/\1/" || true)"
printf 'QWITTER_INSTALL_RESULT={"ok":true,"url":"%s","token":"%s","domain":"%s","https":%s,"httpsVerified":%s,"ip":"%s","port":%s,"version":"%s"}\n' \
  "$SERVER_URL" "$BRIDGE_TOKEN" "$DOMAIN" "$([ -n "$DOMAIN" ] && echo true || echo false)" "$HTTPS_VERIFIED" "${PUBLIC_IP:-}" "$PORT" "${INSTALLED_VERSION:-}"
