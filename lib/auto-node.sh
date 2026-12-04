#!/bin/bash
# Auto-node provisioning: resource detection, node creation, wings config,
# auto-green node, and external daemon port restriction check.
# Sourced/run after panel + wings installation. Requires /tmp/lib.sh loaded.

set -e -o pipefail

AUTO_NODE_DIR="/var/www/pterodactyl"
WINGS_CFG="/etc/pterodactyl/config.yml"

auto_node_output() { output "$*"; }

auto_node_resource_report() {
  TOTAL_RAM_MB=$(awk '/MemTotal/ {printf "%d", $2/1024}' /proc/meminfo)
  AVAIL_RAM_MB=$(awk '/MemAvailable/ {printf "%d", $2/1024}' /proc/meminfo)
  SWAP_MB=$(awk '/SwapTotal/ {printf "%d", $2/1024}' /proc/meminfo)
  DISK_TOTAL_GB=$(df -BG / | awk 'NR==2 {gsub("G","",$2); print $2}')
  DISK_AVAIL_GB=$(df -BG / | awk 'NR==2 {gsub("G","",$4); print $4}')

  output "----------------------------------------"
  output "VPS resource detection"
  output "  RAM total    : ${TOTAL_RAM_MB} MB (available: ${AVAIL_RAM_MB} MB, swap: ${SWAP_MB} MB)"
  output "  Disk total   : ${DISK_TOTAL_GB} GB (available: ${DISK_AVAIL_GB} GB)"

  # auto-size the node: reserve resources for the panel and OS
  NODE_RAM=$(( AVAIL_RAM_MB > 2048 ? AVAIL_RAM_MB - 1024 : AVAIL_RAM_MB / 2 ))
  [ "$NODE_RAM" -lt 512 ] && NODE_RAM=512
  NODE_DISK=$(( DISK_AVAIL_GB > 20 ? DISK_AVAIL_GB - 10 : DISK_AVAIL_GB / 2 ))
  [ "$NODE_DISK" -lt 5 ] && NODE_DISK=5
  output "  Node sizing  : ${NODE_RAM} MB memory / ${NODE_DISK} GB disk (panel+OS reserved)"
  if [ "$TOTAL_RAM_MB" -lt 1536 ]; then
    warning "Low RAM (${TOTAL_RAM_MB} MB). Panel + Wings + Docker may be tight."
    [ "$SWAP_MB" -eq 0 ] && warning "No swap detected. Creating swap before continuing is recommended."
  fi
  [ "$DISK_AVAIL_GB" -lt 15 ] && warning "Less than 15 GB free disk. Panel + Docker images may not fit comfortably."
  output "----------------------------------------"
}

