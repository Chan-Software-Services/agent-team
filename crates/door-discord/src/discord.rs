use std::sync::Arc;
use std::time::Duration;

use http_body_util::{BodyExt, Full};
use hyper::body::Bytes;
use hyper::header::{self, HeaderValue};
use hyper::{Method, Request, StatusCode, Uri};
use hyper_rustls::HttpsConnector;
use hyper_util::client::legacy::Client;
use hyper_util::client::legacy::connect::HttpConnector;
use hyper_util::rt::TokioExecutor;
use jiff::Timestamp;
use serde_json::Value;
use team_api::door::{DoorFailure, DoorFailureClass};
use tokio::runtime::Runtime;

use crate::config::Secret;

pub const API: &str = "https://discord.com/api/v10";
pub const API_VARIABLE: &str = "TEAM_DISCORD_API";
pub const CALL: Duration = Duration::from_secs(10);
pub const UPLOAD: Duration = Duration::from_secs(120);
const UNNAMED_WAIT: f64 = 1.0;
const LEAST_WAIT: f64 = 0.1;
const MOST_WAIT: f64 = 3_600.0;
pub const USER_AGENT: &str = "DiscordBot (door-discord, 0.1.0)";

#[derive(Debug, Clone, PartialEq)]
pub enum Body {
    Empty,
    Json(Value),
    Form { boundary: String, bytes: Bytes },
}

impl Body {
    fn parts(&self) -> (Option<String>, Bytes) {
        match self {
            Body::Empty => (None, Bytes::new()),
            Body::Json(value) => (
                Some("application/json".to_owned()),
                Bytes::from(value.to_string()),
            ),
            Body::Form { boundary, bytes } => (
                Some(format!("multipart/form-data; boundary={boundary}")),
                bytes.clone(),
            ),
        }
    }

    fn bound(&self) -> Duration {
        match self {
            Body::Form { .. } => UPLOAD,
            Body::Empty | Body::Json(_) => CALL,
        }
    }
}

pub fn base_from(named: Option<String>) -> Result<String, String> {
    match named {
        None => Ok(API.to_owned()),
        Some(base) if base.starts_with("http://127.0.0.1:") || base.starts_with("https://") => {
            Ok(base.trim_end_matches('/').to_owned())
        }
        Some(base) => Err(format!(
            "{API_VARIABLE} is honoured only when it starts with http://127.0.0.1: or https://, not {base}"
        )),
    }
}

pub struct Api {
    base: String,
    runtime: Runtime,
    client: Client<HttpsConnector<HttpConnector>, Full<Bytes>>,
}

impl Api {
    pub fn new(base: String) -> Result<Api, String> {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .map_err(|cause| format!("the door's runtime did not start: {cause}"))?;
        let mut roots = rustls::RootCertStore::empty();
        let native = rustls_native_certs::load_native_certs();
        for certificate in native.certs {
            let _skipped = roots.add(certificate);
        }
        if roots.is_empty() && base.starts_with("https://") {
            return Err(format!(
                "the OS's root certificates could not be read, so Discord cannot be reached: {}",
                native
                    .errors
                    .first()
                    .map_or_else(|| "none found".to_owned(), ToString::to_string)
            ));
        }
        let provider = Arc::new(ring_provider());
        let tls = rustls::ClientConfig::builder_with_provider(provider)
            .with_safe_default_protocol_versions()
            .map_err(|cause| format!("the TLS setup was refused: {cause}"))?
            .with_root_certificates(roots)
            .with_no_client_auth();
        let connector = hyper_rustls::HttpsConnectorBuilder::new()
            .with_tls_config(tls)
            .https_or_http()
            .enable_http1()
            .build();
        let client = runtime.block_on(async {
            Client::builder(TokioExecutor::new())
                .pool_idle_timeout(Duration::from_secs(60))
                .build(connector)
        });
        Ok(Api {
            base,
            runtime,
            client,
        })
    }

    #[must_use]
    pub fn base(&self) -> &str {
        &self.base
    }

    pub fn call(
        &self,
        token: &Secret,
        method: &Method,
        path: &str,
        body: &Body,
        deadline: Timestamp,
    ) -> Result<Value, DoorFailure> {
        let what = format!("{method} {path}");
        loop {
            let (status, retry, bytes) = self.once(token, method, path, body, &what)?;
            if status.is_success() {
                return if bytes.is_empty() {
                    Ok(Value::Null)
                } else {
                    serde_json::from_slice(&bytes).map_err(|cause| {
                        DoorFailure::new(
                            DoorFailureClass::Unavailable,
                            format!("Discord's answer to {what} is not JSON: {cause}"),
                        )
                    })
                };
            }
            let said = said(&bytes);
            if status == StatusCode::TOO_MANY_REQUESTS {
                let pause = asked_wait(retry, &bytes);
                let after = Timestamp::now().checked_add(pause).ok();
                if after.is_some_and(|after| after < deadline) {
                    std::thread::sleep(pause);
                    continue;
                }
                return Err(DoorFailure::new(
                    DoorFailureClass::Unavailable,
                    format!(
                        "Discord is rate-limiting the bot (429) on {what}: try again in {} s, past the job's deadline",
                        pause.as_secs_f64()
                    ),
                ));
            }
            if status == StatusCode::NOT_FOUND {
                return Err(DoorFailure::new(
                    DoorFailureClass::NotFound,
                    format!("Discord has no such thing for {what} (404){said}"),
                ));
            }
            if status.is_server_error() {
                return Err(DoorFailure::new(
                    DoorFailureClass::Unavailable,
                    format!("Discord failed {what} ({status}){said}"),
                ));
            }
            return Err(DoorFailure::new(
                DoorFailureClass::Refused,
                format!("Discord refused {what} ({status}){said}"),
            ));
        }
    }

