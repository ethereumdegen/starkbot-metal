# starkbot-metal

One image, two run modes — a router-agnostic packaging of the
[`metalcraft-agent`](https://github.com/rust4ai/metalcraft-agent) **daemon** and
the [`metalcraft-agent-gateway`](https://github.com/rust4ai/metalcraft-agent-gateway)
**gateway**. Run the same image twice (two processes on two internal ports) and
put any L7 router in front: **Caddy** for a standalone droplet, **Traefik /
Ingress** for k3s.

```
                       ┌──────────── public ────────────┐
   router (Caddy / Traefik Ingress)   /  ->  daemon :3001
                                      /gateway/*  ->  gateway :3000  (prefix stripped)
                       └─────────────────────────────────┘
   internal only:  gateway :3000   daemon :3001   (never exposed directly)
```

## Modes

The binary picks a mode from the first CLI arg (or `STARKBOT_MODE`, default `daemon`):

```
starkbot-metal gateway   # Discord/Slack/GitHub gateway + outbound API + subscriber fan-out
starkbot-metal daemon    # the agent: event listener + flow scheduler + optional workshop API
```

Cross-service traffic (the daemon registering as a subscriber, the gateway
POSTing events back, the daemon's outbound sends) flows over the **internal
network by service DNS** — it never goes through the public router. The router
only fronts inbound external calls (notably Slack/GitHub webhooks at
`/gateway/api/v1/webhooks/...`).

## Build

The two crates are **public git deps fetched over HTTPS**, so a plain build
works anywhere — no SSH key, no BuildKit secret:

```bash
docker build -t ghcr.io/rust4ai/starkbot-metal:latest .
docker push ghcr.io/rust4ai/starkbot-metal:latest
```

The build is pinned by the committed `Cargo.lock` (`--locked`). To pull newer
commits of the dep crates, bump the lock and rebuild:

```bash
cargo update -p metalcraft-agent -p metalcraft-agent-gateway
git commit -am "deps: bump metalcraft crates"   # the changed lock busts Docker's cache
docker build -t ghcr.io/rust4ai/starkbot-metal:latest .
```

### Local development

`.cargo/config.toml` (gitignored) overrides the git deps with sibling checkouts
via a `paths` entry, so `cargo build` works without pushing:

```
~/ai/metalcraft-agent
~/ai/metalcraft-agent-gateway
~/ai/starkbot-metal      <- here; cargo build
```

## Deploy — standalone (Caddy, auto-HTTPS)

```bash
cp .env.example .env && $EDITOR .env        # set PUBLIC_DOMAIN, tokens, keys
cd deploy/standalone
docker compose up -d
docker compose logs -f caddy                # watch the cert get issued
```

Point DNS for `$PUBLIC_DOMAIN` at the host (Cloudflare **gray cloud / DNS-only**
so Caddy can complete the ACME challenge). Only 80/443 are published; the two
app ports stay internal.

Webhook URLs to register with Slack/GitHub:

```
https://$PUBLIC_DOMAIN/gateway/api/v1/webhooks/slack
https://$PUBLIC_DOMAIN/gateway/api/v1/webhooks/github
```

## DevOps — run on a DigitalOcean droplet (Caddy + Docker)

A complete, copy-paste walkthrough for a single droplet. End state: Discord/Slack
work and `https://your-domain` is served with an auto-renewing certificate, with
only ports 80/443/22 open.

### 1. Create the droplet
- Ubuntu 24.04, **≥ 2 GB RAM** if you'll build the image on the box (the Rust
  compile is memory-hungry); 1 GB is fine if you pull a prebuilt image.
- Note its public IPv4.

### 2. Point DNS at it
In Cloudflare (or your registrar), add an `A` record for your host (e.g.
`agent.yourdomain.com`) → the droplet IP. In Cloudflare set the cloud icon to
**gray (DNS only)** so Caddy can complete the Let's Encrypt challenge. Verify:
```bash
dig +short agent.yourdomain.com    # should print the droplet IP
```

### 3. Install Docker + compose plugin
```bash
curl -fsSL https://get.docker.com | sh
sudo usermod -aG docker $USER && newgrp docker   # run docker without sudo
```

### 4. Open the firewall (only the router is public)
```bash
sudo ufw allow OpenSSH && sudo ufw allow 80 && sudo ufw allow 443 && sudo ufw enable
```
The app ports (3000/3001) are never published to the host — only Caddy is.

### 5. Get the image
The image is built once and the droplet runs it. Two options:

The dep crates are public, so builds need no SSH key anywhere. Pick one:

**A. Build & push from your dev machine, droplet pulls (recommended).**
```bash
# dev machine:
docker build -t ghcr.io/rust4ai/starkbot-metal:latest .
docker push ghcr.io/rust4ai/starkbot-metal:latest
# droplet then just pulls (see step 6)
```

**B. Build on the droplet** — a plain build, nothing special:
```bash
git clone https://github.com/ethereumdegen/starkbot-metal.git && cd starkbot-metal
docker build -t ghcr.io/rust4ai/starkbot-metal:latest .
```

### 6. Configure and launch
```bash
git clone https://github.com/ethereumdegen/starkbot-metal.git   # if not already
cd starkbot-metal
cp .env.example .env && $EDITOR .env     # PUBLIC_DOMAIN, AGENT_GATEWAY_API_KEY,
                                         # DISCORD_BOT_TOKEN, OPENAI_API_KEY, etc.
cd deploy/standalone
docker compose up -d
docker compose logs -f caddy             # watch the certificate get issued
```

### 7. Verify
```bash
curl -I https://agent.yourdomain.com/                         # daemon (valid TLS)
curl    https://agent.yourdomain.com/gateway/                  # gateway health
docker compose logs gateway | grep -i "Discord listener"      # Discord connected
docker compose logs daemon  | grep -i "Registered as gateway" # daemon subscribed
```
Then register your webhook URLs (see above) and send a Discord message to the
bot — the daemon should run the agent and reply.

### Updating
```bash
docker compose pull && docker compose up -d   # if pulling a new image
# or rebuild (option B) then: docker compose up -d
```

### Notes
- **Persisted state** lives in named volumes (`gateway-data`, `daemon-data`,
  `caddy-data`). Keep `caddy-data` — it stores the TLS certs (dropping it can hit
  Let's Encrypt rate limits).
- **`STARKBOT_AUTO_APPROVE=true`** is set in `.env.example` — required in a
  container (no TTY to approve tool calls).

## Deploy — k3s (Traefik)

```bash
cp deploy/k3s/secret.example.yaml deploy/k3s/secret.yaml && $EDITOR deploy/k3s/secret.yaml
$EDITOR deploy/k3s/ingress.yaml             # set the host (and TLS, if used)
kubectl apply -f deploy/k3s/
```

This creates the `starkbot` namespace, two Deployments from the same image
(`args: ["gateway"]` / `["daemon"]`), two **ClusterIP** Services (internal
only), and a Traefik Ingress with a StripPrefix middleware for `/gateway`.

## Configuration

All config is environment-driven; see [`.env.example`](.env.example). Key vars:

| Var | Used by | Notes |
|-----|---------|-------|
| `AGENT_GATEWAY_API_KEY` | both | shared auth; must match |
| `DISCORD_BOT_TOKEN` / `SLACK_*` / `GITHUB_WEBHOOK_SECRET` | gateway | platform creds |
| `GATEWAY_DB_PATH` | gateway | SQLite subscriber store |
| `OPENAI_API_KEY` | daemon | agent LLM |
| `EVENTD_WEBHOOK_SECRET` | daemon | auth for gateway→daemon events |
| `EVENTD_ADMIN_USER_IDS` | daemon | who may trigger the agent |
| `AGENT_GATEWAY_URL`, `EVENTD_HOST`, `EVENTD_PORT` | daemon | internal wiring |
| `STARKBOT_AUTO_APPROVE` | daemon | `true` in containers (no TTY) |
| `STARKBOT_PERSONA` / `_MODEL` / `_POLL_SECONDS` / `_EVENTS` / `_PLATFORMS` | daemon | env equivalents of the old CLI flags |
| `TWILIO_*` | gateway | WhatsApp via Twilio (see below) |
| `PUBLIC_DOMAIN` | Caddy | standalone only |

## WhatsApp (Twilio)

Inbound WhatsApp arrives as a Twilio webhook; outbound replies go through the
gateway's `whatsapp` platform. To enable:

1. **Gateway env:** set `TWILIO_ACCOUNT_SID`, `TWILIO_AUTH_TOKEN`,
   `TWILIO_WHATSAPP_FROM`. Optionally set `TWILIO_WEBHOOK_URL` (the exact public
   webhook URL) to verify `X-Twilio-Signature`, and `TWILIO_ALLOWED_NUMBERS`
   (comma-separated E.164) to restrict who can reach the agent.
2. **Twilio console:** point your WhatsApp sender's inbound webhook at
   `https://YOURHOST/gateway/api/v1/webhooks/twilio`.
3. **Daemon:** run with a persona that has the built-in `whatsapp` pack enabled
   (e.g. `STARKBOT_PERSONA=whatsapp-agent`, or enable the pack on your persona),
   and add the allowed phone numbers to `EVENTD_ADMIN_USER_IDS` so the daemon
   permits them to trigger the agent. The agent replies via the
   `whatsapp_send_message` tool (channel_id = the sender's number).

Two layers of access control: the gateway's `TWILIO_ALLOWED_NUMBERS` gates
*inbound*, and the daemon's `EVENTD_ADMIN_USER_IDS` gates *triggering*.
