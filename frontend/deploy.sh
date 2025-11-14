#!/bin/bash
set -e

##########################################
# CLUSTER CONFIG (your 5 machines)       #
##########################################

# Floating VIP (on tailscale0), advertised via Tailscale routes
VIP_IP="10.0.2.200"
VIP_CIDR="/32"

# Tailscale IPs and priorities
NODE1_NAME="it490-frontend";  NODE1_TS="100.83.8.45";   NODE1_ROLE="MASTER"; NODE1_PRIO=200
NODE2_NAME="par36it490";      NODE2_TS="100.88.178.106";NODE2_ROLE="BACKUP"; NODE2_PRIO=150
NODE3_NAME="justin";          NODE3_TS="100.65.92.116"; NODE3_ROLE="BACKUP"; NODE3_PRIO=120
NODE4_NAME="it490-messenger"; NODE4_TS="100.111.184.25";NODE4_ROLE="BACKUP"; NODE4_PRIO=100
NODE5_NAME="it490-backend2";  NODE5_TS="100.66.193.61"; NODE5_ROLE="BACKUP"; NODE5_PRIO=50

TS_IF="tailscale0"

##########################################
# ROOT CHECK                             #
##########################################

if [ "$EUID" -ne 0 ]; then
  echo "❌ Please run this script with sudo:"
  echo "   sudo bash $(basename "$0")"
  exit 1
fi

##########################################
# NODE SELECTION                         #
##########################################

echo "================ MOODVIES CLUSTER DEPLOY ================"
echo "Which machine is this?"
echo "  1) $NODE1_NAME   ($NODE1_TS) [MASTER]"
echo "  2) $NODE2_NAME   ($NODE2_TS)"
echo "  3) $NODE3_NAME   ($NODE3_TS)"
echo "  4) $NODE4_NAME   ($NODE4_TS)"
echo "  5) $NODE5_NAME   ($NODE5_TS)"
echo "========================================================="
read -rp "Enter choice [1-5]: " NODE_CHOICE

case "$NODE_CHOICE" in
  1) NODE_NAME="$NODE1_NAME"; NODE_IP="$NODE1_TS"; NODE_STATE="$NODE1_ROLE"; NODE_PRIO=$NODE1_PRIO ;;
  2) NODE_NAME="$NODE2_NAME"; NODE_IP="$NODE2_TS"; NODE_STATE="$NODE2_ROLE"; NODE_PRIO=$NODE2_PRIO ;;
  3) NODE_NAME="$NODE3_NAME"; NODE_IP="$NODE3_TS"; NODE_STATE="$NODE3_ROLE"; NODE_PRIO=$NODE3_PRIO ;;
  4) NODE_NAME="$NODE4_NAME"; NODE_IP="$NODE4_TS"; NODE_STATE="$NODE4_ROLE"; NODE_PRIO=$NODE4_PRIO ;;
  5) NODE_NAME="$NODE5_NAME"; NODE_IP="$NODE5_TS"; NODE_STATE="$NODE5_ROLE"; NODE_PRIO=$NODE5_PRIO ;;
  *) echo "❌ Invalid choice"; exit 1 ;;
esac

echo "✔ Node: $NODE_NAME ($NODE_IP)  State: $NODE_STATE, Priority: $NODE_PRIO"

##########################################
# APP USER & PROJECT PATH                #
##########################################

DEFAULT_USER="${SUDO_USER:-$USER}"
read -rp "Enter the Linux username that owns the project files [${DEFAULT_USER}]: " APP_USER
APP_USER=${APP_USER:-$DEFAULT_USER}

DEFAULT_PROJECT="/home/${APP_USER}/front-end/Capstone-Group-07/frontend"
read -rp "Enter project directory [${DEFAULT_PROJECT}]: " PROJECT_DIR
PROJECT_DIR=${PROJECT_DIR:-$DEFAULT_PROJECT}

while [ ! -d "$PROJECT_DIR" ]; do
  echo "❌ Directory '$PROJECT_DIR' does not exist."
  read -rp "Please enter a valid project directory: " PROJECT_DIR
done

echo "✔ Using project directory: $PROJECT_DIR"
echo "✔ Services will run as user: $APP_USER"

##########################################
# TAILSCALE INTERFACE                    #
##########################################

if ! ip link show "$TS_IF" >/dev/null 2>&1; then
  echo "❌ Interface '$TS_IF' not found. Is Tailscale running?"
  ip addr
  exit 1
fi

