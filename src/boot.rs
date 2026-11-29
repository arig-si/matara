//! Boot order (SPEC §8): config → logging → DB pool → migrations → bootstrap Owner → background jobs →
//! bind → serve; graceful shutdown on SIGTERM and SIGINT (10 s drain).

use crate::{
    app::{bootstrap, jobs},
    config::{Config, LogFormat},
    crypto::Keys,
    http, store,
};
use serde_json::{Value, json};
use std::{sync::Arc, time::Duration};
use tokio::{net::TcpListener, signal, sync::watch};
use tracing_subscriber::EnvFilter;

pub const DRAIN: Duration = Duration::from_secs(10);

pub fn init_logging(config: &Config) {
    let filter = EnvFilter::try_new(&config.log).unwrap_or_else(|_| EnvFilter::new("info"));
    let b = tracing_subscriber::fmt().with_env_filter(filter);
    let _ = match config.log_format {
        LogFormat::Json => b.json().flatten_event(true).try_init(),
        LogFormat::Pretty => b.try_init(),
    };
}

/// Resolves on SIGINT or SIGTERM.
pub async fn shutdown_signal() {
    let ctrl_c = async {
        let _ = signal::ctrl_c().await;
    };
    #[cfg(unix)]
    let term = async {
        if let Ok(mut s) = signal::unix::signal(signal::unix::SignalKind::terminate()) {
            s.recv().await;
        }
    };
    #[cfg(not(unix))]
    let term = std::future::pending::<()>();
    tokio::select! { () = ctrl_c => {}, () = term => {} }
}

pub async fn serve() -> Result<(), Box<dyn std::error::Error>> {
    let config = Config::from_env()?;
    init_logging(&config);
    let pool = store::connect(&config).await?;
    store::migrate(&pool).await?;
    tracing::info!("migrations applied");
    match bootstrap::ensure_owner(&pool, &config).await? {
        bootstrap::Bootstrap::Created => tracing::info!("bootstrap Owner created"),
        bootstrap::Bootstrap::OwnerExists | bootstrap::Bootstrap::NotConfigured => {}
    }

    let (stop_tx, stop_rx) = watch::channel(false);
    let purge = jobs::spawn_idempotency_purge(pool.clone(), stop_rx.clone());
    let sweep = jobs::spawn_responding_sweep(pool.clone(), config.responding(), stop_rx);

    let listener = TcpListener::bind(config.listen).await?;
    tracing::info!(addr = %listener.local_addr()?, base_url = %config.base_url, "listening");
    let state = http::AppState::new(pool.clone(), config);
    if let Some(oidc) = &state.oidc {
        oidc.spawn_discovery();
    }
    let hub = state.hub.clone();
    let app = http::router(state);
    let stop = async move {
        shutdown_signal().await;
        hub.shutdown(); // streams send `closing` (server_shutdown) and end
    };
    http::serve(listener, app, stop, DRAIN).await?;

    let _ = stop_tx.send(true);
    let _ = purge.await;
    let _ = sweep.await;
    pool.close().await;
    tracing::info!("stopped");
    Ok(())
}

/// `matara owner-token --name <name> [--replace]` (ADR-0025): with the configuration `serve` reads, apply the
/// migrations, make the bootstrap Owner when it is configured and missing, and get the Owner's token of that name.
/// The answer is one JSON object for stdout; the whole token is in it only when one was made now. Nothing is
/// logged, so stdout carries the answer alone.
pub async fn owner_token(name: &str, replace: bool) -> Result<Value, Box<dyn std::error::Error>> {
    bootstrap::check_token_name(name)?;
    let config = Config::from_env()?;
    let pool = store::connect(&config).await?;
    store::migrate(&pool).await?;
    bootstrap::ensure_owner(&pool, &config).await?;
    let keys = Arc::new(Keys::derive(config.secret_key.expose()));
    let out = bootstrap::owner_token(&pool, keys, name, replace).await;
    pool.close().await;
    let made = |status: &str, t: &crate::app::tokens::CreatedToken| {
        json!({
            "status": status,
            "id": t.row.id,
            "name": t.row.name,
            "scopes": t.row.scopes,
            "token": t.secret,
        })
    };
    Ok(match out? {
        bootstrap::OwnerToken::Created(t) => made("created", &t),
        bootstrap::OwnerToken::Exists { id } => json!({"status": "exists", "id": id, "name": name}),
        bootstrap::OwnerToken::Replaced { token, revoked } => {
            let mut v = made("replaced", &token);
            v["revoked"] = json!(revoked);
            v
        }
    })
}
