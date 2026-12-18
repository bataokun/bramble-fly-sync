# Bramble sync infra on one Fly Machine (single-Machine layout):
#   cloudflared -> Nostr relay (7400) on bramble-relay.<domain>
#   cloudflared -> mailbox (7401) on bramble-mailbox.<domain>
#
# Two hostnames, so the tunnel routes directly to each process and no
# path-routing proxy is needed.
#
# Pinned policy (user decision 2026-12-13, replacing always-latest;
# full automation since 2026-12-18): every image is pinned by version
# tag + digest. Relay/mailbox come from GHCR (ghcr.io/bramble-sh/*,
# identical digests to Docker Hub); cloudflared stays on Docker Hub
# (no public GHCR image). Updates are GitHub-complete: Dependabot
# (.github/dependabot.yml) detects new versions and opens one grouped
# PR, the dependabot-auto-merge workflow merges it immediately
# (including major bumps, unconditionally), and Fly Auto Deploy
# (Deploy on Push) deploys main. Any push to main redeploys. If an
# upstream release ever breaks this setup, the fallback is pointing
# the app back at the official Bramble relay; rollback is reverting
# the pin-bump commit.
#
# The final base IS the official mailbox image, so the Node runtime
# always matches the mailbox's native dependencies (better-sqlite3)
# even across upstream Node major bumps. The relay is plain JS with
# one pure-JS dependency (ws) and runs on the same Node.

FROM ghcr.io/bramble-sh/relay:0.1.1@sha256:87a5653334f5c268ff5b9fcda07800e89c92823568d29ecf2a29714f70c8b5b5 AS relay
FROM cloudflare/cloudflared:2026.12.2@sha256:1984c699f48667554b8249e4f4953bf3d217ec20a9f6974a3770fb79712087e4 AS cf
FROM ghcr.io/bramble-sh/mailbox:0.1.0@sha256:88ee7a1a9bd646c3d8bfe618effdbffcd41e95664d8f19d2a41c19720f506d4a

# The mailbox image runs as the node user; the entrypoint needs root
# to fix /data ownership (Fly volumes mount as root). App processes
# are dropped to the node user in the entrypoint.
USER root
ENV NODE_ENV=production DATA_DIR=/data
WORKDIR /app

# Relay: single file + its one dependency (ws), from the official image.
COPY --from=relay /app/relay.mjs /app/relay/relay.mjs
COPY --from=relay /app/package.json /app/relay/package.json
COPY --from=relay /app/node_modules /app/relay/node_modules

COPY --from=cf /usr/local/bin/cloudflared /usr/local/bin/cloudflared

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh && mkdir -p /data && chown node:node /data

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
