FROM tailscale/tailscale:v1.106.4

RUN apk add --no-cache wireguard-tools-wg

COPY --chmod=755 entrypoint.sh /usr/local/bin/proton-entrypoint.sh

ENTRYPOINT ["/usr/local/bin/proton-entrypoint.sh"]
CMD ["/usr/local/bin/containerboot"]
