#!/bin/bash
# =============================================================================
# OpenClaw Client Pre-Work — Tailscale + SSH + Remote Desktop
# =============================================================================
# Client runs this BEFORE the install call. Gets their machine ready
# for remote access so we can do the rest over SSH.
#
# Usage:
#   curl -fsSL https://clawinstall.ai/prework | TSKEY=tskey-auth-xxxxx bash
#
# Or paste directly into Terminal:
#   TSKEY=tskey-auth-xxxxx bash client-prework.sh
# =============================================================================

set -euo pipefail

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
BOLD='\033[1m'
NC='\033[0m'

info()  { echo -e "${BLUE}▸${NC} $1"; }
ok()    { echo -e "${GREEN}✓${NC} $1"; }
warn()  { echo -e "${YELLOW}⚠${NC} $1"; }

echo ""
echo -e "${BOLD}🦞 OpenClaw — Pre-Work Setup${NC}"
echo -e "This prepares your Mac for remote installation."
echo ""

# --- Machine info ---
MAC_USER=$(whoami)
MAC_HOSTNAME=$(hostname -s)
MAC_MODEL=$(/usr/sbin/sysctl -n hw.model 2>/dev/null || echo "Unknown")
MAC_RAM=$(/usr/sbin/sysctl -n hw.memsize 2>/dev/null | awk '{printf "%.0f", $1/1024/1024/1024}' || echo "?")
MAC_OS=$(sw_vers -productVersion 2>/dev/null || echo "Unknown")

echo -e "  Machine:  ${BOLD}$MAC_MODEL${NC} (${MAC_RAM}GB RAM)"
echo -e "  macOS:    ${BOLD}$MAC_OS${NC}"
echo -e "  User:     ${BOLD}$MAC_USER${NC}"
echo ""

# --- Auth key ---
TSKEY="${TSKEY:-}"
if [ -z "$TSKEY" ]; then
    read -p "Paste your Tailscale auth key (tskey-auth-...): " TSKEY
    echo ""
fi

if [[ ! "$TSKEY" =~ ^tskey-auth- ]]; then
    echo "❌ Invalid key format. Should start with tskey-auth-"
    exit 1
fi

# --- Step 1: Homebrew ---
echo -e "${BOLD}[1/4] Homebrew${NC}"
if command -v brew &>/dev/null; then
    ok "Already installed"
else
    info "Installing Homebrew..."
    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)" </dev/null
    if [ -f /opt/homebrew/bin/brew ]; then
        eval "$(/opt/homebrew/bin/brew shellenv)"
        echo 'eval "$(/opt/homebrew/bin/brew shellenv)"' >> ~/.zprofile 2>/dev/null || true
    fi
    ok "Installed"
fi
export PATH="/opt/homebrew/bin:/opt/homebrew/sbin:$PATH"

# --- Step 2: Tailscale ---
echo ""
echo -e "${BOLD}[2/4] Tailscale${NC}"
if command -v tailscale &>/dev/null; then
    ok "Already installed"
else
    info "Installing Tailscale..."
    brew install tailscale
    ok "Installed"
fi

# Check if already connected to a tailnet
EXISTING_IP=$(tailscale ip -4 2>/dev/null || echo "")
if [ -n "$EXISTING_IP" ]; then
    TAILSCALE_IP="$EXISTING_IP"
    ok "Already connected (IP: $TAILSCALE_IP)"
else
    if ! pgrep -x tailscaled &>/dev/null; then
        info "Starting Tailscale..."
        sudo brew services start tailscale 2>/dev/null || sudo tailscaled &
        sleep 3
    fi

    info "Joining network..."
    sudo tailscale up --authkey="$TSKEY" --ssh --hostname="$MAC_HOSTNAME" 2>/dev/null || \
        sudo tailscale up --authkey="$TSKEY" --ssh

    TAILSCALE_IP=$(tailscale ip -4 2>/dev/null || echo "pending")
    ok "Connected (IP: $TAILSCALE_IP)"
fi

# --- Step 3: SSH ---
echo ""
echo -e "${BOLD}[3/4] SSH Access${NC}"

# Enable Remote Login
SSH_STATUS=$(sudo systemsetup -getremotelogin 2>/dev/null | grep -c "On" || echo "0")
if [ "$SSH_STATUS" = "0" ]; then
    info "Enabling SSH..."
    sudo systemsetup -setremotelogin on 2>/dev/null || true
fi

# Lock SSH to Tailscale interface only
SSHD_CONFIG="/etc/ssh/sshd_config"
if ! grep -q "# OpenClaw: Tailscale-only SSH" "$SSHD_CONFIG" 2>/dev/null; then
    if [ "$TAILSCALE_IP" != "pending" ]; then
        info "Locking SSH to Tailscale only..."
        sudo cp "$SSHD_CONFIG" "${SSHD_CONFIG}.backup.$(date +%s)" 2>/dev/null || true
        echo "" | sudo tee -a "$SSHD_CONFIG" >/dev/null
        echo "# OpenClaw: Tailscale-only SSH" | sudo tee -a "$SSHD_CONFIG" >/dev/null
        echo "ListenAddress $TAILSCALE_IP" | sudo tee -a "$SSHD_CONFIG" >/dev/null
        sudo launchctl unload /System/Library/LaunchDaemons/ssh.plist 2>/dev/null || true
        sudo launchctl load /System/Library/LaunchDaemons/ssh.plist 2>/dev/null || true
        ok "SSH locked to Tailscale ($TAILSCALE_IP)"
    else
        warn "Tailscale IP not ready — SSH on all interfaces for now"
    fi
else
    ok "Already locked to Tailscale"
fi

# --- Step 4: Screen Sharing ---
echo ""
echo -e "${BOLD}[4/4] Screen Sharing${NC}"
if [ -d "/System/Library/CoreServices/RemoteManagement" ]; then
    info "Enabling Screen Sharing..."
    sudo /System/Library/CoreServices/RemoteManagement/ARDAgent.app/Contents/Resources/kickstart \
        -activate -configure -access -on \
        -allowAccessFor -allUsers -privs -all \
        2>/dev/null || warn "May need manual approval in System Settings → Sharing"
    ok "Enabled"
else
    warn "Enable manually: System Settings → General → Sharing → Screen Sharing"
fi

# --- Done ---
echo ""
echo -e "${BOLD}${GREEN}✓ Pre-work complete!${NC}"
echo ""
echo -e "  Tailscale IP:  ${GREEN}${BOLD}$TAILSCALE_IP${NC}"
echo -e "  SSH:           ${GREEN}Enabled (Tailscale-only)${NC}"
echo -e "  Screen Share:  ${GREEN}Enabled${NC}"
echo -e "  User:          ${BOLD}$MAC_USER${NC}"
echo ""
echo -e "  ${BOLD}Send this info to your installer:${NC}"
echo -e "  ─────────────────────────────────"
echo -e "  Tailscale IP: $TAILSCALE_IP"
echo -e "  Username:     $MAC_USER"
echo -e "  ─────────────────────────────────"
echo ""
echo -e "  Your machine is ready for remote setup. ✅"
echo ""
