//! An MCP server over HTTP that serves a folder of notes to whoever has a valid
//! OAuth access token. It checks tokens; it does not issue them.

use std::collections::HashMap;
use std::error::Error;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use axum::body::{to_bytes, Body};
use axum::extract::{Request, State};
use axum::http::{header, HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::Router;
use comb::Store;
use jsonwebtoken::{decode, decode_header, Algorithm, DecodingKey, Validation};
use serde_json::{json, Value};
use tokio::task::spawn_blocking;

type Result<T> = std::result::Result<T, Box<dyn Error + Send + Sync>>;

const METADATA_PATH: &str = "/.well-known/oauth-protected-resource/mcp";
const LEEWAY: u64 = 30; // seconds that the issuer's clock may differ from ours
const MAX_MESSAGE: usize = 16 * 1024 * 1024; // the engine's own limit

struct App {
    issuer: String,
    audience: String,
    metadata_url: String,
    scopes: &'static [&'static str],
    reader: Arc<Store>,
    writer: Arc<Store>,
    keys: Keys,
}

fn setting(name: &str) -> Result<String> {
    match std::env::var(name) {
        Ok(value) if !value.is_empty() => Ok(value),
        _ => Err(format!("set {name}").into()),
    }
}

#[tokio::main]
async fn main() -> Result<()> {
    // 1. Read the configuration from the environment.
    let vault = setting("VAULT_PATH")?;
    let issuer = setting("OAUTH_ISSUER")?; // exactly as in the tokens
    let jwks_url = setting("OAUTH_JWKS_URL")?; // the issuer's public keys
    let audience = setting("OAUTH_AUDIENCE")?; // this server's URL, as clients know it
    let port: u16 = setting("PORT").map_or(Ok(8080), |port| port.parse())?;
    let read_only = match setting("READ_ONLY").as_deref() {
        Ok("true") => true,
        Ok("false") | Err(_) => false,
        Ok(_) => return Err("READ_ONLY must be true or false".into()),
    };
    let base = audience
        .strip_suffix("/mcp")
        .ok_or("OAUTH_AUDIENCE must end in /mcp")?;
    let metadata_url = format!("{base}{METADATA_PATH}");

    // 2. Open the same notes twice. The read-only store does not have the tools that
    //    write, so which store a caller gets decides what they can do.
    let open = |read_only: bool| {
        let config = json!({ "backend": "disk", "root": vault, "read_only": read_only });
        Store::open(&config.to_string()).map(Arc::new)
    };
    let reader = open(true)?;
    let writer = if read_only {
        reader.clone()
    } else {
        open(false)?
    };
    let scopes: &[&str] = if read_only {
        &["notes:read"]
    } else {
        &["notes:read", "notes:write"]
    };

    let keys = Keys {
        url: jwks_url,
        cache: Mutex::default(),
    };
    let app = Arc::new(App {
        issuer,
        audience,
        metadata_url,
        scopes,
        reader,
        writer,
        keys,
    });
    let router = Router::new()
        .route(METADATA_PATH, get(metadata))
        .route("/mcp", post(mcp))
        .with_state(app);

    // 9. Listen on this machine only. Others connect through a proxy that adds HTTPS,
    //    without which tokens could be read on the way.
    let listener = tokio::net::TcpListener::bind(("127.0.0.1", port)).await?;
    eprintln!("listening on http://127.0.0.1:{port}/mcp");
    axum::serve(listener, router).await?;
    Ok(())
}

// 3. Get the issuer's keys when they are first needed, and again every ten minutes
//    or when a token names a key we do not have, because issuers replace them. Not
//    more than once in ten seconds, as anyone can send a token that names a key.
struct Keys {
    url: String,
    cache: Mutex<Cache>,
}

#[derive(Default)]
struct Cache {
    keys: HashMap<String, DecodingKey>,
    fetched: Option<Instant>,
}

impl Keys {
    fn find(&self, id: &str) -> Option<DecodingKey> {
        let mut cache = self.cache.lock().unwrap();
        let age = cache.fetched.map_or(Duration::MAX, |time| time.elapsed());
        if age.as_secs() > 600 || (age.as_secs() > 10 && !cache.keys.contains_key(id)) {
            match self.fetch() {
                Ok(keys) => cache.keys = keys,
                Err(error) => eprintln!("cannot get the keys: {error}"),
            }
            cache.fetched = Some(Instant::now());
        }
        cache.keys.get(id).cloned()
    }

    fn fetch(&self) -> Result<HashMap<String, DecodingKey>> {
        let timeout = Some(Duration::from_secs(5));
        let request = ureq::get(&self.url)
            .config()
            .timeout_global(timeout)
            .build();
        let body = request.call()?.body_mut().read_to_string()?;
        let set: Value = serde_json::from_str(&body)?;
        let mut keys = HashMap::new();
        for key in set["keys"].as_array().ok_or("no keys")? {
            let text = |name: &str| key[name].as_str().unwrap_or_default();
            if text("kty") == "RSA" && ["", "sig"].contains(&text("use")) {
                let public = DecodingKey::from_rsa_components(text("n"), text("e"))?;
                keys.insert(text("kid").to_owned(), public);
            }
        }
        Ok(keys)
    }
}

