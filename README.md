# bramble-fly-sync

English | [日本語](README.ja.md)

Self-host the [Bramble](https://github.com/bramble-sh/bramble) sync
infrastructure (Nostr relay + mailbox) on a single Fly.io Machine,
fronted by a Cloudflare Tunnel. Uses the official images as-is;
Bramble's code is unmodified.

```text
Bramble app
  │  wss://bramble-relay.example.com/?token=...   (Nostr relay)
  │  https://bramble-mailbox.example.com          (mailbox, token via header)
  ▼
Cloudflare (Tunnel)
  ▼
┌─ One Fly Machine (shared-cpu-1x / 256MB + 512MB swap) ─┐
│  cloudflared ─► relay :7400                            │
│             └─► mailbox :7401 ──► /data (1GB volume)   │
└────────────────────────────────────────────────────────┘
```

- Two hostnames keep routing entirely in the Tunnel; no path-based
  reverse proxy needed.
- The fly.dev route is closed (no public services in `fly.toml`).
  The only entry points are the two Tunnel hostnames.
- **Run exactly one Machine.** Relay sockets live in one process's
  memory and the mailbox uses SQLite, so scaling out breaks sync.
- A Node heap cap is set so everything fits in 256MB
  (`NODE_OPTIONS=--max-old-space-size=64 --max-semi-space-size=4`).
  Removing it will exceed 256MB.

## Prerequisites

- A Fly.io account
- A Cloudflare account and a domain you can put Tunnel hostnames on
- The Bramble app on the devices you want to sync

No `fly` CLI and no GitHub Actions deployment needed; the Fly
dashboard and GitHub web UI are enough.

## Setup

### 0. Fork this repository

After forking, change `app` in `fly.toml` to your own Fly app name
(e.g. `app = 'my-bramble-sync'`). You can also change
`primary_region` to a region near you.

> If you recreate the repository from scratch instead of forking,
> choose the **SHA-1** hash algorithm on GitHub. Fly's fetch
> (`git fetch origin <commit SHA>`) fails on SHA-256 repositories.

### 1. Create a Cloudflare Tunnel (dedicated to Bramble)

Do not reuse a tunnel that serves another app: with multiple
connectors on one tunnel, hostname routing gets spread across
Machines.

1. Zero Trust dashboard > Networks > Tunnels > Create a tunnel
   (Cloudflared). Name it e.g. `bramble-sync`.
2. Note the tunnel token shown (it goes into Fly secrets later).
3. Add two public hostnames (substitute your own domain):
   - `bramble-relay.example.com` -> `http://localhost:7400`
   - `bramble-mailbox.example.com` -> `http://localhost:7401`
4. If you put Cloudflare Access on these hostnames, shape it so the
   app can still get through: the Bramble app cannot do Access
   browser login or send Access service-token headers. A setup that
   works is two policies:
   - **Bypass** for your home connection: your fixed IPv4 address
     and your IPv6 prefix (e.g. `xxxx:xxxx:xxxx:xx00::/64`).
     Devices at home sync as-is.
   - **Allow** only your specific Zero Trust user. Away from home,
     only devices connected through Cloudflare One (WARP) as that
     user get through.

   This narrows the entry point to "at home" or "via Cloudflare
   One". The trade-off: a device away from home without WARP
   connected cannot sync. Without Access, defense is `RELAY_TOKEN`
   / `MAILBOX_TOKEN` plus device-key signature verification.

### 2. Deploy to Fly.io

1. Fly dashboard > Launch an App > From GitHub, and pick your fork.
   The included `fly.toml` is used as-is.
2. After the first deploy, set three secrets in the app's Secrets tab:
   - `RELAY_TOKEN`: 32+ characters of alphanumerics, `-`, `_`
     (generate it in a password manager)
   - `MAILBOX_TOKEN`: a different value, generated the same way
   - `TUNNEL_TOKEN`: the tunnel token from step 1
3. If the app's IPs screen shows public IPs, release them so the
   Tunnel is the only entry point.

A detailed walkthrough with troubleshooting is in
[DEPLOY.md](DEPLOY.md) (Japanese).

### 3. Verify

```sh
curl https://bramble-relay.example.com/          # bramble signaling relay
curl https://bramble-mailbox.example.com/health  # ok
curl -X POST 'https://bramble-relay.example.com/ice-servers?token=...'  # STUN list
# Without a token, the ICE endpoint correctly returns 401.
```

### 4. Configure the Bramble app

On the device that generates the pairing code
(Settings > Sync > Advanced, plus the mailbox settings):

```text
Nostr relay URL        : wss://bramble-relay.example.com/?token=(RELAY_TOKEN)
TURN / ICE servers URL : (leave blank; derived from the relay URL)
Mailbox server         : https://bramble-mailbox.example.com
Mailbox token          : (MAILBOX_TOKEN)
```

- The mailbox URL must be a bare origin with no path (the app
  rejects paths).
- To rotate the mailbox token, change it in the app first; the final
  sync under the old token carries the new one to every device.
  Changing the server first locks out devices that can only meet
  through the mailbox.
- Do the first pairing on the same LAN (see the TURN note below).

## Automatic updates (optional)

Every image is pinned by version tag + digest (relay/mailbox from
GHCR `ghcr.io/bramble-sh/*`, cloudflared from Docker Hub
`cloudflare/cloudflared`). Enable these three and updates run
unattended:

1. Dependabot (`.github/dependabot.yml` included; checks daily and
   groups new versions into one PR)
2. Auto-merge (`.github/workflows/dependabot-auto-merge.yml`
   included; requires Settings > Actions > General > Workflow
   permissions set to Read and write permissions)
3. Fly Auto Deploy (Deploy on Push, enabled in the Fly dashboard
   app settings)

With this setup, major bumps are applied unconditionally. If you
prefer to review first, drop the auto-merge workflow and merge
Dependabot PRs manually. Note that with Auto Deploy on, even a
docs-only push redeploys (brief downtime). Mailbox DB migrations
apply automatically at startup and may not be downgradable. If an
upstream update breaks things, point the app back at the official
Bramble relay, or revert the pin-bump commit.

## Operational notes

- **STUN only, no TURN.** The Node relay's TURN support is
  coturn-style only; Cloudflare TURN keys do not work with it.
  Sync still works through the mailbox when P2P cannot connect.
- **Failures:** if an app process dies, the container exits and Fly
  restarts it. If cloudflared dies, the entrypoint retries every
  5 seconds. If the Tunnel itself is unusable, uncomment the
  `[[services]]` blocks in `fly.toml` and deploy to restore direct
  fly.dev access (relay on 443, mailbox on 8443).
- **Inspecting /data:** use the Machine console in the Fly
  dashboard. There is no SSH server in the container.
- Mailbox contents are temporary storage until every device has
  received them; the real data lives on the devices. Losing the
  volume is recoverable — the app re-sets-up the mailbox.
- **Cost:** sized to fit small free-tier allowances (256MB Machine,
  1GB volume). Check Fly's pricing page for your plan's allowance.

## Files

| File | Contents |
|---|---|
| `Dockerfile` | Composes the two official images + cloudflared |
| `entrypoint.sh` | relay/mailbox as main processes; cloudflared as a side process only when `TUNNEL_TOKEN` is set |
| `fly.toml` | Single Machine, volume, two Machine health checks |
| `DEPLOY.md` | Deployment walkthrough (Japanese) |
| `.github/dependabot.yml` | Daily new-version detection for pinned images, one grouped PR |
| `.github/workflows/dependabot-auto-merge.yml` | Auto-merges Dependabot PRs |

## License

GPL-3.0, same as [Bramble](https://github.com/bramble-sh/bramble).
See [LICENSE](LICENSE).
