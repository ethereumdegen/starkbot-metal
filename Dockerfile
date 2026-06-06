# syntax=docker/dockerfile:1.7
#
# Build a single starkbot-metal image. The two dependency crates are git deps
# fetched over SSH, so build with BuildKit and forward your SSH agent:
#
#   DOCKER_BUILDKIT=1 docker build --ssh default -t ghcr.io/rust4ai/starkbot-metal:latest .
#
# (The agent/gateway repos must be pushed to GitHub for the fetch to resolve.)

FROM rust:1.95-bookworm AS builder
WORKDIR /app

# Use the git CLI for fetching so the forwarded SSH agent is honoured, and
# trust github.com's host key.
ENV CARGO_NET_GIT_FETCH_WITH_CLI=true
RUN mkdir -p /root/.ssh && ssh-keyscan github.com >> /root/.ssh/known_hosts 2>/dev/null

COPY Cargo.toml ./
# Cargo.lock is intentionally not committed yet (see .gitignore); cargo resolves
# the git deps' master branch at build time.
COPY src ./src

RUN --mount=type=ssh cargo build --release

# ── Runtime ────────────────────────────────────────────────────────────────
FROM debian:bookworm-slim
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates \
    && rm -rf /var/lib/apt/lists/*

COPY --from=builder /app/target/release/starkbot-metal /usr/local/bin/starkbot-metal

ENV RUST_LOG=info
ENTRYPOINT ["starkbot-metal"]
# Default mode; override per container with `command: ["gateway"]` / `["daemon"]`.
CMD ["daemon"]
