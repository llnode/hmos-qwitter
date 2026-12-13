#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/bridge/shared"
mkdir -p "$DEST"
cp "$ROOT/entry/src/main/ets/core/TextTokenizer.ets" "$DEST/"
cp "$ROOT/entry/src/main/ets/core/FeedModels.ets" "$DEST/"
cp "$ROOT/entry/src/main/ets/core/GraphQLNormalizer.ets" "$DEST/"
cp "$ROOT/entry/src/main/ets/core/NotificationsNormalizer.ets" "$DEST/"
cp "$ROOT/entry/src/main/ets/core/DirectMessageNormalizer.ets" "$DEST/"
cp "$ROOT/entry/src/main/ets/web/VideoQuality.ets" "$DEST/"
cp "$ROOT/entry/src/main/resources/rawfile/x-net-hook.js" "$DEST/"
cp "$ROOT/entry/src/main/resources/rawfile/read-inbox.js" "$DEST/"

# Bundle bridge server source into rawfile so Qwitter's in-app SSH installer & OTA updater work offline
RAW_BUNDLE="$ROOT/entry/src/main/resources/rawfile/qwitter-bridge.tar.gz"
COPYFILE_DISABLE=1 tar --no-xattrs --no-mac-metadata --exclude='.DS_Store' --exclude='._*' -czf "$RAW_BUNDLE" -C "$ROOT/bridge" \
  Dockerfile package.json docker-compose.yml docker-compose.https.yml Caddyfile install.sh src shared
echo "Synced shared Qwitter normalizers into $DEST and bundled $RAW_BUNDLE ($(du -h "$RAW_BUNDLE" | awk '{print $1}'))"
