#!/bin/sh
# Bring up the Proton VPN WireGuard tunnel, then hand over to tailscale's containerboot.
#
# Only traffic forwarded from tailscale0 (exit node clients) is routed through Proton.
# tailscaled's own traffic (control, DERP, direct UDP) keeps using eth0, so peers can
# still connect directly instead of being relayed through Proton.
set -eu

CONF=/etc/wireguard/proton.conf
TABLE=51820

addresses=$(sed -n 's/^[[:space:]]*Address[[:space:]]*=//p' "$CONF" | tr ',' ' ')
dns=$(sed -n 's/^[[:space:]]*DNS[[:space:]]*=//p' "$CONF" | tr ',' ' ')
if [ -z "$addresses" ] || [ -z "$dns" ]; then
    echo "missing Address or DNS in $CONF" >&2
    exit 1
fi

ip link del wg0 2>/dev/null || true
ip link add wg0 type wireguard
# wg only understands keys and peers, drop the wg-quick specific fields
grep -vE '^[[:space:]]*(Address|DNS|MTU|Table|PreUp|PostUp|PreDown|PostDown|SaveConfig)[[:space:]]*=' "$CONF" \
    | wg setconf wg0 /dev/stdin
# Keep a handshake every 2 min so the healthcheck can tell if the tunnel is alive
wg set wg0 peer "$(wg show wg0 peers)" persistent-keepalive 25
for addr in $addresses; do
    ip addr add "$addr" dev wg0
done
ip link set wg0 mtu 1420 up

# Exit node traffic goes through table 51820. Priority 5300 is after tailscale's own
# rules (5210-5270), so tailnet destinations still match table 52 first.
for family in -4 -6; do
    ip "$family" rule add iif tailscale0 lookup "$TABLE" priority 5300
    # Kill switch: without the wg0 route, drop instead of falling back to eth0
    ip "$family" route add unreachable default metric 4096 table "$TABLE"
done
ip -4 route add default dev wg0 table "$TABLE"
case "$addresses" in
    *:*) ip -6 route add default dev wg0 table "$TABLE" ;;
esac

# Exit node clients send their DNS queries to tailscaled (DoH over peerapi), which
# resolves them with /etc/resolv.conf: use Proton's resolver, reached through the tunnel.
: > /etc/resolv.conf
for server in $dns; do
    ip route add "$server" dev wg0
    echo "nameserver $server" >> /etc/resolv.conf
done

exec "$@"
