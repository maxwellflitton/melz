//! An MCP server over HTTP that serves a folder of notes. No authentication.

use std::{error::Error, sync::Arc};

use axum::extract::{DefaultBodyLimit, State};
use axum::http::{header, HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::{routing::post, Router};
use clap::Parser;
use comb::Store;

// 1. Read the arguments. Unknown ones are refused, so that a misspelt
//    --read-only cannot leave the notes writable.
#[derive(Parser)]
struct Args {
    #[arg(long)]
    vault: String,
    #[arg(long)]
    read_only: bool,
    #[arg(long, default_value_t = 8080)]
    port: u16,
}

#[tokio::main]
async fn main() -> Result<(), Box<dyn Error>> {
    let args = Args::parse();

    // 2. Open the store. All requests share it.
    let config = serde_json::json!({
        "backend": "disk", "root": args.vault, "read_only": args.read_only,
    });
    let store = Arc::new(Store::open(&config.to_string())?);

    // 3. Each POST to /mcp is one JSON-RPC message. Other methods get a 405,
    //    which tells clients that there are no event streams.
    let app = Router::new()
        .route("/mcp", post(mcp))
        .layer(DefaultBodyLimit::max(16 * 1024 * 1024)) // the engine's own limit
        .with_state(store);

    // 6. Listen on this machine only, because anyone who can connect can use the notes.
    let listener = tokio::net::TcpListener::bind(("127.0.0.1", args.port)).await?;
    eprintln!("listening on http://127.0.0.1:{}/mcp", args.port);
    axum::serve(listener, app).await?;
    Ok(())
}

async fn mcp(
    State(store): State<Arc<Store>>,
    headers: HeaderMap,
    body: String,
) -> Result<Response, StatusCode> {
    // 4. Refuse web pages. Browsers send an Origin with every POST, and without
    //    this any page you visit could reach the server on your machine.
    if headers.contains_key(header::ORIGIN) {
        return Err(StatusCode::FORBIDDEN);
    }
    let content_type = headers
        .get(header::CONTENT_TYPE)
        .and_then(|value| value.to_str().ok());
    if content_type.and_then(|value| value.split(';').next()) != Some("application/json") {
        return Err(StatusCode::UNSUPPORTED_MEDIA_TYPE);
    }

    // 5. Answer with JSON, or with an empty 202 if it was a notification. The
    //    engine blocks, so it gets a thread where that is allowed.
    let answer = tokio::task::spawn_blocking(move || store.handle(&body)).await;
    match answer {
        Ok(Ok(Some(json))) => {
            Ok(([(header::CONTENT_TYPE, "application/json")], json).into_response())
        }
        Ok(Ok(None)) => Ok(StatusCode::ACCEPTED.into_response()),
        failure => {
            eprintln!("{failure:?}");
            Err(StatusCode::INTERNAL_SERVER_ERROR)
        }
    }
}
