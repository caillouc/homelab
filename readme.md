# Homelab setup

* [ZFS](https://github.com/openzfs/zfs) : File system
* [Wireguard](https://www.wireguard.com/) : VPN tunnel protocol
* [Headscale](https://github.com/juanfont/headscale) : Tailscale control server (replaces wg-easy + dnsmasq)
* [Caddy](https://github.com/caddyserver/caddy) : reverse proxy
* [Samba](https://github.com/dperson/samba) : shared folder
* [Immich](https://github.com/immich-app/immich) : photo management
* [Joplin](https://github.com/laurent22/joplin/) : Markdown note app
* [Uptime Kuma](https://github.com/louislam/uptime-kuma) : monitoring
* [Proton VPN](https://protonvpn.com/) : tailscale exit node `magenta-proton` going out through Proton (WireGuard)

## Structure

Main compose file includes domain-specific stacks:

* `compose/infra/compose.yml` : headscale + caddy
* `compose/immich/compose.yml` : immich services
* `compose/apps/compose.yml` : joplin + uptime-kuma + flash-backend
* `compose/samba/compose.yml` : samba
* `compose/vpn/compose.yml` : tailscale exit node through Proton VPN

## Proton VPN exit node

`proton-exit` is a second tailscale node (`magenta-proton`, `tag:proton`) running in its own container.
Traffic from exit node clients is routed into a Proton WireGuard tunnel, while tailscale itself
(control, DERP, direct connections) keeps using the home connection. If the tunnel is missing,
exit traffic is dropped instead of leaking through the home connection.

Setup:

* On account.protonvpn.com, go to Downloads → WireGuard configuration, create a config for platform `Router`
  and save it as `compose/vpn/wireguard/proton.conf` (gitignored)
* Create a pre-auth key and put it in `compose/vpn/.env` as `TS_AUTHKEY=...`:
```shell
docker exec headscale headscale preauthkeys create --tags tag:proton --expiration 1h
```
* `docker compose up -d --build proton-exit`, the exit node is auto-approved by the ACL
* On the phone, pick `magenta-proton` as exit node: MagicDNS and `*.clsn.fr` records keep working
* To change server, replace `proton.conf` and restart the container

## NOTES

* Raspberry Pi that listens for ZFS with mbuffer and corresponding `systemd` service:
```shell
#!/bin/bash

TARGET_DATASET="magenta-backup/data"
MBUFFER_PORT=9090
MBUFFER_MEM="1G"
MBUFFER_BLOCK="128k"

sudo mbuffer -q -Q -m "$MBUFFER_MEM" -s "$MBUFFER_BLOCK" -I "$MBUFFER_PORT" | \
sudo zfs receive -uF "$TARGET_DATASET"
```
```
[Unit]
Description=ZFS Receive via mbuffer
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=/home/pierre/zfs-receive-mbuffer.sh
Restart=on-failure

[Install]
WantedBy=multi-user.target
```
* ZFS mbuffer receive should also be in a cron job since when receiving is done, the process is terminated
* Backup destination datasets on Raspberry Pi should stay read-only for normal usage, otherwise next incremental receive can fail with "destination has been modified"
* Set a timezone if you want your cron job to run when expected
* `zfs-backup.sh` in a cron job at 3am (since Immich database backup is at 2am)
* Glances web UI is password protected (user `glances`). Generate the hashed password file **before** starting the container (otherwise Docker creates a `glances.pwd` directory and Glances fails to start):
```shell
cd compose/apps
docker run --rm -it -v "$PWD:/root/.config/glances" nicolargo/glances:latest-full \
  /venv/bin/python3 -c "from glances.password import GlancesPassword; GlancesPassword().get_password('New Glances password: ', confirm=True)"
# answer "Yes" to save -> writes compose/apps/glances.pwd (gitignored)
```
* Uptime Kuma can monitor Glances without credentials on `https://perf.clsn.fr/api/4/status`
* To get backup alerts in Uptime Kuma:
    * Create a `Push` monitor in Uptime Kuma
    * Copy the generated push URL (`https://<kuma>/api/push/<token>`)
    * Set `UPTIME_KUMA_PUSH_URL` in `script/zfs-backup.sh`
    * Script sends `status=up` on success and `status=down` on failure automatically
    * Since the backup runs once per day at 3am, set the expected push interval to about `24h` and give it a grace window like `26h` or `30h`
