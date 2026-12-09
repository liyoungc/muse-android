#!/usr/bin/env bash
# Install ws-scrcpy (muse-android build) as a web remote for one Android phone on a tailnet.
# Run as the user that should own the service (not root); sudo is used only for systemd.
#
#   LISTEN_HOST=100.101.102.103 PHONE_IP=100.101.102.104 ./install.sh
#
# LISTEN_HOST  address the web UI listens on, normally this server's tailnet IP (required)
# PHONE_IP     the phone's tailnet IP (required)
# PORT         web UI port (default 8000)
# APP_DIR      install directory (default ~/ws-scrcpy-app)
# SKIP_SYSTEMD=1  build and render the units into $APP_DIR/units, but do not install them
# FULL_FEATURES=1 keep adb shell, file listing and DevTools in the web UI (off by default)
set -euo pipefail

: "${LISTEN_HOST:?set LISTEN_HOST, e.g. this server's tailnet IP}"
: "${PHONE_IP:?set PHONE_IP, the phone's tailnet IP}"
PORT=${PORT:-8000}
APP_DIR=${APP_DIR:-$HOME/ws-scrcpy-app}
REPO=${REPO:-https://github.com/liyoungc/ws-scrcpy.git}
BRANCH=${BRANCH:-muse-android}
HERE=$(cd "$(dirname "$0")" && pwd)

case "$LISTEN_HOST" in
  0.0.0.0|::|"[::]")
    [ "${ALLOW_ALL_INTERFACES:-}" = 1 ] || {
      echo "Refusing to listen on all interfaces: anyone who reaches this port controls the phone." >&2
      echo "Use a tailnet/LAN address, or set ALLOW_ALL_INTERFACES=1 if you really mean it." >&2
      exit 1; } ;;
esac
[ "$(id -u)" != 0 ] || { echo "Run as a normal user, not root." >&2; exit 1; }

for c in git node npm python3 curl unzip; do
  command -v "$c" >/dev/null || { echo "missing: $c" >&2; exit 1; }
done
node -e 'process.exit(+process.versions.node.split(".")[0] >= 18 ? 0 : 1)' \
  || { echo "Node.js 18 or newer is required" >&2; exit 1; }

# adb: use one on PATH, else Google's platform-tools in ~/platform-tools
if command -v adb >/dev/null; then
  ADB_DIR=$(dirname "$(command -v adb)")
else
  ADB_DIR=$HOME/platform-tools
  if [ ! -x "$ADB_DIR/adb" ]; then
    [ "$(uname -m)" = x86_64 ] || { echo "No adb found. Install it first (e.g. apt install adb)." >&2; exit 1; }
    echo "== downloading Android platform-tools"
    tmp=$(mktemp -d)
    curl -fsSL -o "$tmp/pt.zip" https://dl.google.com/android/repository/platform-tools-latest-linux.zip
    unzip -q "$tmp/pt.zip" -d "$HOME"
    rm -r "$tmp"
  fi
fi

mkdir -p "$APP_DIR"
if [ -d "$APP_DIR/src/.git" ]; then
  echo "== updating $APP_DIR/src"
  git -C "$APP_DIR/src" fetch -q origin "$BRANCH"
  git -C "$APP_DIR/src" checkout -q -B "$BRANCH" FETCH_HEAD
else
  echo "== cloning $REPO ($BRANCH)"
  git clone -q --branch "$BRANCH" "$REPO" "$APP_DIR/src"
fi

if [ "${FULL_FEATURES:-}" = 1 ]; then extra=true; else extra=false; fi
cat > "$APP_DIR/src/build.config.override.json" <<JSON
{
  "SCRCPY_LISTENS_ON_ALL_INTERFACES": false,
  "INCLUDE_ADB_SHELL": $extra,
  "INCLUDE_DEV_TOOLS": $extra,
  "INCLUDE_FILE_LISTING": $extra
}
JSON

echo "== building (a few minutes)"
( cd "$APP_DIR/src" && npm ci --omit=optional --no-audit --no-fund && npm run dist ) > "$APP_DIR/build.log" 2>&1 \
  || { echo "build failed, see $APP_DIR/build.log" >&2; tail -20 "$APP_DIR/build.log" >&2; exit 1; }

cat > "$APP_DIR/config.yaml" <<YAML
runGoogTracker: true
runApplTracker: false
server:
  - secure: false
    host: $LISTEN_HOST
    port: $PORT
YAML
install -m 755 "$HERE/deploy/adb-keepalive.py" "$APP_DIR/adb-keepalive.py"

mkdir -p "$APP_DIR/units"
for f in ws-scrcpy.service adb-keepalive.service adb-keepalive.timer; do
  sed -e "s#@USER@#$(id -un)#g; s#@GROUP@#$(id -gn)#g; s#@HOME_DIR@#$HOME#g" \
      -e "s#@APP_DIR@#$APP_DIR#g; s#@ADB_DIR@#$ADB_DIR#g; s#@PHONE_IP@#$PHONE_IP#g" \
      -e "s#@LISTEN_HOST@#$LISTEN_HOST#g; s#@PORT@#$PORT#g" \
      -e "s#@NODE@#$(command -v node)#g; s#@PYTHON@#$(command -v python3)#g" \
      "$HERE/deploy/templates/$f" > "$APP_DIR/units/$f"
done

if [ "${SKIP_SYSTEMD:-}" = 1 ]; then
  echo "== built; units rendered in $APP_DIR/units (not installed)"
else
  echo "== installing systemd units (sudo)"
  sudo install -m 644 "$APP_DIR"/units/* /etc/systemd/system/
  sudo systemctl daemon-reload
  sudo systemctl enable --now ws-scrcpy.service adb-keepalive.timer
fi

cat <<MSG

Done. Web UI: http://$LISTEN_HOST:$PORT/

First time only, pair this server with the phone:
  1. Phone: Settings > Developer options > Wireless debugging > on,
     then "Pair device with pairing code".
  2. Here:  $ADB_DIR/adb pair $PHONE_IP:<pairing port> <code>
  3. Here:  PHONE_IP=$PHONE_IP ADB=$ADB_DIR/adb FORCE_SCAN=1 python3 $APP_DIR/adb-keepalive.py
After that the timer keeps it connected on $PHONE_IP:5555 by itself.
MSG
