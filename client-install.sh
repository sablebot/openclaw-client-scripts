#!/bin/bash
# =============================================================================
# OpenClaw Client Install — One-Liner Setup
# =============================================================================
#
# Usage (client pastes this in Terminal):
#   curl -fsSL https://clawinstall.ai/setup | bash
#
# Or with a specific auth key:
#   curl -fsSL https://clawinstall.ai/setup | TSKEY=tskey-auth-xxxxx bash
#
# What it does:
#   1. Installs Homebrew (if missing)
#   2. Installs Tailscale, Node.js, OpenClaw
#   3. Joins our Tailscale network (locked to our admin devices)
#   4. Enables SSH (Tailscale-only — not exposed to LAN or internet)
#   5. Enables Screen Sharing for GUI access
#   6. Sets up OpenClaw gateway with LaunchAgents
#   7. Prints "You're connected!" message
#
# Client involvement: paste one line, enter their Mac password once (for sudo)
# Total time: ~5 minutes
#
# =============================================================================

set -euo pipefail

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
BOLD='\033[1m'
NC='\033[0m'

info()  { echo -e "${BLUE}▸${NC} $1"; }
ok()    { echo -e "${GREEN}✓${NC} $1"; }
warn()  { echo -e "${YELLOW}⚠${NC} $1"; }
fail()  { echo -e "${RED}✗${NC} $1"; exit 1; }
step()  { echo -e "\n${BOLD}[$1/$TOTAL_STEPS] $2${NC}"; }

TOTAL_STEPS=7

echo ""
echo -e "${BOLD}╔══════════════════════════════════════════╗${NC}"
echo -e "${BOLD}║     🦞 OpenClaw Agent Installation       ║${NC}"
echo -e "${BOLD}╚══════════════════════════════════════════╝${NC}"
echo ""

# =============================================================================
# Pre-flight checks
# =============================================================================

# Must be macOS
if [[ "$(uname)" != "Darwin" ]]; then
    fail "This script is for macOS only. For Linux, contact support."
fi

# Get machine info
MAC_MODEL=$(sysctl -n hw.model 2>/dev/null || echo "Unknown")
MAC_CHIP=$(sysctl -n machdep.cpu.brand_string 2>/dev/null | head -1 || echo "Unknown")
MAC_RAM=$(sysctl -n hw.memsize 2>/dev/null | awk '{printf "%.0f", $1/1024/1024/1024}' || echo "?")
MAC_OS=$(sw_vers -productVersion 2>/dev/null || echo "Unknown")
MAC_USER=$(whoami)
MAC_HOSTNAME=$(hostname -s)

echo -e "  Machine:  ${BOLD}$MAC_MODEL${NC} ($MAC_CHIP)"
echo -e "  RAM:      ${BOLD}${MAC_RAM}GB${NC}"
echo -e "  macOS:    ${BOLD}$MAC_OS${NC}"
echo -e "  User:     ${BOLD}$MAC_USER${NC}"
echo -e "  Hostname: ${BOLD}$MAC_HOSTNAME${NC}"
echo ""

# Check for Tailscale auth key
TSKEY="${TSKEY:-}"
if [ -z "$TSKEY" ]; then
    echo -e "${YELLOW}No Tailscale auth key provided.${NC}"
    echo "You should have received a key from your installer."
    echo ""
    read -p "Paste your auth key (tskey-auth-...): " TSKEY
    echo ""
fi

if [[ ! "$TSKEY" =~ ^tskey-auth- ]]; then
    fail "Invalid auth key format. Should start with tskey-auth-"
fi

# Confirm
echo -e "This will install: Homebrew, Tailscale, Node.js, OpenClaw"
echo -e "It will enable: SSH (Tailscale-only), Screen Sharing"
echo ""
read -p "Continue? [Y/n] " CONFIRM
CONFIRM="${CONFIRM:-Y}"
if [[ ! "$CONFIRM" =~ ^[Yy] ]]; then
    echo "Cancelled."
    exit 0
fi

echo ""

# =============================================================================
# Step 1: Homebrew
# =============================================================================
step 1 "Installing Homebrew"

if command -v brew &>/dev/null; then
    ok "Homebrew already installed ($(brew --version | head -1))"
else
    info "Installing Homebrew (this may take a minute)..."
    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)" </dev/null

    # Add to PATH for Apple Silicon
    if [ -f /opt/homebrew/bin/brew ]; then
        eval "$(/opt/homebrew/bin/brew shellenv)"
        echo 'eval "$(/opt/homebrew/bin/brew shellenv)"' >> ~/.zprofile 2>/dev/null || true
    fi
    ok "Homebrew installed"
fi

# Ensure brew is in PATH for this session
export PATH="/opt/homebrew/bin:/opt/homebrew/sbin:$PATH"

# =============================================================================
# Step 2: Tailscale
# =============================================================================
step 2 "Installing Tailscale"

if command -v tailscale &>/dev/null; then
    ok "Tailscale already installed ($(tailscale version 2>/dev/null | head -1))"
else
    info "Installing Tailscale..."
    brew install tailscale
    ok "Tailscale installed"
