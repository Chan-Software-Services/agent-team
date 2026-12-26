use std::sync::Arc;
use std::time::{Duration, Instant};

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

enum Leeway {
    Strict,
    OneResend,
    Refusal(u64),
}

enum Sent {
    Answered(StatusCode, Option<f64>, Bytes),
    Unanswered(DoorFailure),
}

pub type Clock = Box<dyn Fn() -> Timestamp + Send>;

pub struct Api {
    base: String,
    call: Duration,
    clock: Clock,
    runtime: Runtime,
    client: Client<HttpsConnector<HttpConnector>, Full<Bytes>>,
}

impl Api {
    pub fn new(base: String, call: Duration) -> Result<Api, String> {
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
            call,
            clock: Box::new(Timestamp::now),
            runtime,
            client,
        })
    }

    #[must_use]
    pub fn with_clock(self, clock: Clock) -> Api {
        Api { clock, ..self }
    }

    #[must_use]
    pub fn base(&self) -> &str {
        &self.base
    }

    #[must_use]
    pub fn now(&self) -> Timestamp {
        (self.clock)()
    }

    pub fn call(
        &self,
        token: &Secret,
        method: &Method,
        path: &str,
        body: &Body,
        deadline: Timestamp,
    ) -> Result<Value, DoorFailure> {
        self.exchange(token, method, path, body, deadline, Leeway::Strict)
            .map(Option::unwrap_or_default)
    }

    pub fn call_unless_coded(
        &self,
        token: &Secret,
        method: &Method,
        path: &str,
        body: &Body,
        deadline: Timestamp,
        code: u64,
    ) -> Result<Option<Value>, DoorFailure> {
        self.exchange(token, method, path, body, deadline, Leeway::Refusal(code))
    }

    pub fn call_again_if_unanswered(
        &self,
        token: &Secret,
        method: &Method,
        path: &str,
        body: &Body,
        deadline: Timestamp,
    ) -> Result<Value, DoorFailure> {
        self.exchange(token, method, path, body, deadline, Leeway::OneResend)
            .map(Option::unwrap_or_default)
    }

    fn exchange(
        &self,
        token: &Secret,
        method: &Method,
        path: &str,
        body: &Body,
        deadline: Timestamp,
        leeway: Leeway,
    ) -> Result<Option<Value>, DoorFailure> {
        let what = format!("{method} {path}");
        let left = Duration::try_from(deadline.duration_since(self.now())).unwrap_or_default();
        let until = Instant::now() + left;
        let mut resends = u8::from(matches!(leeway, Leeway::OneResend));
        loop {
            if Instant::now() >= until {
                return Err(DoorFailure::new(
                    DoorFailureClass::Unavailable,
                    format!("the job's deadline passed before {what} was sent to Discord"),
                ));
            }
            let (status, retry, bytes) = match self.once(token, method, path, body, &what, until)? {
                Sent::Answered(status, retry, bytes) => (status, retry, bytes),
                Sent::Unanswered(_) if resends > 0 && Instant::now() < until => {
                    resends -= 1;
                    continue;
                }
                Sent::Unanswered(failure) => return Err(failure),
            };
            if status.is_success() {
                return if bytes.is_empty() {
                    Ok(Some(Value::Null))
                } else {
                    serde_json::from_slice(&bytes).map(Some).map_err(|cause| {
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
                if Instant::now() + pause < until {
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
            if matches!(leeway, Leeway::Refusal(excused) if code(&bytes) == Some(excused)) {
                return Ok(None);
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
        until: Instant,
    ) -> Result<Sent, DoorFailure> {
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
        let bound = match body {
            Body::Form { .. } => UPLOAD,
            Body::Empty | Body::Json(_) => self.call,
        };
        let bound_end = Instant::now() + bound;
        let (end, in_time) = if until <= bound_end {
            (until, "before the job's deadline".to_owned())
        } else {
            (bound_end, format!("within {} seconds", bound.as_secs_f64()))
        };
        let exchange = async {
            let response = self.client.request(request).await.map_err(|cause| {
                format!("Discord could not be reached for {what}: {}", chain(&cause))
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
                .map_err(|cause| format!("Discord's answer to {what} broke off: {cause}"))?
                .to_bytes();
            Ok(Sent::Answered(status, retry, bytes))
        };
        let sent = self
            .runtime
            .block_on(async { tokio::time::timeout_at(end.into(), exchange).await })
            .unwrap_or_else(|_elapsed| Err(format!("Discord did not answer {what} {in_time}")));
        Ok(sent.unwrap_or_else(|reason| {
            Sent::Unanswered(DoorFailure::new(DoorFailureClass::Unavailable, reason))
        }))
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

fn code(bytes: &Bytes) -> Option<u64> {
    serde_json::from_slice::<Value>(bytes)
        .ok()?
        .get("code")?
        .as_u64()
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