    fn once(
        &self,
        token: &Secret,
        method: &Method,
        path: &str,
        body: &Body,
        what: &str,
    ) -> Result<(StatusCode, Option<f64>, Bytes), DoorFailure> {
        let unavailable = |reason: String| DoorFailure::new(DoorFailureClass::Unavailable, reason);
        let uri: Uri = format!("{}/{path}", self.base)
            .parse()
            .map_err(|cause| DoorFailure::new(DoorFailureClass::Bug, format!("{what}: {cause}")))?;
        let mut authorization = HeaderValue::from_str(&format!("Bot {}", token.reveal()))
            .map_err(|_| {
                DoorFailure::new(
                    DoorFailureClass::Refused,
                    "the DISCORD_BOT_TOKEN line of ~/.claude/channels/discord/.env is no header value",
                )
            })?;
        authorization.set_sensitive(true);
        let (content_type, bytes) = body.parts();
        let mut request = Request::builder()
            .method(method.clone())
            .uri(uri)
            .header(header::AUTHORIZATION, authorization)
            .header(header::USER_AGENT, USER_AGENT);
        if let Some(content_type) = content_type {
            request = request.header(header::CONTENT_TYPE, content_type);
        }
        let request = request
            .body(Full::new(bytes))
            .map_err(|cause| DoorFailure::new(DoorFailureClass::Bug, format!("{what}: {cause}")))?;
        let bound = body.bound();
        let exchange = async {
            let response = self.client.request(request).await.map_err(|cause| {
                unavailable(format!(
                    "Discord could not be reached for {what}: {}",
                    chain(&cause)
                ))
            })?;
            let status = response.status();
            let retry = response
                .headers()
                .get(header::RETRY_AFTER)
                .and_then(|value| value.to_str().ok())
                .and_then(|value| value.trim().parse::<f64>().ok());
            let bytes = response
                .into_body()
                .collect()
                .await
                .map_err(|cause| {
                    unavailable(format!("Discord's answer to {what} broke off: {cause}"))
                })?
                .to_bytes();
            Ok((status, retry, bytes))
        };
        self.runtime
            .block_on(async { tokio::time::timeout(bound, exchange).await })
            .unwrap_or_else(|_elapsed| {
                Err(unavailable(format!(
                    "Discord did not answer {what} within {} seconds",
                    bound.as_secs()
                )))
            })
    }
}

#[expect(
    deprecated,
    reason = "the TLS is on ring by the spec, whose provider rustls 0.23.48 marks deprecated for lacking post-quantum key exchange"
)]
fn ring_provider() -> rustls::crypto::CryptoProvider {
    rustls::crypto::ring::default_provider()
}

fn chain(error: &dyn std::error::Error) -> String {
    let mut text = error.to_string();
    let mut source = error.source();
    while let Some(cause) = source {
        text.push_str(": ");
        text.push_str(&cause.to_string());
        source = cause.source();
    }
    text
}

fn said(bytes: &Bytes) -> String {
    serde_json::from_slice::<Value>(bytes)
        .ok()
        .and_then(|answer| {
            answer
                .get("message")
                .and_then(Value::as_str)
                .map(str::to_owned)
        })
        .map(|message| format!(": {message}"))
        .unwrap_or_default()
}

fn asked_wait(header: Option<f64>, body: &Bytes) -> Duration {
    let usable = |wait: &f64| wait.is_finite() && *wait >= 0.0;
    let wait = header
        .filter(usable)
        .or_else(|| retry_in_body(body).filter(usable))
        .unwrap_or(UNNAMED_WAIT);
    Duration::from_secs_f64(wait.clamp(LEAST_WAIT, MOST_WAIT))
}

fn retry_in_body(bytes: &Bytes) -> Option<f64> {
    serde_json::from_slice::<Value>(bytes)
        .ok()?
        .get("retry_after")?
        .as_f64()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_base_is_discord_unless_named_and_only_loopback_or_https_is_honoured() {
        assert_eq!(base_from(None), Ok(API.to_owned()));
        assert_eq!(
            base_from(Some("http://127.0.0.1:4100/api/".to_owned())),
            Ok("http://127.0.0.1:4100/api".to_owned())
        );
        assert_eq!(
            base_from(Some("https://example.test/api".to_owned())),
            Ok("https://example.test/api".to_owned())
        );
        for refused in [
            "http://example.test/api",
            "http://127.0.0.10:80",
            "http://localhost:4100",
        ] {
            assert!(base_from(Some(refused.to_owned())).is_err(), "{refused}");
        }
    }
}
