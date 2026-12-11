#!/bin/bash
# One-time setup for the DigitalOcean droplet.
# Makes the droplet pull the latest site from GitHub every minute.
# Usage (as root):  bash deploy-droplet.sh
set -e

REPO="https://github.com/PNW326/-zachs-app-market.git"
SITE_DIR="/var/www/zachsapps-site"

command -v git >/dev/null || { apt-get update -y && apt-get install -y git; }

if [ ! -d "$SITE_DIR/.git" ]; then
  git clone "$REPO" "$SITE_DIR"
fi

cat > /usr/local/bin/zachsapps-update <<EOF
#!/bin/bash
cd $SITE_DIR && git pull --ff-only -q
EOF
chmod +x /usr/local/bin/zachsapps-update

( crontab -l 2>/dev/null | grep -v zachsapps-update; echo "* * * * * /usr/local/bin/zachsapps-update" ) | crontab -

echo
echo "Done. Site files are in $SITE_DIR and update every minute."
echo "Point your web server's root at $SITE_DIR."
echo "Put APK files in $SITE_DIR/apks/ is NOT recommended (git would see them);"
echo "keep them in /var/www/zachsapps-apks and serve that folder at /apks/."
