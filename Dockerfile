# Build a single starkbot-metal image. The two dependency crates are public
# git deps fetched over HTTPS, so a plain build works on any host — no SSH key,
# no BuildKit secret:
#
#   docker build -t ghcr.io/rust4ai/starkbot-metal:latest .

FROM rust:1.95-bookworm AS builder
WORKDIR /app

COPY Cargo.toml Cargo.lock ./
COPY src ./src

# --locked builds the exact dep revisions pinned in Cargo.lock. To pull newer
# dep commits, run `cargo update` and commit the changed lock — that busts this
# layer's cache. (A plain `branch = master` build would otherwise reuse stale
# cached deps.)
RUN cargo build --release --locked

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
