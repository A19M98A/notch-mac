#!/usr/bin/env bash
set -euo pipefail

BIN_SRC="${1:-./v2v}"
INSTALL_DIR="${HOME}/.local/bin"
APP_DIR="${HOME}/.local/share/applications"

mkdir -p "$INSTALL_DIR" "$APP_DIR"
cp "$BIN_SRC" "$INSTALL_DIR/v2v"
chmod 755 "$INSTALL_DIR/v2v"

cat > "$APP_DIR/v2v.desktop" <<EOF
[Desktop Entry]
Name=v2v
Comment=Multi-VPN & Routing Group Manager
Exec=${INSTALL_DIR}/v2v ui
Icon=network-vpn
Terminal=false
Type=Application
Categories=Network;Utility;
EOF

echo "Installed v2v to ${INSTALL_DIR}/v2v"
echo "Optional: grant sing-box CAP_NET_ADMIN for passwordless TUN mode:"
echo "  sudo setcap cap_net_admin,cap_net_raw+ep \$(command -v sing-box)"
echo "Launch with: v2v ui"
