#!/data/data/com.termux/files/usr/bin/env bash
# agent-bridge Termux one-time setup script (modelled on fterm/termux/setup.sh).
# Supports both local checkout (`bash termux/setup.sh`) and one-line remote install:
#   curl -fsSL https://raw.githubusercontent.com/CrashedSystem/agent-bridge/main/termux/setup.sh | bash
set -euo pipefail

DEST="${AGENT_BRIDGE_HOME:-$HOME/agent-bridge}"
SHARED="${AGENT_BRIDGE_SHARED:-/sdcard/Download}"
REPO_RAW="${AGENT_BRIDGE_RAW:-https://raw.githubusercontent.com/CrashedSystem/agent-bridge/main/termux}"

say()  { printf '\033[1;36m[agent-bridge]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[agent-bridge]\033[0m %s\n' "$*" >&2; }

# 1. Ensure Node.js, Python 3, and curl are available
for bin in node python3 curl; do
  if ! command -v "$bin" >/dev/null 2>&1; then
    warn "$bin is required. Installing via pkg..."
    pkg update -y && pkg install -y nodejs-lts python curl
    break
  fi
done

# 2. Install files into ~/agent-bridge (local copy if run from repo, otherwise fetch from GitHub)
mkdir -p "$DEST/broker/adapters" "$HOME/.agent-bridge"

SRC_DIR=""
if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
  CANDIDATE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  if [ -f "$CANDIDATE/broker/server.mjs" ]; then
    SRC_DIR="$CANDIDATE"
  fi
fi

FILES=(
  "agent-keeper"
  "dns.mjs"
  "broker/server.mjs"
  "broker/ws.mjs"
  "broker/jsonrpc.mjs"
  "broker/store.mjs"
  "broker/engine-manager.mjs"
  "broker/workspace.mjs"
  "broker/attachments.mjs"
  "broker/custom-acp.mjs"
  "broker/terminal.mjs"
  "broker/phone-mcp.mjs"
  "broker/adapters/opencode.mjs"
  "broker/adapters/codex.mjs"
  "broker/adapters/dsh.mjs"
)

if [ -n "$SRC_DIR" ]; then
  for f in "${FILES[@]}"; do
    cp -f "$SRC_DIR/$f" "$DEST/$f"
  done
  say "Installed broker & keeper from local repo into $DEST"
else
  say "Downloading broker & keeper from $REPO_RAW ..."
  for f in "${FILES[@]}"; do
    curl -fsSL "$REPO_RAW/$f" -o "$DEST/$f.tmp"
    mv -f "$DEST/$f.tmp" "$DEST/$f"
  done
  say "Installed broker & keeper into $DEST"
fi

chmod 700 "$DEST/agent-keeper" "$DEST/broker/server.mjs" "$DEST/broker/phone-mcp.mjs"

mkdir -p "$DEST/bin"
cat > "$DEST/bin/agent-bridge-phone" <<'PHONECLI'
#!/data/data/com.termux/files/usr/bin/env bash
exec node "${AGENT_BRIDGE_HOME:-$HOME/agent-bridge}/broker/phone-mcp.mjs" "$@"
PHONECLI
chmod 700 "$DEST/bin/agent-bridge-phone"
if [ -n "${PREFIX:-}" ] && [ -d "$PREFIX/bin" ] && [ -w "$PREFIX/bin" ]; then
  ln -sf "$DEST/bin/agent-bridge-phone" "$PREFIX/bin/agent-bridge-phone"
fi

# 3. Check shared storage access
SHARED_OK=0
if [ -d "$SHARED" ] && [ -w "$SHARED" ]; then
  SHARED_OK=1
else
  warn "$SHARED is not writable. Run 'termux-setup-storage' once so the app can auto-pair."
fi

# 4. Optional wake-lock so Android keeps background agents alive
if command -v termux-wake-lock >/dev/null 2>&1; then
  termux-wake-lock >/dev/null 2>&1 || true
fi

# 5. Restart broker & keeper in detached session
python3 "$DEST/agent-keeper" stop >/dev/null 2>&1 || true
node "$DEST/broker/server.mjs" stop >/dev/null 2>&1 || true
sleep 0.5

setsid nohup node "$DEST/broker/server.mjs" start > "$HOME/.agent-bridge/broker.log" 2>&1 < /dev/null &
i=0
while [ $i -lt 40 ] && ! node "$DEST/broker/server.mjs" status >/dev/null 2>&1; do
  i=$((i + 1))
  sleep 0.2
done

setsid nohup python3 "$DEST/agent-keeper" start > /dev/null 2>&1 < /dev/null &
sleep 0.5

if [ "$SHARED_OK" = 1 ]; then
  python3 "$DEST/agent-keeper" publish >/dev/null 2>&1 || true
fi

# 6. Auto-rearm keeper every time Termux opens (so "Wake Termux" button in the app requires zero typing)
BASHRC="$HOME/.bashrc"
touch "$BASHRC" 2>/dev/null || true
if [ -f "$BASHRC" ] && ! grep -q "agent-bridge/agent-keeper" "$BASHRC"; then
  cat >> "$BASHRC" <<'HOOK'

# agent-bridge: keep agent-keeper alive whenever Termux starts.
if [ -x "$HOME/agent-bridge/agent-keeper" ] && ! python3 "$HOME/agent-bridge/agent-keeper" status >/dev/null 2>&1; then
  setsid nohup python3 "$HOME/agent-bridge/agent-keeper" start >/dev/null 2>&1 </dev/null &
fi
HOOK
  say "Added auto-rearm hook to ~/.bashrc"
fi

# 7. Optional Termux:Boot script
BOOT_DIR="$HOME/.termux/boot"
if [ -d "$HOME/.termux" ]; then
  mkdir -p "$BOOT_DIR"
  cat > "$BOOT_DIR/agent-bridge.sh" <<'BOOT'
#!/data/data/com.termux/files/usr/bin/sh
termux-wake-lock >/dev/null 2>&1 || true
setsid nohup python3 "$HOME/agent-bridge/agent-keeper" start >/dev/null 2>&1 </dev/null &
BOOT
  chmod 700 "$BOOT_DIR/agent-bridge.sh"
  say "Installed Termux:Boot script at $BOOT_DIR/agent-bridge.sh"
fi

say "Detected engines:"
for b in opencode codex dsh grun; do
  if command -v "$b" >/dev/null 2>&1; then
    printf '  ✓ %-10s (%s)\n' "$b" "$(command -v "$b")"
  else
    printf '  - %-10s (not installed yet)\n' "$b"
  fi
done

say "Ready! Manual pairing payload (if needed):"
node "$DEST/broker/server.mjs" token
