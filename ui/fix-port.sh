#!/bin/bash

set -e -o pipefail

######################################################################################
#                                                                                    #
# Project 'pterodactyl-installer' (Lyyncode fork)                                    #
#                                                                                    #
# Fix: daemon port 8080 restricted by provider firewall -> route via nginx on 443    #
#                                                                                    #
######################################################################################

WINGS_CFG="/etc/pterodactyl/config.yml"
PANEL_DIR="/var/www/pterodactyl"

command -v python3 >/dev/null || apt-get install -y python3

[ -f "$WINGS_CFG" ] || { echo "* ERROR: $WINGS_CFG not found — install the panel first."; exit 1; }
[ -d "$PANEL_DIR" ] || { echo "* ERROR: panel not installed."; exit 1; }

echo "* Fix mode: wings behind nginx on 443 (8080 restricted)"

# determine the node FQDN
NODE_FQDN=$(cd "$PANEL_DIR" && php artisan tinker --execute 'echo Pterodactyl\Models\Node::first()->fqdn;' 2>/dev/null | tail -1)
[ -n "$NODE_FQDN" ] || { echo "* ERROR: cannot determine node FQDN"; exit 1; }
echo "* Node FQDN: $NODE_FQDN"

# ensure a certificate exists for the node FQDN
if [ ! -f "/etc/letsencrypt/live/$NODE_FQDN/fullchain.pem" ]; then
  echo "* Obtaining Let's Encrypt certificate for $NODE_FQDN..."
  certbot certonly --nginx -d "$NODE_FQDN" --non-interactive --agree-tos \
    -m "admin@${NODE_FQDN#*.}" \
    || { echo "* ERROR: certificate failed — check DNS A-record for $NODE_FQDN"; exit 1; }
fi

# match the wings API scheme (ssl enabled in /etc/pterodactyl/config.yml -> https)
if grep -A1 '^  ssl:' /etc/pterodactyl/config.yml 2>/dev/null | grep -q 'enabled: true'; then
  PROXY_SCHEME="https"
  PROXY_SSL_VERIFY="    proxy_ssl_verify off;"
else
  PROXY_SCHEME="http"
  PROXY_SSL_VERIFY=""
fi

# nginx 443 proxy -> wings on 127.0.0.1:8080
cat > "/etc/nginx/sites-available/${NODE_FQDN}-proxy.conf" <<EOF
server {
    listen 443 ssl;
    server_name $NODE_FQDN;

    ssl_certificate /etc/letsencrypt/live/$NODE_FQDN/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/$NODE_FQDN/privkey.pem;

    location / {
        proxy_pass $PROXY_SCHEME://127.0.0.1:8080;
$PROXY_SSL_VERIFY
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto https;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_request_buffering off;
        proxy_buffering off;
        client_max_body_size 0;
    }
}
EOF
ln -sf "/etc/nginx/sites-available/${NODE_FQDN}-proxy.conf" "/etc/nginx/sites-enabled/${NODE_FQDN}-proxy.conf"
nginx -t && systemctl reload nginx
echo "* nginx proxy active on 443"

# wings -> plain HTTP behind the proxy
python3 - <<'PY'
import re
p='/etc/pterodactyl/config.yml'
s=open(p).read()
s=re.sub(r'(api:\n(?:[ \t]+.*\n)*?[ \t]+ssl:\n)[ \t]+enabled: true\n', r'\1    enabled: false\n', s)
s=re.sub(r'[ \t]+cert: .*\n', '', s)
s=re.sub(r'[ \t]+key: .*\n', '', s)
open(p,'w').write(s)
PY

# panel side: behind_proxy + daemon port 443 (the panel always appends the port)
cd "$PANEL_DIR"
php artisan tinker --execute '
use Illuminate\Support\Facades\DB;
DB::table("nodes")->where("id",1)->update(["behind_proxy"=>1,"daemonListen"=>443]);
echo "panel: behind_proxy=1 daemonListen=443\n";'

systemctl restart wings && sleep 5
systemctl is-active --quiet wings && echo "* Wings restarted (active)" \
  || { echo "* ERROR: wings failed to start — check: journalctl -u wings"; exit 1; }

curl -sk -m 10 -o /dev/null "https://$NODE_FQDN/" \
  && echo "* Daemon reachable via https://$NODE_FQDN (443) — node is GREEN." \
  || echo "* WARNING: daemon not reachable on 443 — check DNS and the certificate."