auto_node_create() {
  local node_name
  node_name=$(hostname -s | tr ' ' '_')
  output "Creating location and node using panel internals (no manual UI steps)..."

  cd "$AUTO_NODE_DIR"

  # write the provisioning PHP as a file — avoids shell/PsySH quoting issues entirely
  export AUTO_NODE_NAME="$node_name" AUTO_NODE_FQDN="$FQDN_NODE"
  export AUTO_NODE_RAM="$NODE_RAM" AUTO_NODE_DISK="$NODE_DISK"
  cat > "$AUTO_NODE_DIR/provision.php" <<'PHPEOF'
<?php
use Illuminate\Support\Facades\Crypt;
use Illuminate\Support\Facades\DB;

$name = getenv('AUTO_NODE_NAME');
$fqdn = getenv('AUTO_NODE_FQDN');
$ram = (int) getenv('AUTO_NODE_RAM');
$disk = ((int) getenv('AUTO_NODE_DISK')) * 1024; // input is GB — panel expects MB

$loc = Pterodactyl\Models\Location::where('short', 'loc1')->first();
if (!$loc) {
    $loc = app(Pterodactyl\Services\Locations\LocationCreationService::class)->handle(['short' => 'loc1', 'long' => 'Primary location']);
}

$node = DB::table('nodes')->where('name', $name)->first();
$created = false;
if (!$node) {
    $created = true;
    app(Pterodactyl\Services\Nodes\NodeCreationService::class)->handle([
        'name' => $name,
        'description' => 'Auto-provisioned by pterodactyl-installer (auto-green)',
        'location_id' => $loc->id,
        'fqdn' => $fqdn,
        'scheme' => 'https',
        'behind_proxy' => 0,
        'public' => 1,
        'maintenance_mode' => 0,
        'memory' => $ram,
        'memory_overallocate' => 0,
        'disk' => $disk,
        'disk_overallocate' => 0,
        'upload_size' => 100,
        'daemonListen' => 8080,
        'daemonSFTP' => 2022,
        'daemonBase' => '/var/lib/pterodactyl/volumes',
    ]);
    $node = DB::table('nodes')->where('name', $name)->first();
}

$raw = DB::table('nodes')->where('id', $node->id)->first();
$tok = Crypt::decryptString($raw->daemon_token);
// panel stores the token encrypted AND serialized (s:64:"...";) — unwrap it
if (preg_match('/^s:\d+:"(.+)";$/s', $tok, $m)) { $tok = $m[1]; }
echo json_encode(['id' => $node->id, 'uuid' => $raw->uuid, 'tid' => $raw->daemon_token_id, 'tok' => $tok, 'created' => $created ? '1' : '0']);
PHPEOF

  AUTO_NODE_JSON=$(php artisan tinker --execute 'require "/var/www/pterodactyl/provision.php";' 2>/dev/null | tail -1)

  AUTO_NODE_ID=$(echo "$AUTO_NODE_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
  [ -n "$AUTO_NODE_ID" ] || { error "Node creation failed — see /var/log/pterodactyl-installer.log"; exit 1; }
  output "Node created: id=${AUTO_NODE_ID} (${node_name})"
}

auto_node_wings_config() {
  mkdir -p /etc/pterodactyl /var/lib/pterodactyl/volumes /var/lib/pterodactyl/backups

  echo "$AUTO_NODE_JSON" | python3 -c '
import json,sys
d=json.load(sys.stdin)
print(d["uuid"], d["tid"], d["tok"])' > /tmp/auto-node-vars
  local NODE_UUID NODE_TID NODE_TOK
  read -r NODE_UUID NODE_TID NODE_TOK < /tmp/auto-node-vars
  rm -f /tmp/auto-node-vars

  if [ -f "/etc/letsencrypt/live/${FQDN_NODE}/fullchain.pem" ]; then
    SSL_LINES="    enabled: true
    cert: /etc/letsencrypt/live/${FQDN_NODE}/fullchain.pem
    key: /etc/letsencrypt/live/${FQDN_NODE}/privkey.pem"
  else
    SSL_LINES="    enabled: false"
  fi

# wings remote = the PANEL url (from .env APP_URL), not the node fqdn
  PANEL_URL=$(grep -oP '^APP_URL=\K.*' /var/www/pterodactyl/.env 2>/dev/null || true)
  [ -n "$PANEL_URL" ] || PANEL_URL="https://$FQDN_NODE"
  cat > "$WINGS_CFG" <<EOF
debug: false
uuid: $NODE_UUID
token_id: "$NODE_TID"
token: "$NODE_TOK"
api:
  host: 0.0.0.0
  port: 8080
  ssl:
$SSL_LINES
  upload_limit: 100
system:
  data: /var/lib/pterodactyl/volumes
  configuration_directory: /etc/pterodactyl
  sftp:
    bind_port: 2022
  backup:
    directory: /var/lib/pterodactyl/backups
  crash_detection:
    enabled: true
remote: $PANEL_URL
allowed_origins: []
allow_cors_private_network: false
auto_update:
  enabled: false
EOF

  systemctl enable --now wings
  systemctl restart wings
  sleep 5
  systemctl is-active --quiet wings \
    && output "Wings is active — the node should show GREEN in the panel." \
    || { error "Wings failed to start — check: journalctl -u wings"; exit 1; }
}

auto_node_port_check() {
  output "Checking daemon port 8080 from OUTSIDE the VPS (provider firewalls are invisible from inside)..."
  local test_id res
  test_id=$(curl -s -m 15 -H "Accept: application/json" \
    "https://check-host.net/check-tcp?host=${FQDN_NODE}:8080&max_nodes=2" | \
    python3 -c 'import json,sys; print(json.load(sys.stdin).get("request_id",""))' 2>/dev/null || true)

  if [ -z "$test_id" ]; then
    warning "Could not verify port 8080 externally (checker unreachable)."
    warning "If the node shows OFFLINE in the panel, run option [1] again and choose the port fix."
    return 0
  fi

  res="pending"
  for _ in $(seq 1 10); do
    sleep 3
    res=$(curl -s -m 15 -H "Accept: application/json" "https://check-host.net/check-result/${test_id}" | \
      python3 -c '
import json,sys
r=json.load(sys.stdin)
vals=[v for v in r.values() if isinstance(v,list) and v]
if not vals: print("pending"); raise SystemExit
ok=False
for v in vals:
    for item in v:
        if isinstance(item,dict) and item.get("address"): ok=True
        elif isinstance(item,list) and item and isinstance(item[0],bool) and item[0]: ok=True
print("open" if ok else "closed")' 2>/dev/null || echo "pending")
    [ "$res" != "pending" ] && break
  done

  case "$res" in
    open)
      output "Port 8080 is reachable from outside — no routing fix needed."
      output "Node is GREEN. Panel: https://${FQDN_PANEL}"
      ;;
    closed)
      output "----------------------------------------"
      warning "PORT 8080 IS RESTRICTED by a provider-level firewall (common on free-tier VPS)."
      warning "The panel and players CANNOT reach the daemon on 8080."
      output "The fix routes the daemon through nginx on port 443:"
      output "  - nginx 443 proxy -> wings on 127.0.0.1:8080"
      output "  - panel side: behind_proxy=true, daemon port = 443"
      output "  - wings switched to plain HTTP behind the proxy"
      echo -n "* Apply the 443 daemon port fix now? (y/N): "
      read -r ANSWER
      if [ "$(echo "$ANSWER" | tr '[:upper:]' '[:lower:]')" = "y" ]; then
        bash "$(dirname "$0")/fix-port.sh" 2>/dev/null || bash "/tmp/fix-port.sh" || {
          error "Fix failed — rerun this installer and choose the port fix option."
        }
      else
        warning "Skipped. The node will show OFFLINE in the panel until the port fix is applied."
        warning "Fix it later with: install option [1] (Fix daemon port)."
      fi
      ;;
    *)
      warning "Could not verify port 8080 externally. If the node shows OFFLINE, apply the daemon port fix."
      ;;
  esac
}
