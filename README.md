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

The two crates are **git deps fetched over SSH**, so build with BuildKit and
forward your SSH agent (and the dep repos must be pushed to GitHub):

```bash
DOCKER_BUILDKIT=1 docker build --ssh default -t ghcr.io/rust4ai/starkbot-metal:latest .
docker push ghcr.io/rust4ai/starkbot-metal:latest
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
| `PUBLIC_DOMAIN` | Caddy | standalone only |