echo "✔ Using Tailscale interface: $TS_IF"

##########################################
# ENABLE IP FORWARDING                   #
##########################################

echo "✔ Enabling IPv4 forwarding (required for routes/VIP)..."
SYSCTL_FILE="/etc/sysctl.d/99-moodvies.conf"
echo "net.ipv4.ip_forward=1" | tee "$SYSCTL_FILE" >/dev/null
sysctl --system >/dev/null

##########################################
# INSTALL REQUIRED PACKAGES              #
##########################################

echo "✔ Checking required packages..."

REQUIRED_PKGS=(haproxy keepalived php php-cli curl git unzip)
MISSING_PKGS=()

for PKG in "${REQUIRED_PKGS[@]}"; do
  if dpkg -s "$PKG" >/dev/null 2>&1; then
    echo "   → $PKG already installed ✔"
  else
    echo "   → $PKG missing, will install"
    MISSING_PKGS+=("$PKG")
  fi
done

if [ ${#MISSING_PKGS[@]} -gt 0 ]; then
  echo "✔ Installing: ${MISSING_PKGS[*]}"
  apt update -y
  apt install -y "${MISSING_PKGS[@]}"
else
  echo "✔ All required packages installed."
fi

##########################################
# STOP APACHE/NGINX (FREE PORT 80)       #
##########################################

echo "✔ Stopping Apache & Nginx (freeing port 80)..."
systemctl stop apache2 2>/dev/null || true
systemctl disable apache2 2>/dev/null || true
systemctl stop nginx 2>/dev/null || true
systemctl disable nginx 2>/dev/null || true
fuser -k 80/tcp 2>/dev/null || true

##########################################
# ASK FOR NPM PATH (OR AUTO-DETECT)      #
##########################################

echo
echo "================ NODE / NPM CONFIG =================="
echo "We need a way to run: npm run dev"
echo "You can either:"
echo "  1) Enter full path to npm (recommended for NVM)"
echo "  2) Leave blank and I'll try to auto-detect."
echo

read -rp "Full path to npm binary (leave blank to auto-detect): " NPM_PATH

if [ -z "$NPM_PATH" ]; then
  echo "✔ Trying to auto-detect npm for user ${APP_USER}..."
  NPM_PATH=$(sudo -u "${APP_USER}" bash -lc 'command -v npm 2>/dev/null || true')
fi

if [ -n "$NPM_PATH" ]; then
  echo "✔ npm found at: $NPM_PATH"
  NPM_DIR=$(dirname "$NPM_PATH")
  USE_DIRECT_NPM=1
else
  echo "⚠ WARN: npm path could not be determined."
  echo "   Vite service will rely on the user's login shell PATH via bash -lc."
  USE_DIRECT_NPM=0
fi

##########################################
# SYSTEMD: VITE DEV SERVER               #
##########################################

echo "✔ Creating moodvies-vite.service..."

if [ "$USE_DIRECT_NPM" -eq 1 ]; then
  VITE_EXECSTART="${NPM_PATH} run dev -- --host 0.0.0.0 --port 7012"
  VITE_ENV="Environment=PATH=${NPM_DIR}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
else
  VITE_EXECSTART="/bin/bash -lc \"cd ${PROJECT_DIR} && npm run dev -- --host 0.0.0.0 --port 7012\""
  VITE_ENV=""
fi

cat >/etc/systemd/system/moodvies-vite.service <<EOF
[Unit]
Description=Vite Frontend Dev Server (Moodvies)
After=network.target

[Service]
Type=simple
User=${APP_USER}
WorkingDirectory=${PROJECT_DIR}
${VITE_ENV}
ExecStart=${VITE_EXECSTART}
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

##########################################
# SYSTEMD: PHP API SERVER                #
##########################################

echo "✔ Creating moodvies-php.service..."

cat >/etc/systemd/system/moodvies-php.service <<EOF
[Unit]
Description=PHP API Dev Server (Moodvies)
After=network.target

[Service]
Type=simple
User=${APP_USER}
WorkingDirectory=${PROJECT_DIR}
ExecStart=/usr/bin/php -S 0.0.0.0:8080 -t api
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable moodvies-vite moodvies-php
systemctl restart moodvies-vite moodvies-php

##########################################
# HAPROXY CONFIG                         #
##########################################

echo "✔ Writing HAProxy config..."

cat >/etc/haproxy/haproxy.cfg <<'EOF'
global
    log /dev/log local0
    log /dev/log local1 notice
    daemon
    maxconn 4096

defaults
    log     global
    mode    http
    option  httplog
    option  dontlognull
    option  forwardfor
    timeout connect 5s
    timeout client  50s
    timeout server  50s

frontend http_front
    bind *:80

    acl is_api path_beg -i /api/
    use_backend api_backend if is_api
    default_backend vite_frontend

backend vite_frontend
    mode http
    server local_vite 127.0.0.1:7012 check

backend api_backend
    mode http
    http-request set-path %[path,regsub(^/api/,/)]
    server local_php 127.0.0.1:8080 check
EOF

echo "✔ Validating HAProxy config..."
haproxy -c -f /etc/haproxy/haproxy.cfg
systemctl enable haproxy
systemctl restart haproxy

##########################################
# HEALTH CHECK SCRIPT FOR KEEPALIVED     #
##########################################

echo "✔ Creating /usr/local/bin/check_stack.sh..."

cat >/usr/local/bin/check_stack.sh <<'EOF'
#!/bin/bash
curl -sS --max-time 3 http://127.0.0.1/ >/dev/null || exit 1
curl -sS --max-time 3 http://127.0.0.1:8080/ >/dev/null || exit 1
exit 0
EOF

chmod +x /usr/local/bin/check_stack.sh

##########################################
# KEEPALIVED CONFIG (VRRP + VIP)         #
##########################################

PEERS_BLOCK=$(for ip in "$NODE1_TS" "$NODE2_TS" "$NODE3_TS" "$NODE4_TS" "$NODE5_TS"; do
  [ "$ip" = "$NODE_IP" ] && continue
  echo "        $ip"
done)

echo "✔ Writing /etc/keepalived/keepalived.conf..."

cat >/etc/keepalived/keepalived.conf <<EOF
vrrp_script chk_stack {
    script "/usr/local/bin/check_stack.sh"
    interval 3
    weight 20
}

vrrp_instance VI_1 {
    state ${NODE_STATE}
    interface ${TS_IF}
    virtual_router_id 83
    priority ${NODE_PRIO}
    advert_int 1

    unicast_src_ip ${NODE_IP}
    unicast_peer {
${PEERS_BLOCK}
    }

    authentication {
        auth_type PASS
        auth_pass Capstone
    }

    virtual_ipaddress {
        ${VIP_IP}${VIP_CIDR} dev ${TS_IF}
    }

    track_script {
        chk_stack
    }
}
EOF

systemctl enable keepalived
systemctl restart keepalived

##########################################
# OPTIONAL: OPEN TERMINALS FOR LOGS      #
##########################################

if command -v gnome-terminal >/dev/null 2>&1; then
  echo "✔ Launching log terminals (GUI detected)..."
  sudo -u "${APP_USER}" gnome-terminal -- bash -lc "echo 'Vite logs'; journalctl -fu moodvies-vite"
  sudo -u "${APP_USER}" gnome-terminal -- bash -lc "echo 'PHP API logs'; journalctl -fu moodvies-php"
else
  echo "ℹ gnome-terminal not found; skipping GUI log windows."
fi

##########################################
# SUMMARY & NEXT STEPS                   #
##########################################

echo
echo "########################################################"
echo " Deployment complete on ${NODE_NAME}!"
echo " User:       ${APP_USER}"
echo " Project:    ${PROJECT_DIR}"
echo " Node TS IP: ${NODE_IP}"
echo " Role:       ${NODE_STATE}"
echo " Priority:   ${NODE_PRIO}"
echo " Interface:  ${TS_IF}"
echo " VIP:        ${VIP_IP}${VIP_CIDR}"
echo "########################################################"
echo
echo "NEXT STEPS (only once per node, outside this script):"
echo
echo "  1) Advertise VIP route via Tailscale on each node:"
echo "       sudo tailscale up --advertise-routes=${VIP_IP}${VIP_CIDR} --ssh"
echo
echo "  2) In the Tailscale admin UI, approve route:"
echo "       ${VIP_IP}${VIP_CIDR}"
echo
echo "  3) Test locally on each node:"
echo "       curl -I http://127.0.0.1/"
echo "       curl -I http://127.0.0.1:7012"
echo "       curl -I http://127.0.0.1:8080"
echo
echo "After routes are approved, any Tailscale client can hit:"
echo "  http://${VIP_IP}"
echo
echo "Run this script on EACH of the 5 machines, choosing the right node #."
echo "Keepalived will float the VIP; HAProxy will send / → Vite and /api/* → PHP."
echo "########################################################"