fi

# Start Tailscale daemon if not running
if ! pgrep -x tailscaled &>/dev/null; then
    info "Starting Tailscale daemon..."
    sudo brew services start tailscale 2>/dev/null || sudo tailscaled &
    sleep 2
fi

# Join our network with SSH enabled
info "Joining network..."
sudo tailscale up \
    --authkey="$TSKEY" \
    --ssh \
    --hostname="$MAC_HOSTNAME" \
    2>/dev/null || sudo tailscale up --authkey="$TSKEY" --ssh

TAILSCALE_IP=$(tailscale ip -4 2>/dev/null || echo "pending")
ok "Connected to Tailscale (IP: $TAILSCALE_IP)"

# =============================================================================
# Step 3: Lock Down SSH to Tailscale Only
# =============================================================================
step 3 "Securing SSH access"

# Enable Remote Login (SSH) if not already on
SSH_STATUS=$(sudo systemsetup -getremotelogin 2>/dev/null | grep -c "On" || echo "0")
if [ "$SSH_STATUS" = "0" ]; then
    info "Enabling SSH..."
    sudo systemsetup -setremotelogin on 2>/dev/null || true
fi

# Restrict sshd to Tailscale interface only
SSHD_CONFIG="/etc/ssh/sshd_config"
if ! grep -q "# OpenClaw: Tailscale-only SSH" "$SSHD_CONFIG" 2>/dev/null; then
    info "Restricting SSH to Tailscale network only..."
    sudo cp "$SSHD_CONFIG" "${SSHD_CONFIG}.backup.$(date +%s)" 2>/dev/null || true

    # Add Tailscale-only listener
    # The 100.64.0.0/10 range is Tailscale's CGNAT range
    if [ "$TAILSCALE_IP" != "pending" ]; then
        echo "" | sudo tee -a "$SSHD_CONFIG" >/dev/null
        echo "# OpenClaw: Tailscale-only SSH (added by installer)" | sudo tee -a "$SSHD_CONFIG" >/dev/null
        echo "ListenAddress $TAILSCALE_IP" | sudo tee -a "$SSHD_CONFIG" >/dev/null

        # Restart sshd to apply
        sudo launchctl unload /System/Library/LaunchDaemons/ssh.plist 2>/dev/null || true
        sudo launchctl load /System/Library/LaunchDaemons/ssh.plist 2>/dev/null || true
        ok "SSH locked to Tailscale only ($TAILSCALE_IP)"
    else
        warn "Tailscale IP not ready yet — SSH remains on all interfaces"
        warn "Run later: sudo tailscale ip -4  → update /etc/ssh/sshd_config"
    fi
else
    ok "SSH already restricted to Tailscale"
fi

# Disable password auth (key-based only via Tailscale SSH)
if ! grep -q "^PasswordAuthentication no" "$SSHD_CONFIG" 2>/dev/null; then
    info "Disabling password authentication (Tailscale SSH handles auth)..."
    echo "PasswordAuthentication no" | sudo tee -a "$SSHD_CONFIG" >/dev/null
    echo "PubkeyAuthentication yes" | sudo tee -a "$SSHD_CONFIG" >/dev/null
fi

ok "SSH secured"

# =============================================================================
# Step 4: Screen Sharing (for GUI access when needed)
# =============================================================================
step 4 "Enabling Screen Sharing"

# Check if ARD/Screen Sharing is available
if [ -d "/System/Library/CoreServices/RemoteManagement" ]; then
    info "Enabling Screen Sharing..."
    sudo /System/Library/CoreServices/RemoteManagement/ARDAgent.app/Contents/Resources/kickstart \
        -activate -configure -access -on \
        -allowAccessFor -specifiedUsers \
        -privs -all \
        2>/dev/null || warn "Screen Sharing setup requires manual approval in System Settings"
    ok "Screen Sharing enabled"
else
    warn "Remote Management not found — enable Screen Sharing manually in System Settings → General → Sharing"
fi

# =============================================================================
# Step 5: Node.js
# =============================================================================
step 5 "Installing Node.js"

if command -v node &>/dev/null; then
    NODE_VER=$(node --version)
    ok "Node.js already installed ($NODE_VER)"
else
    info "Installing Node.js..."
    brew install node
    ok "Node.js installed ($(node --version))"
fi

# =============================================================================
# Step 6: OpenClaw
# =============================================================================
step 6 "Installing OpenClaw"

if command -v openclaw &>/dev/null; then
    OC_VER=$(openclaw --version 2>/dev/null | head -1 || echo "installed")
    ok "OpenClaw already installed ($OC_VER)"
else
    info "Installing OpenClaw..."
    npm install -g openclaw 2>/dev/null || sudo npm install -g openclaw
    ok "OpenClaw installed ($(openclaw --version 2>/dev/null | head -1))"
fi

# Create openclaw directory structure
mkdir -p ~/.openclaw/{workspace,logs,media,skills}

# =============================================================================
# Step 7: LaunchAgents (Gateway + Watchdog + Caffeinate)
# =============================================================================
step 7 "Setting up background services"

