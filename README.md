# Zach's App Market (ZachsApps.org)

The website for Zach's games. `index.html` reads the game list from `games.json`.

## Private APK downloads

The Android APKs are **not** in this repo and are never public. They stay in
the private game repos. The server copies them into a private folder and hands
them out only through secret share links like:

    https://zachsapps.org/?get=<secret>

Anyone without a link sees "Android: ask Zach for a link" on those games.

### One-time server setup

On the DigitalOcean droplet, as root:

    curl -fsSLo setup.sh https://raw.githubusercontent.com/PNW326/-zachs-app-market/main/setup-server.sh && bash setup.sh

It asks for a read-only GitHub key (fine-grained token with **Contents: Read-only**
on super-aero-bowl, legend-of-zippy, aero-arena-royale and aero-controls-knockout), sets up nginx, keeps
the site and APKs updated, and prints the share links.

### Managing links (on the server)

    zachsapps-links                       show the links
    zachsapps-links new super-aero-bowl   replace a link (old one stops working)
    zachsapps-links off super-aero-bowl   turn a link off
    zachsapps-fetch-apks                  copy the newest APKs now

Games with private APKs are marked `"private": true` in `games.json`; the list
of private repos lives on the server in `/etc/zachsapps/games.conf`.
