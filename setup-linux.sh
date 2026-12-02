#!/usr/bin/env bash
set -euo pipefail

IMAGE="${ANISETTE_IMAGE:-ghcr.io/lekhanh9/anisette-v3-server:latest}"
PORT="${1:-${ANISETTE_PORT:-6969}}"
INSTALL_DIR="${ANISETTE_DIR:-$HOME/anisette-v3}"
CONTAINER_NAME="anisette-v3"

echo "=== Anisette v3 Server Linux Setup ==="
echo "Image      : $IMAGE"
echo "Port       : $PORT"
echo "Install dir: $INSTALL_DIR"

run_priv() {
    if [ "$(id -u)" -eq 0 ]; then
        "$@"
    elif command -v sudo >/dev/null 2>&1; then
        sudo "$@"
    else
        echo "Error: root or sudo is required for: $*" >&2
        exit 1
    fi
}

if ! command -v docker >/dev/null 2>&1 && ! command -v podman >/dev/null 2>&1; then
    echo "[1/4] Docker not found. Installing Docker via get.docker.com..."
    if ! command -v curl >/dev/null 2>&1; then
        echo "Error: curl is required to install Docker automatically." >&2
        exit 1
    fi
    curl -fsSL https://get.docker.com | run_priv sh
    if [ "$(id -u)" -ne 0 ] && command -v usermod >/dev/null 2>&1; then
        run_priv usermod -aG docker "$USER" || true
    fi
    if command -v systemctl >/dev/null 2>&1; then
        run_priv systemctl enable --now docker || true
    fi
fi

RUNTIME=""
NEED_SUDO=0
if command -v docker >/dev/null 2>&1; then
    RUNTIME="docker"
    if ! docker info >/dev/null 2>&1; then
        NEED_SUDO=1
    fi
elif command -v podman >/dev/null 2>&1; then
    RUNTIME="podman"
else
    echo "Error: Neither docker nor podman is available." >&2
    exit 1
fi

run_rt() {
    if [ "$NEED_SUDO" -eq 1 ]; then
        run_priv "$RUNTIME" "$@"
    else
        "$RUNTIME" "$@"
    fi
}

mkdir -p "$INSTALL_DIR"
cat > "$INSTALL_DIR/docker-compose.yml" <<EOF
services:
  anisette-v3:
    image: $IMAGE
    container_name: $CONTAINER_NAME
    restart: unless-stopped
    ports:
      - "0.0.0.0:$PORT:6969"
    volumes:
      - anisette_v3_data:/home/Alcoholic/.config/anisette-v3

volumes:
  anisette_v3_data:
EOF

echo "[2/4] Pulling $IMAGE and starting container ($RUNTIME)..."
if [ "$RUNTIME" = "docker" ] && run_rt compose version >/dev/null 2>&1; then
    (cd "$INSTALL_DIR" && run_rt compose pull && run_rt compose up -d --force-recreate)
else
    run_rt pull "$IMAGE"
    run_rt rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true
    run_rt run -d \
        --name "$CONTAINER_NAME" \
        --restart unless-stopped \
        -p "0.0.0.0:${PORT}:6969" \
        -v anisette_v3_data:/home/Alcoholic/.config/anisette-v3 \
        "$IMAGE"
fi

if command -v ufw >/dev/null 2>&1; then
    if run_priv ufw status 2>/dev/null | grep -qi "Status: active"; then
        echo "[3/4] Opening port $PORT/tcp in UFW firewall..."
        run_priv ufw allow "${PORT}/tcp" >/dev/null || true
    fi
fi

echo "[4/4] Waiting for Anisette server readiness on 127.0.0.1:$PORT..."
READY=0
for _ in $(seq 1 45); do
    if command -v curl >/dev/null 2>&1; then
        if curl -fsS --max-time 2 "http://127.0.0.1:${PORT}/v3/client_info" >/dev/null 2>&1; then
            READY=1
            break
        fi
    elif command -v wget >/dev/null 2>&1; then
        if wget -qO- --timeout=2 "http://127.0.0.1:${PORT}/v3/client_info" >/dev/null 2>&1; then
            READY=1
            break
        fi
    fi
    sleep 1
done

if [ "$READY" -ne 1 ]; then
    echo "Warning: Server did not respond within 45s. Check logs with:" >&2
    if [ "$NEED_SUDO" -eq 1 ]; then
        echo "  sudo $RUNTIME logs -f $CONTAINER_NAME" >&2
    else
        echo "  $RUNTIME logs -f $CONTAINER_NAME" >&2
    fi
    exit 1
fi

echo ""
echo "=== Anisette v3 Server is READY! ==="
if command -v curl >/dev/null 2>&1; then
    echo "GET /v3/client_info:"
    curl -fsS "http://127.0.0.1:${PORT}/v3/client_info"
    echo ""
fi

LAN_IP=""
if command -v ip >/dev/null 2>&1; then
    LAN_IP=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if ($i=="src") {print $(i+1); exit}}' || true)
fi
if [ -z "$LAN_IP" ] && command -v hostname >/dev/null 2>&1; then
    LAN_IP=$(hostname -I 2>/dev/null | awk '{print $1}' || true)
fi

TS_IP=""
if command -v tailscale >/dev/null 2>&1; then
    TS_IP=$(tailscale ip -4 2>/dev/null | head -n 1 || true)
fi

echo ""
echo "URLs for iPhone (SideStore):"
if [ -n "$LAN_IP" ]; then
    echo "  • Same Wi-Fi / LAN : http://${LAN_IP}:${PORT}"
fi
if [ -n "$TS_IP" ]; then
    echo "  • Tailscale VPN    : http://${TS_IP}:${PORT}"
fi
if [ -z "$LAN_IP" ] && [ -z "$TS_IP" ]; then
    echo "  • Server URL       : http://<YOUR_LINUX_IP>:${PORT}"
fi
echo ""
echo "SideStore setup on iPhone:"
echo "  1. Settings -> User Customizations -> turn OFF 'On-Device Anisette' -> Restart Now"
echo "  2. Reopen SideStore -> Settings -> Anisette Servers -> Add server URL above"
echo "  3. Sign in to Apple ID"