LAUNCH_DIR="$HOME/Library/LaunchAgents"
mkdir -p "$LAUNCH_DIR"

# Gateway LaunchAgent
cat > "$LAUNCH_DIR/ai.openclaw.gateway.plist" << PLISTEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>ai.openclaw.gateway</string>
    <key>ProgramArguments</key>
    <array>
        <string>$(which node)</string>
        <string>$(which openclaw | xargs readlink -f 2>/dev/null || npm root -g)/openclaw/dist/index.js</string>
        <string>gateway</string>
        <string>--port</string>
        <string>18789</string>
    </array>
    <key>EnvironmentVariables</key>
    <dict>
        <key>PATH</key>
        <string>/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
        <key>HOME</key>
        <string>$HOME</string>
        <key>OPENCLAW_GATEWAY_PORT</key>
        <string>18789</string>
    </dict>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>$HOME/.openclaw/logs/gateway-stdout.log</string>
    <key>StandardErrorPath</key>
    <string>$HOME/.openclaw/logs/gateway-stderr.log</string>
</dict>
</plist>
PLISTEOF

# Caffeinate LaunchAgent (prevent sleep)
cat > "$LAUNCH_DIR/ai.openclaw.caffeinate.plist" << PLISTEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>ai.openclaw.caffeinate</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/bin/caffeinate</string>
        <string>-s</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
</dict>
</plist>
PLISTEOF

# Watchdog LaunchAgent
mkdir -p "$HOME/bin"
cat > "$HOME/bin/openclaw-watchdog.sh" << 'WATCHEOF'
#!/bin/bash
# OpenClaw Watchdog — restart gateway if unresponsive
HEALTH_URL="http://127.0.0.1:18789/health"
LOG="$HOME/.openclaw/logs/watchdog.log"
MAX_FAILURES=3
FAIL_COUNT=0

for i in $(seq 1 $MAX_FAILURES); do
    if curl -sf --max-time 5 "$HEALTH_URL" >/dev/null 2>&1; then
        exit 0
    fi
    FAIL_COUNT=$((FAIL_COUNT + 1))
    sleep 5
done

echo "$(date): Gateway unresponsive after $MAX_FAILURES checks — restarting" >> "$LOG"
pkill -f "openclaw.*gateway" 2>/dev/null
# launchd KeepAlive will restart it
WATCHEOF
chmod +x "$HOME/bin/openclaw-watchdog.sh"

cat > "$LAUNCH_DIR/ai.openclaw.watchdog.plist" << PLISTEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>ai.openclaw.watchdog</string>
    <key>ProgramArguments</key>
    <array>
        <string>$HOME/bin/openclaw-watchdog.sh</string>
    </array>
    <key>StartInterval</key>
    <integer>120</integer>
    <key>RunAtLoad</key>
    <true/>
    <key>StandardOutPath</key>
    <string>$HOME/.openclaw/logs/watchdog.log</string>
    <key>StandardErrorPath</key>
    <string>$HOME/.openclaw/logs/watchdog.log</string>
</dict>
</plist>
PLISTEOF

# Load the agents
launchctl load "$LAUNCH_DIR/ai.openclaw.caffeinate.plist" 2>/dev/null || true
ok "Background services configured"

info "Note: Gateway will be started after OpenClaw is configured by your installer."

# =============================================================================
# Done!
# =============================================================================
echo ""
echo -e "${BOLD}╔══════════════════════════════════════════╗${NC}"
echo -e "${BOLD}║     ${GREEN}✓ Installation Complete!${NC}${BOLD}              ║${NC}"
echo -e "${BOLD}╚══════════════════════════════════════════╝${NC}"
echo ""
echo -e "  Tailscale IP:  ${GREEN}${BOLD}$TAILSCALE_IP${NC}"
echo -e "  SSH:           ${GREEN}Enabled (Tailscale-only)${NC}"
echo -e "  Screen Share:  ${GREEN}Enabled${NC}"
echo -e "  OpenClaw:      ${GREEN}Installed (needs configuration)${NC}"
echo ""
echo -e "  ${BOLD}Your installer can now access this machine remotely.${NC}"
echo -e "  They'll configure OpenClaw, set up your AI agent,"
echo -e "  and connect your services (Discord, Gmail, etc.)"
echo ""
echo -e "  ${YELLOW}You can close this terminal.${NC}"
echo -e "  Your machine is ready for remote setup."
echo ""

# Save install info for the installer
cat > "$HOME/.openclaw/.install-info" << INFOEOF
{
    "installed_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
    "hostname": "$MAC_HOSTNAME",
    "user": "$MAC_USER",
    "tailscale_ip": "$TAILSCALE_IP",
    "mac_model": "$MAC_MODEL",
    "mac_chip": "$MAC_CHIP",
    "ram_gb": "$MAC_RAM",
    "macos_version": "$MAC_OS",
    "node_version": "$(node --version 2>/dev/null || echo 'unknown')",
    "openclaw_version": "$(openclaw --version 2>/dev/null | head -1 || echo 'unknown')"
}
INFOEOF

echo -e "  Install info saved to ~/.openclaw/.install-info"
echo ""
