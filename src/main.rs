//! `starkbot-metal` — single image, two run modes.
//!
//! One binary embeds both halves of the metalcraft stack and selects which to
//! run via a mode argument (or the `STARKBOT_MODE` env var):
//!
//!   starkbot-metal gateway   # Discord/Slack/GitHub gateway (default port 3000)
//!   starkbot-metal daemon    # the agent: event listener + flow scheduler
//!
//! Run it twice — two processes on two internal ports — and front them with an
//! external L7 router (Caddy for standalone, Traefik/Ingress for k3s) that maps
//! `/` to the daemon and `/gateway/*` to the gateway. The two ports are never
//! exposed publicly; only the router is.

#[tokio::main]
async fn main() {
    // Load .env before reading STARKBOT_MODE so the mode can live in the file.
    dotenvy::dotenv().ok();

    let mode = std::env::args()
        .nth(1)
        .or_else(|| std::env::var("STARKBOT_MODE").ok())
        .unwrap_or_else(|| "daemon".to_string());

    match mode.as_str() {
        "gateway" => metalcraft_agent_gateway::run().await,
        "daemon" => {
            if let Err(e) = metalcraft_agent::daemon::run_daemon().await {
                eprintln!("daemon exited with error: {e}");
                std::process::exit(1);
            }
        }
        other => {
            eprintln!("unknown mode: {other:?} (expected 'gateway' or 'daemon')");
            std::process::exit(2);
        }
    }
}