// 4. Check a token, and return the scopes it grants. Fails if it is not valid.
fn check_token(app: &App, token: &str) -> Result<Vec<String>> {
    let id = decode_header(token)?.kid.unwrap_or_default();
    let key = app.keys.find(&id).ok_or("unknown key")?;

    // The algorithm is ours to choose, not the token's. A token could ask for "none".
    let mut rules = Validation::new(Algorithm::RS256);
    rules.set_required_spec_claims(&["iss", "aud", "exp"]);
    rules.set_issuer(&[&app.issuer]);
    // Without the audience check, a token that the same issuer gave out for another
    // service would work here too.
    rules.set_audience(&[&app.audience]);
    rules.validate_nbf = true; // off by default
    rules.leeway = LEEWAY;
    let claims = decode::<Value>(token, &key, &rules)?.claims;
    let scope = claims["scope"].as_str().unwrap_or_default();
    Ok(scope.split(' ').map(str::to_owned).collect())
}

/// Refuses, and tells the client where to find out how to get a token.
fn challenge(app: &App, status: StatusCode, error: Option<&str>) -> Response {
    let error = error.map_or(String::new(), |error| format!("error=\"{error}\", "));
    let challenge = format!(
        "Bearer {error}resource_metadata=\"{}\", scope=\"{}\"",
        app.metadata_url,
        app.scopes.join(" ")
    );
    (status, [(header::WWW_AUTHENTICATE, challenge)]).into_response()
}

// 5. Say which issuer to get a token from. Anyone may read this.
async fn metadata(State(app): State<Arc<App>>) -> Response {
    let metadata = json!({
        "resource": app.audience,
        "authorization_servers": [app.issuer],
        "scopes_supported": app.scopes,
        "bearer_methods_supported": ["header"],
    });
    axum::Json(metadata).into_response()
}

// 6. Each POST to /mcp is one JSON-RPC message. Other methods get a 405, which tells
//    clients that there are no event streams.
async fn mcp(State(app): State<Arc<App>>, request: Request) -> Response {
    let (parts, body) = request.into_parts();
    if parts.headers.contains_key(header::ORIGIN) {
        return StatusCode::FORBIDDEN.into_response(); // from a web page
    }

    // 7. No message is read without a valid token. The scope picks the store. Getting
    //    the keys and using the engine both block, so they go where that is allowed.
    let Some(token) = bearer(&parts.headers) else {
        return challenge(&app, StatusCode::UNAUTHORIZED, None);
    };
    let checking = app.clone();
    let granted = match spawn_blocking(move || check_token(&checking, &token)).await {
        Ok(Ok(granted)) => granted,
        Ok(Err(error)) => {
            eprintln!("refused a token: {error}");
            return challenge(&app, StatusCode::UNAUTHORIZED, Some("invalid_token"));
        }
        Err(_) => return StatusCode::INTERNAL_SERVER_ERROR.into_response(),
    };
    let grants = |scope: &str| granted.iter().any(|granted| granted == scope);
    let store = if grants("notes:write") {
        app.writer.clone()
    } else if grants("notes:read") {
        app.reader.clone()
    } else {
        return challenge(&app, StatusCode::FORBIDDEN, Some("insufficient_scope"));
    };

    // 8. Pass the message to the engine, which knows nothing of all this. Answer with
    //    JSON, or with an empty 202 if it was a notification.
    if !is_json(&parts.headers) {
        return StatusCode::UNSUPPORTED_MEDIA_TYPE.into_response();
    }
    answer(store, body)
        .await
        .unwrap_or_else(|status| status.into_response())
}

async fn answer(store: Arc<Store>, body: Body) -> std::result::Result<Response, StatusCode> {
    let message = to_bytes(body, MAX_MESSAGE)
        .await
        .map_err(|_| StatusCode::PAYLOAD_TOO_LARGE)?;
    let message = String::from_utf8(message.into()).map_err(|_| StatusCode::BAD_REQUEST)?;
    match spawn_blocking(move || store.handle(&message)).await {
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

fn bearer(headers: &HeaderMap) -> Option<String> {
    let value = headers.get(header::AUTHORIZATION)?.to_str().ok()?;
    let (scheme, token) = value.split_once(' ')?;
    (scheme.eq_ignore_ascii_case("bearer")).then(|| token.trim().to_owned())
}

fn is_json(headers: &HeaderMap) -> bool {
    let value = headers.get(header::CONTENT_TYPE);
    let value = value
        .and_then(|value| value.to_str().ok())
        .unwrap_or_default();
    let media_type = value.split(';').next().unwrap_or_default();
    media_type.trim().eq_ignore_ascii_case("application/json")
}
