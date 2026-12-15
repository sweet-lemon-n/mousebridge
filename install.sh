#!/bin/bash
# MouseBridge installer. Run with: bash install.sh <client|server> <other-mac-ip> <token>
set -euo pipefail

ROLE="${1:-}"
HOST="${2:-192.168.110.195}"
TOKEN="${3:-}"
ZIP_URL="${MOUSEBRIDGE_ASSET_URL:-}"
RELEASE_TAG=""
APP="/Applications/MouseBridge.app"
TMP="$(mktemp -d /tmp/mousebridge-install.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

if [[ "$ROLE" != "client" && "$ROLE" != "server" ]]; then
  echo "用法: bash install.sh <client|server> <另一台Mac的局域网IP> <配对码>"
  exit 1
fi
if [[ -z "$TOKEN" ]]; then
  echo "缺少配对码"
  exit 1
fi

if [[ -z "$ZIP_URL" ]]; then
  API_URL="https://api.github.com/repos/sweet-lemon-n/mousebridge/releases/latest"
  if API_JSON="$(curl -fsSL --max-time 30 -H 'User-Agent: MouseBridge' -H 'Cache-Control: no-cache' "$API_URL?x=$(date +%s)" 2>/dev/null)" \
     && ZIP_URL="$(printf '%s' "$API_JSON" | plutil -extract assets.0.browser_download_url raw -o - - 2>/dev/null)"; then
    RELEASE_TAG="$(printf '%s' "$API_JSON" | plutil -extract tag_name raw -o - - 2>/dev/null || true)"
  else
    echo "GitHub API 读取失败，回退到 latest/download 地址。"
    ZIP_URL="https://github.com/sweet-lemon-n/mousebridge/releases/latest/download/MouseBridge.zip"
  fi
fi

echo "[1/5] 下载 MouseBridge${RELEASE_TAG:+ $RELEASE_TAG}…"
curl -fsSL --max-time 120 "$ZIP_URL" -o "$TMP/MouseBridge.zip"
mkdir -p "$TMP/unpacked"
ditto -x -k "$TMP/MouseBridge.zip" "$TMP/unpacked"
if [[ ! -d "$TMP/unpacked/MouseBridge.app" ]]; then
  echo "压缩包里没有 MouseBridge.app"
  exit 1
fi

echo "[2/5] 安装到 /Applications…"
osascript -e 'tell application id "local.mousebridge" to quit' >/dev/null 2>&1 || true
pkill -x MouseBridge 2>/dev/null || true
sleep 0.7
rm -rf "$APP"
cp -R "$TMP/unpacked/MouseBridge.app" "$APP"
xattr -dr com.apple.quarantine "$APP" 2>/dev/null || true
INSTALLED_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist" 2>/dev/null || echo '未知')"

echo "[3/5] 写入配置…"
defaults write local.mousebridge role -string "$ROLE"
defaults write local.mousebridge host -string "$HOST"
defaults write local.mousebridge port -int 52888
defaults write local.mousebridge side -string right
defaults write local.mousebridge token -string "$TOKEN"
defaults write local.mousebridge enabled -bool true

echo "[4/5] 配置登录后自动启动…"
AGENT_DIR="$HOME/Library/LaunchAgents"
mkdir -p "$AGENT_DIR"
AGENT="$AGENT_DIR/local.mousebridge.plist"
cat > "$AGENT" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>local.mousebridge</string>
    <key>ProgramArguments</key>
    <array>
        <string>/Applications/MouseBridge.app/Contents/MacOS/MouseBridge</string>
        <string>--background</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <false/>
    <key>LimitLoadToSessionType</key>
    <string>Aqua</string>
    <key>StandardOutPath</key>
    <string>/tmp/mousebridge.out.log</string>
    <key>StandardErrorPath</key>
    <string>/tmp/mousebridge.err.log</string>
</dict>
</plist>
PLIST
plutil -lint "$AGENT" >/dev/null
UID_NUM="$(id -u)"
launchctl bootout "gui/$UID_NUM/local.mousebridge" >/dev/null 2>&1 || true

echo "[5/5] 打开设置窗口…"
open -a "$APP" || true
echo
echo "安装完成：$APP"
echo "版本：$INSTALLED_VERSION"
echo "角色：$ROLE    对端：$HOST    端口：52888"
echo "请按「键鼠桥设置」窗口里的权限提示操作；完成后可以关闭设置窗口。"
