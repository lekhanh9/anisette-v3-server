#!/data/data/com.termux/files/usr/bin/bash
set -euo pipefail

PORT="${1:-${ANISETTE_PORT:-6969}}"
REPO="${ANISETTE_REPO:-lekhanh9/anisette-v3-server}"
DISTRO_NAME="debian"
ROOTFS_DIR="${PREFIX:-/data/data/com.termux/files/usr}/var/lib/proot-distro/installed-rootfs/$DISTRO_NAME"

echo "=== Anisette v3 Server Termux Setup ==="
echo "Port : $PORT"

case "$(uname -m)" in
    aarch64|arm64)
        ARCH="arm64"
        ;;
    x86_64|amd64)
        ARCH="amd64"
        ;;
    *)
        echo "Unsupported CPU architecture: $(uname -m)" >&2
        exit 1
        ;;
esac
echo "Arch : $ARCH"

echo "[1/5] Installing Termux dependencies (proot-distro, curl)..."
pkg update -y
pkg install -y proot-distro curl

if [ ! -d "$ROOTFS_DIR" ]; then
    echo "[2/5] Installing Debian rootfs via proot-distro..."
    proot-distro install "$DISTRO_NAME"
else
    echo "[2/5] Debian rootfs already installed, skipping."
fi

BIN_URL="https://github.com/${REPO}/releases/download/latest/anisette-v3-server-linux-${ARCH}"

echo "[3/5] Installing runtime libs and anisette-v3-server inside Debian proot..."
proot-distro login "$DISTRO_NAME" -- /usr/bin/env ARCH="$ARCH" REPO="$REPO" BIN_URL="$BIN_URL" /bin/bash -euo pipefail -c '
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --no-install-recommends ca-certificates curl
if ! apt-get install -y --no-install-recommends libplist-2.0-4; then
    apt-get install -y --no-install-recommends libplist3
fi

mkdir -p /opt /root/.config/anisette-v3
if curl -fsSL --retry 3 "$BIN_URL" -o /opt/anisette-v3-server.tmp; then
    mv /opt/anisette-v3-server.tmp /opt/anisette-v3-server
    chmod +x /opt/anisette-v3-server
else
    rm -f /opt/anisette-v3-server.tmp
    echo "Prebuilt binary download failed; compiling from source inside Debian..."
    apt-get install -y --no-install-recommends ldc git clang dub libz-dev libssl-dev libplist-dev
    rm -rf /tmp/anisette-src
    git clone --depth 1 "https://github.com/${REPO}.git" /tmp/anisette-src
    cd /tmp/anisette-src
    DC=ldc2 dub build -c "static" --build-mode allAtOnce -b release --compiler=ldc2
    mv /tmp/anisette-src/anisette-v3-server /opt/anisette-v3-server
    chmod +x /opt/anisette-v3-server
    rm -rf /tmp/anisette-src
fi
/opt/anisette-v3-server --help >/dev/null
'

echo "[4/5] Writing Termux helper scripts..."
cat > "$HOME/start-anisette.sh" <<EOF
#!/data/data/com.termux/files/usr/bin/bash
set -euo pipefail

PORT="\${1:-${PORT}}"
LOG_FILE="\$HOME/anisette-v3.log"
PID_FILE="\$HOME/anisette-v3.pid"

if command -v termux-wake-lock >/dev/null 2>&1; then
    termux-wake-lock || true
fi

if [ -f "\$PID_FILE" ]; then
    OLD_PID="\$(cat "\$PID_FILE" 2>/dev/null || true)"
    if [ -n "\$OLD_PID" ] && kill -0 "\$OLD_PID" 2>/dev/null; then
        kill "\$OLD_PID" 2>/dev/null || true
        sleep 1
    fi
fi
if command -v pkill >/dev/null 2>&1; then
    pkill -f "anisette-v3-server" 2>/dev/null || true
fi

nohup proot-distro login ${DISTRO_NAME} -- /opt/anisette-v3-server -n 0.0.0.0 -p "\$PORT" > "\$LOG_FILE" 2>&1 &
NEW_PID=\$!
echo "\$NEW_PID" > "\$PID_FILE"

READY=0
for _ in \$(seq 1 60); do
    if curl -fsS --max-time 2 "http://127.0.0.1:\${PORT}/v3/client_info" >/dev/null 2>&1; then
        READY=1
        break
    fi
    sleep 1
done

if [ "\$READY" -ne 1 ]; then
    echo "Server did not become ready in 60s. Tail log:" >&2
    tail -n 30 "\$LOG_FILE" >&2 || true
    exit 1
fi

echo "Anisette v3 Server started (PID: \$NEW_PID, Port: \$PORT)"
echo "Log file: \$LOG_FILE"
echo "Test OK : \$(curl -fsS "http://127.0.0.1:\${PORT}/v3/client_info")"

LAN_IP=""
if command -v ip >/dev/null 2>&1; then
    LAN_IP=\$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if (\$i=="src") {print \$(i+1); exit}}' || true)
    if [ -z "\$LAN_IP" ]; then
        LAN_IP=\$(ip -4 addr show wlan0 2>/dev/null | awk '/inet /{print \$2}' | cut -d/ -f1 | head -n 1 || true)
    fi
fi
if [ -z "\$LAN_IP" ] && command -v ifconfig >/dev/null 2>&1; then
    LAN_IP=\$(ifconfig wlan0 2>/dev/null | awk '/inet /{print \$2}' | sed 's/addr://' | head -n 1 || true)
fi
if [ -z "\$LAN_IP" ] && command -v getprop >/dev/null 2>&1; then
    LAN_IP=\$(getprop dhcp.wlan0.ipaddress 2>/dev/null || true)
fi

echo ""
echo "=== Connect from iPhone (SideStore) ==="
if [ -n "\$LAN_IP" ]; then
    echo "  Wi-Fi LAN URL : http://\${LAN_IP}:\${PORT}"
else
    echo "  Wi-Fi LAN URL : http://<CHECK_ANDROID_WIFI_IP>:\${PORT}"
fi
echo "  (Tip: disable battery optimization for Termux in Android Settings so it stays alive)"
EOF
chmod +x "$HOME/start-anisette.sh"

cat > "$HOME/stop-anisette.sh" <<'EOF'
#!/data/data/com.termux/files/usr/bin/bash
if [ -f "$HOME/anisette-v3.pid" ]; then
    kill "$(cat "$HOME/anisette-v3.pid" 2>/dev/null || true)" 2>/dev/null || true
    rm -f "$HOME/anisette-v3.pid"
fi
if command -v pkill >/dev/null 2>&1; then
    pkill -f "anisette-v3-server" 2>/dev/null || true
fi
if command -v termux-wake-unlock >/dev/null 2>&1; then
    termux-wake-unlock || true
fi
echo "Anisette v3 Server stopped."
EOF
chmod +x "$HOME/stop-anisette.sh"

echo "[5/5] Starting Anisette v3 server..."
"$HOME/start-anisette.sh" "$PORT"
