#!/bin/bash
# ZachsApps.org one-time server setup (DigitalOcean droplet, Ubuntu/Debian).
#
# What it does:
#   1. Pulls the site from GitHub into /var/www/zachsapps-site and keeps it
#      updated every minute.
#   2. Copies the game APKs from your PRIVATE GitHub repos into a private
#      folder on this server (/var/lib/zachsapps), using a read-only GitHub
#      key that is stored only on this server. Refreshes every 30 minutes.
#   3. Serves the site with nginx. APKs are never public: each game gets a
#      secret share link, and only people with that link can download it.
#   4. Prints the share links.
#
# Run it as root:   bash setup-server.sh
# Safe to run again; it keeps your key and your existing links.
set -euo pipefail

SITE_REPO="https://github.com/PNW326/-zachs-app-market.git"
SITE_DIR="/var/www/zachsapps-site"
DATA_DIR="/var/lib/zachsapps"
CONF_DIR="/etc/zachsapps"
DOMAINS="zachsapps.org www.zachsapps.org"
NGINX_SITE="/etc/nginx/sites-available/zachsapps"

say()  { printf '\n\033[1;36m== %s\033[0m\n' "$*"; }
stop() { printf '\n\033[1;31mSTOPPED: %s\033[0m\n' "$*"; exit 1; }

[ "$(id -u)" = 0 ] || stop "Run this as root (type: sudo bash setup-server.sh)."

# ---------------------------------------------------------------- packages
say "Installing what's needed (git, nginx, curl, python3)"
export DEBIAN_FRONTEND=noninteractive
need=""
for p in git nginx curl python3 openssl; do command -v "$p" >/dev/null || need="$need $p"; done
if [ -n "$need" ]; then
  # Don't install nginx if another web server already owns port 80/443.
  if echo "$need" | grep -q nginx; then
    other=$(ss -ltnpH '( sport = :80 or sport = :443 )' 2>/dev/null | grep -v nginx || true)
    [ -z "$other" ] || stop "Another web server is using port 80/443, not nginx:
$other
Send this message to Claude and it will adjust the setup."
  fi
  apt-get update -y -q
  apt-get install -y -q $need
fi

other=$(ss -ltnpH '( sport = :80 or sport = :443 )' 2>/dev/null | grep -v nginx || true)
[ -z "$other" ] || stop "Another program is using port 80/443, not nginx:
$other
Send this message to Claude and it will adjust the setup."

# ---------------------------------------------------------------- site
say "Getting the site from GitHub"
if [ -d "$SITE_DIR/.git" ]; then
  git -C "$SITE_DIR" pull --ff-only -q
elif [ -e "$SITE_DIR" ]; then
  mv "$SITE_DIR" "$SITE_DIR.old-$(date +%Y%m%d%H%M%S)"
  git clone -q "$SITE_REPO" "$SITE_DIR"
else
  git clone -q "$SITE_REPO" "$SITE_DIR"
fi

# ---------------------------------------------------------------- GitHub key
mkdir -p "$CONF_DIR" && chmod 700 "$CONF_DIR"
KEYFILE="$CONF_DIR/github-key"
if [ -s "$KEYFILE" ] && [ "${1:-}" != "--new-key" ]; then
  say "Using the GitHub key already saved on this server"
else
  say "GitHub key"
  echo "Paste your read-only GitHub key (it starts with github_pat_), then press Enter."
  echo "Nothing shows while you paste; that's normal."
  read -rs KEY; echo
  KEY=$(printf '%s' "$KEY" | tr -d '[:space:]')
  [ -n "$KEY" ] || stop "No key was pasted. Run the command again."
  umask 077; printf '%s' "$KEY" > "$KEYFILE"; umask 022
fi
chmod 600 "$KEYFILE"

# ---------------------------------------------------------------- game list
GAMES="$CONF_DIR/games.conf"
if [ ! -s "$GAMES" ]; then
cat > "$GAMES" <<'EOF'
# id | private GitHub repo | APK file name in its releases | title
super-aero-bowl|PNW326/super-aero-bowl|SuperAeroBowl.apk|Super Aero Bowl
legend-of-zippy|PNW326/legend-of-zippy|LegendOfZippy.apk|The Legend of Zippy
aero-arena-royale|PNW326/aero-arena-royale|AeroArenaRoyale.apk|Aero Arena Royale
EOF
fi
# games added later: put any that are missing on servers set up before they existed
while IFS= read -r g; do grep -q "^${g%%|*}|" "$GAMES" || echo "$g" >> "$GAMES"; done <<'EOF'
aero-controls-knockout|PNW326/aero-controls-knockout|AeroControlsKnockout.apk|Aero Controls Knockout
ac-ko|PNW326/aero-controls-knockout|AeroControlsKnockoutRetro.apk|AC KO
EOF

