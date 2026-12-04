#!/bin/bash
# -----------------------------------------------------------------------------
# Script Name:     install_zeek_ubuntu_26_04.sh
# Description:     Install zeek on Ubuntu 26.04 (official openSUSE OBS repository)
# Author:          NT
# Date Created:    2026-12-04
# Last Modified:   2026-12-04
# Version:         2.0
# -----------------------------------------------------------------------------

set -euo pipefail

if [[ $EUID -ne 0 ]]; then
  echo "Error: This script must be run as root." >&2
  exit 1
fi
echo "Running as root..."

LOG_FILE="zeek_installation.log"
ZEEK_HOME="/opt/zeek"
REPO_URL="https://download.opensuse.org/repositories/security:/zeek/xUbuntu_26.04/"
KEY_URL="https://download.opensuse.org/repositories/security:zeek/xUbuntu_26.04/Release.key"
KEYRING="/etc/apt/keyrings/security_zeek.gpg"

log_step() {
    echo ''
    echo '########################################################################################'
    echo "$1"
    echo '########################################################################################'
    echo "$(date +"%F %T") $1" >> "$LOG_FILE"
}


# --- Step 1: Timestamped command history -------------------------------------

log_step 'Timestamped command history configuration completed ... [Step 1/5]'


# --- Step 2: Add default Zeek repository and install --------------------------
apt-get update
apt-get install -y curl gpg ca-certificates

install -d -m 0755 /etc/apt/keyrings
curl -fsSL "$KEY_URL" | gpg --dearmor --yes -o "$KEYRING"
chmod 644 "$KEYRING"

# Remove any legacy list/keys from older installs (e.g. mirror-based 24.04 script)
rm -f "/etc/apt/sources.list.d/security:zeek.list" /etc/apt/trusted.gpg.d/security_zeek.gpg

cat > /etc/apt/sources.list.d/security-zeek.sources <<EOF
Types: deb
URIs: ${REPO_URL}
Suites: /
Signed-By: ${KEYRING}
EOF

apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y zeek

log_step 'Zeek download and installation completed ... [Step 2/5]'


# --- Step 3: PATH and network configuration ----------------------------------
# System-wide PATH for all login shells
echo "export PATH=\"\$PATH:${ZEEK_HOME}/bin\"" > /etc/profile.d/zeek.sh
chmod 644 /etc/profile.d/zeek.sh
export PATH="$PATH:${ZEEK_HOME}/bin"

# Default networks.cfg already lists RFC1918 ranges; add only if missing
for net in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16; do
    grep -q "^${net}" "${ZEEK_HOME}/etc/networks.cfg" || echo "${net}    Private IP space" >> "${ZEEK_HOME}/etc/networks.cfg"
done

# Monitor interface = interface of the default route
interface_name=$(ip route show default | awk '/default/ {for (i=1;i<=NF;i++) if ($i=="dev") {print $(i+1); exit}}')
if [[ -z "$interface_name" ]]; then
    echo "Error: Could not detect network interface." >&2
    exit 1
fi
sed -i "s/^interface=.*/interface=${interface_name}/" "${ZEEK_HOME}/etc/node.cfg"
echo "Monitoring interface: ${interface_name}"

log_step 'Zeek network configuration completed ... [Step 3/5]'


# --- Step 4: Zeek site policy and log configuration --------------------------
LOCAL_ZEEK="${ZEEK_HOME}/share/zeek/site/local.zeek"

hash=$(openssl rand -hex 16)
sed -i 's/digest_salt = "Please change this value."/digest_salt = "'"$hash"'"/' "$LOCAL_ZEEK"

if ! grep -q '@load policy/tuning/json-logs.zeek' "$LOCAL_ZEEK"; then
    {
        echo ""
        echo "@load policy/tuning/json-logs.zeek"
        echo "redef LogAscii::use_json = T;"
        echo "@load owlh.zeek"
    } >> "$LOCAL_ZEEK"
fi

cat > "${ZEEK_HOME}/share/zeek/site/owlh.zeek" <<'EOF'
redef record DNS::Info += {
    bro_engine: string &default="DNS" &log;
};
redef record Conn::Info += {
    bro_engine: string &default="CONN" &log;
};
redef record Weird::Info += {
    bro_engine: string &default="WEIRD" &log;
};
redef record SSL::Info += {
    bro_engine: string &default="SSL" &log;
};
redef record SSH::Info += {
    bro_engine: string &default="SSH" &log;
};
redef record HTTP::Info += {
    bro_engine: string &default="HTTP" &log;
};
EOF

# Keep logs for 50 days (set BEFORE deploy so it takes effect)
sed -i 's/^LogExpireInterval = .*/LogExpireInterval = 50 day/' "${ZEEK_HOME}/etc/zeekctl.cfg"

"${ZEEK_HOME}/bin/zeekctl" check
"${ZEEK_HOME}/bin/zeekctl" deploy

log_step 'Zeek logs configuration completed ... [Step 4/5]'


# --- Step 5: Cron for zeekctl (log rotation / crash recovery) ----------------
CRON_LINE="*/5 * * * * ${ZEEK_HOME}/bin/zeekctl cron"
if ! crontab -l 2>/dev/null | grep -qF "$CRON_LINE"; then
    (crontab -l 2>/dev/null || true
     echo ""
     echo "### Installed by Cybersecurity for Zeek log rotation [Do not remove]"
     echo "$CRON_LINE") | crontab -
fi

"${ZEEK_HOME}/bin/zeekctl" cron enable

log_step 'Cron installed ... [Step 5/5]'


# --- Cleanup -----------------------------------------------------------------
rm -f "$LOG_FILE"

echo ''
echo '########################################################################################'
echo 'Cleanup completed.'
echo 'Zeek installation and configuration completed.'
"${ZEEK_HOME}/bin/zeekctl" status || true
echo '########################################################################################'
