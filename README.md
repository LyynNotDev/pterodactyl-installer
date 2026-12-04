# pterodactyl-installer (Lyyncode fork)

Unofficial installation scripts for Pterodactyl Panel & Wings — trimmed and upgraded for
**small and free-tier VPS** (UpCloud free tier, low-RAM boxes, provider firewalls).

Based on [pterodactyl-installer/pterodactyl-installer](https://github.com/pterodactyl-installer/pterodactyl-installer)
by Vilhelm Prytz and contributors (GPL-3.0). Not associated with the official Pterodactyl Project.

## What this fork changes

- **Menu options** (English, no canary/phpMyAdmin noise):
  - `[0]` Install panel + Wings (auto node, auto-green, auto resource detection)
  - `[1]` Install panel only
  - `[2]` Install Wings only (auto node, auto-green, auto resource detection)
  - `[3]` Fix daemon port 8080 restricted by provider firewall (route via nginx 443)
  - `[4]` Uninstall panel + Wings (fully clean: services, files, database)
- **Auto VPS resource detection** — reads available RAM and storage, auto-sizes the node
  (reserves memory/disk for the panel and OS), and warns about low RAM or disk.
- **Auto-green node** — after installation the node is created and wired into Wings
  automatically using the panel's internal services (no manual clicking in the admin UI):
  location + node created, daemon token pulled from the database, `config.yml` written,
  Wings started. The node shows **green** immediately.
- **Daemon port restriction fix** — free-tier VPS plans usually run a provider-level cloud
  firewall that only allows ports 22/80/443 (invisible from inside the box, `ufw`/`iptables`
  look clean). After install the script checks port **8080** from **outside**
  (via check-host.net). If it is blocked, you are offered an automatic fix:
  - nginx 443 proxy (existing Let's Encrypt certificate) → Wings on `127.0.0.1:8080`
  - panel side: `behind_proxy=true`, node daemon port = `443`
  - Wings switched to plain HTTP behind the proxy
  - result: daemon reachable, node **green**, console/file manager/websocket all work
- **Admin account** — as upstream, the initial admin email, username, name and password
  are entered interactively during installation. Nothing is preseeded.
- **Fully clean uninstall** — option `[2]` removes services, files, cron jobs, nginx
  configs and the database. The panel database name and user are **auto-detected from
  `/var/www/pterodactyl/.env`** (falls back to defaults), so you don't need to remember
  them. Dropping both guarantees a reinstall works afterwards.

## Usage

```bash
bash <(curl -s https://raw.githubusercontent.com/LyynNotDev/pterodactyl-installer/master/install.sh)
```

You will be asked for:

- the panel FQDN (e.g. `panel.example.com`) and Let's Encrypt preferences
- the admin account (email, username, first/last name, password)
- the node daemon FQDN (e.g. `nodes.example.com`)

DNS **A-records for both FQDNs must point to this machine before you start**
(Let's Encrypt HTTP-01 validation fails otherwise).

## Notes & limitations

- On a provider-firewalled VPS, SFTP (2022) and game allocation ports (e.g. 25565) stay
  blocked — file operations still work through the panel file manager (443). Raw game
  traffic needs a tunnel (e.g. cloudflared).
- The auto-green node provisioning targets a single node (`id=1`) on the same machine as
  the panel — the standard Pterodactyl all-in-one setup.

## License

```
This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.
```

See [LICENSE](LICENSE) and the
[original project](https://github.com/pterodactyl-installer/pterodactyl-installer).