# ---------------------------------------------------------------- helper: fetch APKs
cat > /usr/local/bin/zachsapps-fetch-apks <<'EOF'
#!/bin/bash
# Copies the newest APK of each game from its private GitHub repo to this server.
set -uo pipefail
umask 022
CONF_DIR=/etc/zachsapps; DATA_DIR=/var/lib/zachsapps
KEY=$(cat "$CONF_DIR/github-key")
mkdir -p "$DATA_DIR/apks"
fail=0
while IFS='|' read -r id repo file title; do
  case "$id" in ''|\#*) continue;; esac
  json=$(curl -fsS -H "Authorization: Bearer $KEY" -H "Accept: application/vnd.github+json" \
         "https://api.github.com/repos/$repo/releases?per_page=20") || {
    echo "  $title: GitHub said no. Check the key covers $repo."; fail=1; continue; }
  read -r asset_id asset_size tag < <(printf '%s' "$json" | python3 -I -c '
import json,sys
name=sys.argv[1]
for r in json.load(sys.stdin):
    if r.get("draft"): continue
    for a in r.get("assets",[]):
        if a.get("name")==name and a.get("state")=="uploaded":
            print(a["id"],a["size"],r["tag_name"]); sys.exit()
print("- - -")' "$file")
  if [ "$asset_id" = "-" ]; then echo "  $title: no $file found in $repo releases."; fail=1; continue; fi
  dest="$DATA_DIR/apks/$file"; stamp="$DATA_DIR/apks/.$file.id"
  if [ -f "$dest" ] && [ "$(cat "$stamp" 2>/dev/null)" = "$asset_id" ]; then
    echo "  $title: up to date ($tag)"; continue; fi
  tmp="$dest.part"
  if curl -fsSL -H "Authorization: Bearer $KEY" -H "Accept: application/octet-stream" \
       "https://api.github.com/repos/$repo/releases/assets/$asset_id" -o "$tmp" \
     && [ "$(stat -c %s "$tmp")" = "$asset_size" ]; then
    mv -f "$tmp" "$dest"; echo "$asset_id" > "$stamp"; chmod 644 "$dest"
    echo "  $title: downloaded $tag ($(( asset_size / 1048576 )) MB)"
  else
    rm -f "$tmp"; echo "  $title: download failed."; fail=1
  fi
done < "$CONF_DIR/games.conf"
exit $fail
EOF
chmod 755 /usr/local/bin/zachsapps-fetch-apks

# ---------------------------------------------------------------- helper: share links
cat > /usr/local/bin/zachsapps-links <<'EOF'
#!/bin/bash
# Share links for private APK downloads.
#   zachsapps-links            show the links
#   zachsapps-links new GAME   replace GAME's link (the old one stops working)
#   zachsapps-links off GAME   turn GAME's link off
#   zachsapps-links new all    replace every link
# GAME is one of the ids in /etc/zachsapps/games.conf, e.g. super-aero-bowl
set -euo pipefail
umask 022
CONF_DIR=/etc/zachsapps; DATA_DIR=/var/lib/zachsapps; SITE=https://zachsapps.org
mkdir -p "$DATA_DIR/share" "$DATA_DIR/files" "$CONF_DIR/links"
ids() { grep -v '^\s*#' "$CONF_DIR/games.conf" | cut -d'|' -f1 | grep . ; }
line() { grep "^$1|" "$CONF_DIR/games.conf"; }
remove() {
  local t; t=$(cat "$CONF_DIR/links/$1" 2>/dev/null || true)
  [ -n "$t" ] && rm -rf "$DATA_DIR/share/$t.json" "$DATA_DIR/files/$t"
  rm -f "$CONF_DIR/links/$1" "$CONF_DIR/links/$1.off"
}
make() {
  local id=$1 repo file title t
  IFS='|' read -r id repo file title < <(line "$id")
  t=$(openssl rand -base64 30 | tr '+/' '-_' | tr -d '=\n' | cut -c1-32)
  mkdir -p "$DATA_DIR/files/$t"
  ln -sfn "$DATA_DIR/apks/$file" "$DATA_DIR/files/$t/$file"
  python3 -I -c 'import json,sys; print(json.dumps({"id":sys.argv[1],"title":sys.argv[2],"file":sys.argv[3]}))' \
    "$id" "$title" "$file" > "$DATA_DIR/share/$t.json"
  printf '%s' "$t" > "$CONF_DIR/links/$id"
}
pick() { if [ "$1" = all ]; then ids; else line "$1" >/dev/null || { echo "Unknown game: $1. Games: $(ids | tr '\n' ' ')" >&2; exit 1; }; echo "$1"; fi; }
case "${1:-show}" in
  new) gs=$(pick "${2:?say which game, or all}") || exit 1
       for g in $gs; do remove "$g"; make "$g"; done ;;
  off) gs=$(pick "${2:?say which game, or all}") || exit 1
       for g in $gs; do remove "$g"; touch "$CONF_DIR/links/$g.off"; echo "$g link is off. Turn it back on with: zachsapps-links new $g"; done; exit 0 ;;
  show|"") for g in $(ids); do [ -s "$CONF_DIR/links/$g" ] || [ -e "$CONF_DIR/links/$g.off" ] || make "$g"; done ;;
  *) sed -n '2,8p' "$0"; exit 1 ;;
