#!/usr/bin/env bash

set -euo pipefail

# ============================================================
# PREDEFINED SETTINGS
# ============================================================

SET_NAME="eth0"

DNS1="8.8.8.8"
DNS2="1.1.1.1"

NETPLAN_DIR="/etc/netplan"
NETPLAN_FILE="${NETPLAN_DIR}/01-static.yaml"

# ============================================================
# CHECK ROOT
# ============================================================

if [[ $EUID -ne 0 ]]; then
    echo "ERROR: Run this script as root:"
    echo "sudo $0"
    exit 1
fi

# ============================================================
# CHECK COMMANDS
# ============================================================

for cmd in ip netplan hostnamectl python3; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "ERROR: Required command not found: $cmd"
        exit 1
    fi
done

# ============================================================
# DETECT CURRENT INTERFACE
# ============================================================

INTERFACE=$(ip -4 route show default | awk 'NR==1 {print $5}')

if [[ -z "${INTERFACE:-}" ]]; then
    echo "ERROR: Could not detect default network interface."
    exit 1
fi

echo
echo "Detected interface : $INTERFACE"

# ============================================================
# GET MAC ADDRESS
# ============================================================

MAC_FILE="/sys/class/net/${INTERFACE}/address"

if [[ ! -f "$MAC_FILE" ]]; then
    echo "ERROR: Cannot find MAC address."
    exit 1
fi

MAC=$(cat "$MAC_FILE")

echo "Detected MAC       : $MAC"

# ============================================================
# CURRENT IP
# ============================================================

CURRENT_IP=$(
    ip -4 -o addr show dev "$INTERFACE" scope global |
    awk 'NR==1 {print $4}'
)

if [[ -n "${CURRENT_IP:-}" ]]; then
    echo "Current IP         : $CURRENT_IP"
fi

# ============================================================
# ASK STATIC IP
# ============================================================

echo

while true; do

    if [[ -n "${CURRENT_IP:-}" ]]; then

        read -rp "Enter static IP/CIDR [$CURRENT_IP]: " IP_CIDR

        IP_CIDR=${IP_CIDR:-$CURRENT_IP}

    else

        read -rp "Enter static IP/CIDR (example 192.168.1.50/24): " IP_CIDR

    fi

    if python3 - "$IP_CIDR" <<'PY'
import ipaddress
import sys

try:
    ipaddress.IPv4Interface(sys.argv[1])
except ValueError:
    sys.exit(1)
PY
    then
        break
    fi

    echo
    echo "ERROR: Invalid IP/CIDR."
    echo "Example: 192.168.1.50/24"
    echo

done

# ============================================================
# CURRENT GATEWAY
# ============================================================

CURRENT_GATEWAY=$(
    ip -4 route show default dev "$INTERFACE" |
    awk 'NR==1 {print $3}'
)

echo

if [[ -n "${CURRENT_GATEWAY:-}" ]]; then
    echo "Current gateway: $CURRENT_GATEWAY"
fi

# ============================================================
# ASK GATEWAY
# ============================================================

while true; do

    if [[ -n "${CURRENT_GATEWAY:-}" ]]; then

        read -rp "Enter gateway [$CURRENT_GATEWAY]: " GATEWAY

        GATEWAY=${GATEWAY:-$CURRENT_GATEWAY}

    else

        read -rp "Enter gateway (example 192.168.1.1): " GATEWAY

    fi

    if python3 - "$GATEWAY" <<'PY'
import ipaddress
import sys

try:
    ipaddress.IPv4Address(sys.argv[1])
except ValueError:
    sys.exit(1)
PY
    then
        break
    fi

    echo
    echo "ERROR: Invalid gateway."
    echo "Example: 192.168.1.1"
    echo

done

# ============================================================
# CHECK GATEWAY IS IN SAME SUBNET
# ============================================================

if ! python3 - "$IP_CIDR" "$GATEWAY" <<'PY'
import ipaddress
import sys

interface = ipaddress.IPv4Interface(sys.argv[1])
gateway = ipaddress.IPv4Address(sys.argv[2])

if gateway not in interface.network:
    sys.exit(1)
PY
then

    echo
    echo "WARNING:"
    echo "Gateway $GATEWAY does not appear to be in the"
    echo "same network as $IP_CIDR."
    echo

    read -rp "Continue anyway? [y/N]: " CONTINUE

    if [[ ! "$CONTINUE" =~ ^[Yy]$ ]]; then
        exit 1
    fi

fi

# ============================================================
# ASK HOSTNAME
# ============================================================

CURRENT_HOSTNAME=$(hostnamectl --static)

echo
echo "Current hostname: $CURRENT_HOSTNAME"

while true; do

    read -rp "Enter new hostname [$CURRENT_HOSTNAME]: " NEW_HOSTNAME

    NEW_HOSTNAME=${NEW_HOSTNAME:-$CURRENT_HOSTNAME}

    if [[ "$NEW_HOSTNAME" =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*$ ]]; then
        break
    fi

    echo
    echo "ERROR: Invalid hostname."
    echo "Example: server01"
    echo

done

# ============================================================
# SHOW CONFIGURATION
# ============================================================

echo
echo "============================================================"
echo "                  NEW CONFIGURATION"
echo "============================================================"
echo
echo "Current interface : $INTERFACE"
echo "MAC address       : $MAC"
echo
echo "New interface     : $SET_NAME"
echo "IP address        : $IP_CIDR"
echo "Gateway           : $GATEWAY"
echo "DNS               : $DNS1, $DNS2"
echo "Hostname          : $NEW_HOSTNAME"
echo "Netplan file      : $NETPLAN_FILE"
echo "Permission        : 600"
echo
echo "WARNING:"
echo "Existing Netplan YAML files will be REMOVED."
echo "A backup will be created first."
echo
echo "============================================================"
echo

