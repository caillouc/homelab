# Homelab setup

* [ZFS](https://github.com/openzfs/zfs) : File system
* [Wireguard](https://www.wireguard.com/) : VPN tunnel protocol
* [Headscale](https://github.com/juanfont/headscale) : Tailscale control server (replaces wg-easy + dnsmasq)
* [Caddy](https://github.com/caddyserver/caddy) : reverse proxy
* [Samba](https://github.com/dockur/samba) : shared folder
* [Immich](https://github.com/immich-app/immich) : photo management
* [Joplin](https://github.com/laurent22/joplin/) : Markdown note app
* [Uptime Kuma](https://github.com/louislam/uptime-kuma) : monitoring
* [Glances](https://github.com/nicolargo/glances) : system and container performance dashboard
* [flash-backend](https://github.com/caillouc/rust-file-server) : simple HTTP file server for `/data/shared/flash`
* [Proton VPN](https://protonvpn.com/) : tailscale exit node `magenta-proton` going out through Proton (WireGuard)

## Structure

Main compose file includes domain-specific stacks:

* `compose/infra/compose.yml` : headscale + caddy
* `compose/immich/compose.yml` : immich services
* `compose/apps/compose.yml` : joplin + uptime-kuma + flash-backend + glances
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

## Samba

The share is only reachable over the tailnet (`smb://magenta.tail.net/Shared`, or `file.clsn.fr`), port 445 only.
`compose/samba/smb.conf` keeps the settings the old `dperson/samba` image generated (macOS metadata, `.deleted` recycle bin, files owned by `1001:1002`).

Docker binds 445 on magenta's tailscale IPs, which only exist once tailscale is connected to headscale, itself started by Docker.
To let the container start at boot anyway, the host allows binding addresses that are not up yet:
```shell
printf 'net.ipv4.ip_nonlocal_bind = 1\nnet.ipv6.ip_nonlocal_bind = 1\n' | sudo tee /etc/sysctl.d/60-nonlocal-bind.conf
sudo sysctl --system
```

## NOTES

* Raspberry Pi that listens for ZFS with mbuffer: `script/zfs-receive-mbuffer.sh`, installed as root on the Pi with `sudo install -o root -g root -m 755 zfs-receive-mbuffer.sh /usr/local/sbin/`, and the corresponding `systemd` service `/etc/systemd/system/zfs-mbuffer.service`:
```
[Unit]
Description=ZFS Receive via mbuffer
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/local/sbin/zfs-receive-mbuffer.sh
Restart=on-failure

[Install]
WantedBy=multi-user.target
```
* ZFS mbuffer receive should also be in a cron job since when receiving is done, the process is terminated (root crontab on the Pi: `0 2 * * * /usr/bin/systemctl restart zfs-mbuffer.service`)
* The Pi only accepts the stream from magenta's tailnet IP, receives without `-F` and puts a `keep` hold on every snapshot: magenta can add backups but can't destroy or roll back existing ones. Retention (30 days, at least 30 snapshots) is applied by the Pi itself. To destroy a snapshot by hand on the Pi: `sudo zfs release keep <snapshot>` first
* Backup destination datasets on Raspberry Pi are read-only (`zfs set readonly=on magenta-backup/data`), otherwise next incremental receive fails with "destination has been modified"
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
    * Set it in `script/zfs-backup.env` (gitignored, `chmod 600`): `UPTIME_KUMA_PUSH_URL="https://<kuma>/api/push/<token>"`
    * Script sends `status=up` on success and `status=down` on failure automatically
    * Since the backup runs once per day at 3am, set the expected push interval to about `24h` and give it a grace window like `26h` or `30h`