esac
echo
for g in $(ids); do
  IFS='|' read -r id repo file title < <(line "$g")
  if [ -s "$CONF_DIR/links/$g" ]; then
    ok=""; [ -f "$DATA_DIR/apks/$file" ] || ok=" (APK not on the server yet)"
    echo "$title$ok:"; echo "  $SITE/?get=$(cat "$CONF_DIR/links/$g")"; echo
  else
    echo "$title: link is off"; echo
  fi
done
EOF
chmod 755 /usr/local/bin/zachsapps-links
mkdir -p "$DATA_DIR/apks" "$DATA_DIR/share" "$DATA_DIR/files"
chmod 755 "$DATA_DIR" "$DATA_DIR/apks" "$DATA_DIR/share" "$DATA_DIR/files"

# ---------------------------------------------------------------- copy APKs now
say "Copying your APKs from your private GitHub repos (this can take a minute)"
if ! /usr/local/bin/zachsapps-fetch-apks; then
  echo
  echo "Some APKs didn't copy. If GitHub said no, make sure the key has"
  echo "read access to Contents on all three game repos, then run:"
  echo "  bash $SITE_DIR/setup-server.sh --new-key"
fi

# ---------------------------------------------------------------- HTTPS certificate
say "Looking for the site's HTTPS certificate"
CERT=""; CKEY=""
for d in /etc/letsencrypt/live/*/; do
  [ -f "$d/fullchain.pem" ] || continue
  if openssl x509 -in "$d/fullchain.pem" -noout -ext subjectAltName 2>/dev/null | grep -q 'DNS:zachsapps.org'; then
    d=${d%/}; CERT="$d/fullchain.pem"; CKEY="$d/privkey.pem"; break
  fi
done
[ -n "$CERT" ] && echo "Found: $CERT" || echo "None found yet; one will be set up after nginx."

# ---------------------------------------------------------------- nginx
say "Setting up nginx"
BACKUP="$CONF_DIR/nginx-backup-$(date +%Y%m%d%H%M%S)"
mkdir -p "$BACKUP"
# Move aside any other enabled nginx configs that serve zachsapps.org.
for f in /etc/nginx/sites-enabled/* /etc/nginx/conf.d/*.conf; do
  [ -e "$f" ] || continue
  real=$(readlink -f "$f")
  [ "$real" = "$NGINX_SITE" ] && continue
  if grep -qE 'server_name[^;]*zachsapps\.org' "$real" 2>/dev/null; then
    echo "Setting aside old config: $f (copy kept in $BACKUP)"
    cp -a "$real" "$BACKUP/" ; mv "$f" "$BACKUP/$(basename "$f").was-enabled"
  fi
done
[ -f "$NGINX_SITE" ] && cp -a "$NGINX_SITE" "$BACKUP/zachsapps.previous"

# Listen on IPv6 too when this server has it.
V6=""; [ -e /proc/net/if_inet6 ] && V6=1
L80="listen 80;";        [ -n "$V6" ] && L80="listen 80; listen [::]:80;"
L443="listen 443 ssl;";  [ -n "$V6" ] && L443="listen 443 ssl; listen [::]:443 ssl;"

site_body() {
cat <<EOF
    root $SITE_DIR;
    index index.html;
    autoindex off;
    location ~ /\. { deny all; }
    location ~ \.(sh|md)\$ { deny all; }

    # Share-link info: /share/<token>  (only works with a valid secret token)
    location ~ "^/share/([A-Za-z0-9_-]{20,64})\$" {
        root $DATA_DIR;
        default_type application/json;
        add_header Cache-Control "no-store" always;
        add_header X-Robots-Tag "noindex" always;
        try_files /share/\$1.json =404;
    }
    # APK download: /dl/<token>/<file>.apk  (only works with a valid secret token)
    location ~ "^/dl/([A-Za-z0-9_-]{20,64})/([A-Za-z0-9._-]+\.apk)\$" {
        root $DATA_DIR;
        types { application/vnd.android.package-archive apk; }
        add_header Content-Disposition "attachment" always;
        add_header Cache-Control "no-store" always;
        add_header X-Robots-Tag "noindex" always;
        try_files /files/\$1/\$2 =404;
    }
    location / { try_files \$uri \$uri/ =404; }
EOF
}
{
  echo "# Written by setup-server.sh. Re-run the script instead of editing by hand."
  if [ -n "$CERT" ]; then
    echo "server { $L80 server_name $DOMAINS; return 301 https://zachsapps.org\$request_uri; }"
    echo "server {"
    echo "    $L443 http2 on;"
    echo "    server_name $DOMAINS;"
    echo "    ssl_certificate $CERT;"
    echo "    ssl_certificate_key $CKEY;"
    site_body
    echo "}"
  else
    echo "server {"
    echo "    $L80"
    echo "    server_name $DOMAINS;"
    site_body
    echo "}"
  fi
} > "$NGINX_SITE"
ln -sfn "$NGINX_SITE" /etc/nginx/sites-enabled/zachsapps

# Older nginx doesn't know "http2 on;"; fall back to the old spelling.
if ! nginx -t >/dev/null 2>&1 && grep -q 'http2 on;' "$NGINX_SITE"; then
  sed -i 's/ http2 on;//; s/listen 443 ssl;/listen 443 ssl http2;/; s/listen \[::\]:443 ssl;/listen [::]:443 ssl http2;/' "$NGINX_SITE"
fi

if ! nginx -t; then
  echo "nginx didn't accept the new settings. Putting the old ones back."
  rm -f /etc/nginx/sites-enabled/zachsapps
  for f in "$BACKUP"/*.was-enabled; do [ -e "$f" ] && mv "$f" "/etc/nginx/sites-enabled/$(basename "$f" .was-enabled)"; done
  [ -f "$BACKUP/zachsapps.previous" ] && cp -a "$BACKUP/zachsapps.previous" "$NGINX_SITE"
  nginx -t && systemctl reload nginx || true
  stop "nginx settings failed. Send this whole message to Claude."
fi
systemctl enable -q nginx
systemctl reload nginx 2>/dev/null || systemctl restart nginx

if [ -z "$CERT" ]; then
  say "Setting up HTTPS"
  command -v certbot >/dev/null || apt-get install -y -q certbot python3-certbot-nginx
  echo "Certbot will ask for an email and for you to agree to Let's Encrypt's terms."
  certbot --nginx -d zachsapps.org -d www.zachsapps.org --redirect || \
    echo "HTTPS setup didn't finish. The site still works on http. Send this message to Claude."
fi

# ---------------------------------------------------------------- auto-updates
say "Turning on automatic updates"
cat > /usr/local/bin/zachsapps-update <<EOF
#!/bin/bash
cd $SITE_DIR && git pull --ff-only -q
EOF
chmod 755 /usr/local/bin/zachsapps-update
( crontab -l 2>/dev/null | grep -v -e zachsapps-update -e zachsapps-fetch-apks
  echo "* * * * * /usr/local/bin/zachsapps-update"
  echo "*/30 * * * * /usr/local/bin/zachsapps-fetch-apks >/var/log/zachsapps-apks.log 2>&1"
) | crontab -

# ---------------------------------------------------------------- done
say "Done. Your private share links:"
/usr/local/bin/zachsapps-links
echo "Only people with a link can download that game. To replace a link"
echo "(the old one stops working), run:  zachsapps-links new super-aero-bowl"
echo "To see the links again later, run:  zachsapps-links"
