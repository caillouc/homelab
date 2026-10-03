#!/bin/bash
# Runs on the Raspberry Pi as root (zfs-mbuffer.service), installed as /usr/local/sbin/zfs-receive-mbuffer.sh.
# Receives the stream sent by zfs-backup.sh, holds the new snapshots and applies retention.
set -euo pipefail

TARGET_DATASET="magenta-backup/data"
SENDER="100.64.0.7"                 # magenta's tailnet IP, mbuffer refuses any other client
MBUFFER_PORT=9090
MBUFFER_MEM="1G"
MBUFFER_BLOCK="128k"
SNAP_PREFIX="backup"
HOLD_TAG="keep"
RETENTION_DAYS=30                   # a snapshot is destroyed once older than this
MIN_KEEP=30                         # and not among the newest MIN_KEEP of its dataset

has_hold() {
    zfs holds -H "$1" | cut -f2 | grep -qx "$HOLD_TAG"
}

# No -F: a stream can add snapshots but never roll back or destroy existing ones.
# This needs the target to stay unmodified, hence readonly=on on magenta-backup/data.
mbuffer -q -Q -m "$MBUFFER_MEM" -s "$MBUFFER_BLOCK" -4 -I "$SENDER:$MBUFFER_PORT" | \
    zfs receive -u "$TARGET_DATASET"

# A held snapshot can't be destroyed until released, which only root on this Pi can do
zfs list -H -t snapshot -o name -r "$TARGET_DATASET" | while read -r snap; do
    if ! has_hold "$snap"; then
        zfs hold "$HOLD_TAG" "$snap"
    fi
done

# Expiry uses the Pi's clock, so the sender can't make existing snapshots expire early
cutoff=$(( $(date +%s) - RETENTION_DAYS * 86400 ))
zfs list -H -o name -r "$TARGET_DATASET" | while read -r dataset; do
    zfs list -H -p -t snapshot -o name,creation -s creation -d 1 "$dataset" | \
        { grep "@${SNAP_PREFIX}-" || true; } | head -n "-$MIN_KEEP" | \
        while read -r snap created; do
            if [ "$created" -lt "$cutoff" ]; then
                echo "Destroying old snapshot: $snap"
                zfs release "$HOLD_TAG" "$snap"
                zfs destroy "$snap"
            fi
        done
done
