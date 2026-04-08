#!/usr/bin/env bash
set -euo pipefail
TARGET_PATH="/usr/local/bin/provider-manager"
TMP_FILE="$(mktemp)"
trap 'rm -f "$TMP_FILE"' EXIT
curl -fsSL https://raw.githubusercontent.com/tumgle/openclaw-manager/main/provider-manager.sh -o "$TMP_FILE"
chmod +x "$TMP_FILE"
install -m 0755 "$TMP_FILE" "$TARGET_PATH"
echo "安装完成：$TARGET_PATH"
echo "即将启动：provider-manager"
exec "$TARGET_PATH"