read -rp "Continue? [y/N]: " CONFIRM

if [[ ! "$CONFIRM" =~ ^[Yy]$ ]]; then
    echo "Cancelled."
    exit 0
fi

# ============================================================
# BACKUP EXISTING NETPLAN
# ============================================================

TIMESTAMP=$(date +%Y%m%d-%H%M%S)

BACKUP_DIR="/root/netplan-backup-${TIMESTAMP}"

echo
echo "Creating backup:"
echo "$BACKUP_DIR"

mkdir -p "$BACKUP_DIR"

find "$NETPLAN_DIR" \
    -maxdepth 1 \
    -type f \
    \( -name "*.yaml" -o -name "*.yml" \) \
    -exec cp -a {} "$BACKUP_DIR/" \;

# ============================================================
# REMOVE ALL EXISTING NETPLAN YAML FILES
# ============================================================

echo
echo "Removing existing Netplan YAML files..."

find "$NETPLAN_DIR" \
    -maxdepth 1 \
    -type f \
    \( -name "*.yaml" -o -name "*.yml" \) \
    -delete

# ============================================================
# CREATE COMPLETELY NEW NETPLAN FILE
# ============================================================

echo
echo "Creating:"
echo "$NETPLAN_FILE"

cat > "$NETPLAN_FILE" <<EOF
network:
  version: 2
  ethernets:
    primary:
      match:
        macaddress: "$MAC"
      set-name: "$SET_NAME"
      dhcp4: false
      addresses:
        - "$IP_CIDR"
      routes:
        - to: default
          via: "$GATEWAY"
      nameservers:
        addresses:
          - "$DNS1"
          - "$DNS2"
EOF

# ============================================================
# SET OWNERSHIP AND PERMISSIONS
# ============================================================

chown root:root "$NETPLAN_FILE"
chmod 600 "$NETPLAN_FILE"

# ============================================================
# SHOW NEW FILE
# ============================================================

echo
echo "============================================================"
echo "NEW NETPLAN FILE"
echo "============================================================"
echo

cat "$NETPLAN_FILE"

echo
echo "============================================================"

echo
echo "File permissions:"

ls -l "$NETPLAN_FILE"

# ============================================================
# VALIDATE NETPLAN
# ============================================================

echo
echo "Validating Netplan..."

if ! netplan generate; then

    echo
    echo "ERROR: Netplan validation FAILED."
    echo
    echo "Restoring previous Netplan files..."

    rm -f "$NETPLAN_FILE"

    if find "$BACKUP_DIR" \
        -maxdepth 1 \
        -type f \
        \( -name "*.yaml" -o -name "*.yml" \) \
        -print -quit | grep -q .; then

        cp -a "$BACKUP_DIR"/*.yaml "$NETPLAN_DIR/" 2>/dev/null || true
        cp -a "$BACKUP_DIR"/*.yml "$NETPLAN_DIR/" 2>/dev/null || true

    fi

    echo
    echo "Previous configuration restored."

    exit 1
fi

echo
echo "Netplan validation: OK"

# ============================================================
# CHANGE HOSTNAME
# ============================================================

echo
echo "Changing hostname:"
echo "$CURRENT_HOSTNAME -> $NEW_HOSTNAME"

hostnamectl set-hostname "$NEW_HOSTNAME"

# ============================================================
# UPDATE /etc/hosts
# ============================================================

if grep -qE '^127\.0\.1\.1[[:space:]]+' /etc/hosts; then

    sed -i \
        "s/^127\.0\.1\.1[[:space:]].*/127.0.1.1 ${NEW_HOSTNAME}/" \
        /etc/hosts

else

    echo "127.0.1.1 ${NEW_HOSTNAME}" >> /etc/hosts

fi

# ============================================================
# FINAL SUMMARY
# ============================================================

echo
echo "============================================================"
echo "                 CONFIGURATION READY"
echo "============================================================"
echo
echo "Hostname      : $NEW_HOSTNAME"
echo "Interface     : $SET_NAME"
echo "MAC           : $MAC"
echo "IP            : $IP_CIDR"
echo "Gateway       : $GATEWAY"
echo "DNS           : $DNS1, $DNS2"
echo
echo "Netplan:"
echo "  $NETPLAN_FILE"
echo
echo "Permissions:"
ls -l "$NETPLAN_FILE"
echo
echo "Backup:"
echo "  $BACKUP_DIR"
echo
echo "============================================================"
echo
echo "WARNING: If connected using SSH, applying Netplan may"
echo "disconnect your current SSH session."
echo

# ============================================================
# APPLY
# ============================================================

read -rp "Apply Netplan now? [y/N]: " APPLY

if [[ "$APPLY" =~ ^[Yy]$ ]]; then

    echo
    echo "Applying Netplan..."

    netplan apply

    sleep 2

    echo
    echo "============================================================"
    echo "                    RESULT"
    echo "============================================================"

    echo
    echo "Hostname:"
    hostnamectl --static

    echo
    echo "Interfaces:"
    ip -br link

    echo
    echo "IP addresses:"
    ip -br -4 addr

    echo
    echo "Routes:"
    ip -4 route

    echo
    echo "Netplan file:"
    ls -l "$NETPLAN_FILE"

    echo
    echo "Configuration completed."

else

    echo
    echo "Configuration was created but NOT applied."
    echo
    echo "Recommended:"
    echo
    echo "  sudo netplan try"
    echo
    echo "Then:"
    echo
    echo "  sudo netplan apply"

fi