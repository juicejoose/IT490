#!/usr/bin/env bash
#
# RabbitMQ Manual Cluster Setup Script for Ubuntu
# ----------------------------------------------------
# This version is fully manual — all node IPs and hostnames
# are defined below and automatically written to:
#   - /etc/hosts
#   - /etc/rabbitmq/cluster_ips.txt
#
# Usage:
#   On master node:
#       sudo ./setup_rabbitmq_cluster.sh master [--ha]
#
#   On joining nodes:
#       sudo ./setup_rabbitmq_cluster.sh join <MASTER_HOSTNAME> <COOKIE_VALUE>
#

set -e

### --- Manual Cluster Configuration --- ###
# Define your cluster members here (IP and hostname)

CLUSTER_NODES=(
  "100.111.184.25 IT490"
  "100.88.178.106 par36it490"
  "100.65.92.116 Justin"
  "100.83.8.45 IT490-FrontEnd"
  "100.66.193.61 IT490_Backend2"
)

### --- Helper Functions --- ###

print_section() {
  echo -e "\n======================================================"
  echo " $1"
  echo "======================================================"
}

update_hosts_file() {
  local hostname=$1
  local ip=$2
  local hosts_file="/etc/hosts"

  # Remove old entry if it exists
  sed -i.bak "/[[:space:]]$hostname$/d" "$hosts_file" || true
  echo "$ip    $hostname" >> "$hosts_file"
  echo "Updated /etc/hosts with: $ip $hostname"
}

write_manual_cluster_list() {
  local cluster_file="$CLUSTER_IP_FILE"
  print_section "Writing manual cluster node list"
  mkdir -p "$(dirname "$cluster_file")"
  : > "$cluster_file"  # clear existing

  for entry in "${CLUSTER_NODES[@]}"; do
    local ip=$(echo "$entry" | awk '{print $1}')
    local host=$(echo "$entry" | awk '{print $2}')
    if [[ -n "$ip" && -n "$host" ]]; then
      echo "$ip $host" >> "$cluster_file"
      update_hosts_file "$host" "$ip"
    fi
  done

  echo "Cluster list written to: $cluster_file"
}

enable_ha_policy() {
  print_section "Configuring HA Mirrored Queues (High Availability)"
  rabbitmqctl set_policy ha-all ".*" \
    '{"ha-mode":"all","ha-sync-mode":"automatic"}' \
    --priority 0 --apply-to queues
  echo "HA mirroring policy applied successfully."
}

enable_management_dashboard() {
  print_section "Enabling RabbitMQ Management Dashboard"
  rabbitmq-plugins enable rabbitmq_management >/dev/null 2>&1 || true
  systemctl restart rabbitmq-server
  echo "RabbitMQ Management Plugin enabled."
}

show_dashboard_info() {
  local ip=$1
  echo
  echo "RabbitMQ Management Dashboard Info:"
  echo "-----------------------------------"
  echo "URL: http://$ip:15672"
  echo "Default Login: guest / guest"
  echo "To allow remote dashboard access:"
  echo "   sudo rabbitmqctl set_permissions -p / guest \".*\" \".*\" \".*\""
  echo "   sudo rabbitmqctl set_user_tags guest administrator"
}

### --- Constants --- ###
CLUSTER_IP_FILE="/etc/rabbitmq/cluster_ips.txt"

### --- Sanity Checks --- ###
if [[ $EUID -ne 0 ]]; then
  echo "Please run this script as root (use sudo)."
  exit 1
fi

if [[ $# -lt 1 ]]; then
  echo "Usage:"
  echo "  $0 master [--ha]"
  echo "  $0 join <MASTER_HOSTNAME> <COOKIE_VALUE>"
  exit 1
fi

ROLE=$1
HA_MODE=false
if [[ "$2" == "--ha" ]]; then
  HA_MODE=true
fi

### --- Master Node Setup --- ###
if [[ "$ROLE" == "master" ]]; then
  print_section "Setting up RabbitMQ Master Node"

  HOSTNAME=$(hostname)
  mkdir -p /etc/rabbitmq
  write_manual_cluster_list

  NODE_IP=$(grep -w "$HOSTNAME" "$CLUSTER_IP_FILE" | awk '{print $1}')
  COOKIE_FILE="/var/lib/rabbitmq/.erlang.cookie"
  COOKIE_VALUE=$(cat "$COOKIE_FILE")

  echo "Hostname: $HOSTNAME"
  echo "Node IP: $NODE_IP"
  echo "Erlang Cookie: $COOKIE_VALUE"

  enable_management_dashboard
  show_dashboard_info "$NODE_IP"

  if [[ "$HA_MODE" == true ]]; then
    enable_ha_policy
  fi

  echo
  echo "Master node setup complete."
  echo "Run this on joining nodes:"
  echo "  sudo ./setup_rabbitmq_cluster.sh join $HOSTNAME \"$COOKIE_VALUE\""
  rabbitmqctl cluster_status
  exit 0
fi

### --- Joining Node Setup --- ###
if [[ "$ROLE" == "join" ]]; then
  if [[ $# -lt 3 ]]; then
    echo "Usage: $0 join <MASTER_HOSTNAME> <COOKIE_VALUE>"
    exit 1
  fi

  MASTER_HOST=$2
  COOKIE_VALUE=$3

  print_section "Joining RabbitMQ Cluster ($MASTER_HOST)"

  NODE_HOSTNAME=$(hostname)
  mkdir -p /etc/rabbitmq
  write_manual_cluster_list

  NODE_IP=$(grep -w "$NODE_HOSTNAME" "$CLUSTER_IP_FILE" | awk '{print $1}')
  MASTER_IP=$(grep -w "$MASTER_HOST" "$CLUSTER_IP_FILE" | awk '{print $1}')

  echo "Node Hostname: $NODE_HOSTNAME"
  echo "Node IP: $NODE_IP"
  echo "Master IP: $MASTER_IP"

  echo "Setting Erlang cookie..."
  echo "$COOKIE_VALUE" | tee /var/lib/rabbitmq/.erlang.cookie >/dev/null
  chown rabbitmq:rabbitmq /var/lib/rabbitmq/.erlang.cookie
  chmod 400 /var/lib/rabbitmq/.erlang.cookie

  echo "Restarting RabbitMQ..."
  systemctl restart rabbitmq-server

  echo "Resetting previous cluster state..."
  rabbitmqctl stop_app || true
  rabbitmqctl reset || true

  echo "Joining cluster with master node..."
  rabbitmqctl join_cluster "rabbit@$MASTER_HOST"

  echo "Starting RabbitMQ..."
  rabbitmqctl start_app

  echo "Node successfully joined the cluster."
  rabbitmqctl cluster_status

  enable_management_dashboard
  show_dashboard_info "$NODE_IP"

  exit 0
fi

echo "Invalid mode. Use 'master' or 'join'."
exit 1