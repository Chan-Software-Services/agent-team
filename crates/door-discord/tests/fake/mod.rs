use std::collections::HashMap;
use std::io;
use std::net::SocketAddr;
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::Duration;

use http_body_util::{BodyExt, Full};
use hyper::body::{Bytes, Incoming};
use hyper::server::conn::http1;
use hyper::service::service_fn;
use hyper::{Request, Response, StatusCode};
use hyper_util::rt::TokioIo;
use serde_json::Value;
use tokio::sync::oneshot;

#[derive(Debug, Clone)]
pub struct Call {
    pub method: String,
    pub path: String,
    pub query: Option<String>,
    pub authorization: Option<String>,
    pub content_type: Option<String>,
    pub body: Vec<u8>,
}

impl Call {
    pub fn json(&self) -> Value {
        serde_json::from_slice(&self.body).expect("a JSON body")
    }

    pub fn line(&self) -> String {
        format!("{} {}", self.method, self.path)
    }

    pub fn text(&self) -> String {
        String::from_utf8_lossy(&self.body).into_owned()
    }

    pub fn payload(&self) -> Option<Value> {
        let is_form = self
            .content_type
            .as_deref()
            .is_some_and(|kind| kind.starts_with("multipart/form-data"));
        if !is_form {
            return serde_json::from_slice(&self.body).ok();
        }
        let text = self.text();
        let (_, rest) = text.split_once("name=\"payload_json\"")?;
        let (_, rest) = rest.split_once("\r\n\r\n")?;
        serde_json::from_str(rest.split_once("\r\n")?.0).ok()
    }

    fn enforced_nonce(&self) -> Option<String> {
        let payload = self.payload()?;
        if payload.get("enforce_nonce") != Some(&Value::Bool(true)) {
            return None;
        }
        Some(payload.get("nonce")?.as_str()?.to_owned())
    }

    fn makes_a_message(&self) -> bool {
        self.method == "POST" && self.path.ends_with("/messages")
    }
}

#[derive(Debug, Clone)]
pub struct Answer {
    pub status: u16,
    pub headers: Vec<(String, String)>,
    pub body: String,
    pub delay: Duration,
    pub lost: bool,
}

pub fn ok(body: Value) -> Answer {
    status(200, body)
}

pub fn status(status: u16, body: Value) -> Answer {
    Answer {
        status,
        headers: Vec::new(),
        body: body.to_string(),
        delay: Duration::ZERO,
        lost: false,
    }
}

pub fn limited(retry_after: &str) -> Answer {
    Answer {
        headers: vec![("retry-after".to_owned(), retry_after.to_owned())],
        ..status(
            429,
            serde_json::json!({"message": "You are being rate limited.", "retry_after": 1.0}),
        )
    }
}

pub fn slow(delay: Duration, body: Value) -> Answer {
    Answer { delay, ..ok(body) }
}

pub fn lost(body: Value) -> Answer {
    Answer {
        lost: true,
        ..ok(body)
    }
}

#[derive(Default)]
struct Routes {
    answers: HashMap<String, Vec<Answer>>,
    calls: Vec<Call>,
    messages: Vec<Message>,
}

struct Message {
    nonce: Option<String>,
    body: String,
}

impl Routes {
    fn answer(&mut self, call: Call) -> Answer {
        let line = call.line();
        let nonce = call.enforced_nonce();
        let makes_a_message = call.makes_a_message();
        self.calls.push(call);
        let first = self
            .messages
            .iter()
            .find(|message| nonce.is_some() && message.nonce == nonce);
        if let Some(first) = first {
            return Answer {
                body: first.body.clone(),
                ..status(200, Value::Null)
            };
        }
        let answers = self.answers.entry(line).or_default();
        let found = if answers.len() > 1 {
            Some(answers.remove(0))
        } else {
            answers.first().cloned()
        };
        let found = found.unwrap_or_else(|| {
            status(
                404,
                serde_json::json!({"message": "Unknown route in the fake", "code": 0}),
            )
        });
        if makes_a_message && found.status == 200 {
            self.messages.push(Message {
                nonce,
                body: found.body.clone(),
            });
        }
        found
    }
}

pub struct FakeDiscord {
    routes: Arc<Mutex<Routes>>,
    address: SocketAddr,
    stop: Option<oneshot::Sender<()>>,
    server: Option<JoinHandle<()>>,
}

impl Drop for FakeDiscord {
    fn drop(&mut self) {
        if let Some(stop) = self.stop.take() {
            let _ignored = stop.send(());
        }
        if let Some(server) = self.server.take() {
            let _ignored = server.join();
        }
    }
}

impl FakeDiscord {
    pub fn start() -> FakeDiscord {
        let routes = Arc::new(Mutex::new(Routes::default()));
        let (stop, stopped) = oneshot::channel::<()>();
        let (ready, listening) = std::sync::mpsc::channel();
        let server = {
            let routes = Arc::clone(&routes);
            thread::spawn(move || {
                let runtime = tokio::runtime::Builder::new_current_thread()
                    .enable_all()
                    .build()
                    .expect("a runtime");
                runtime.block_on(async move {
                    let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
                        .await
                        .expect("a port");
                    ready
                        .send(listener.local_addr().expect("an address"))
                        .expect("the test waits");
                    let mut stopped = stopped;
                    loop {
                        tokio::select! {
                            accepted = listener.accept() => {
                                let (stream, _) = accepted.expect("a connection");
                                let routes = Arc::clone(&routes);
                                tokio::spawn(async move {
                                    let service = service_fn(move |request| {
                                        let routes = Arc::clone(&routes);
                                        async move { answer(&routes, request).await }
                                    });
                                    let _closed = http1::Builder::new()
                                        .serve_connection(TokioIo::new(stream), service)
                                        .await;
                                });
                            }
                            _ = &mut stopped => break,
                        }
                    }
                });
            })
        };
        let address = listening.recv().expect("the fake listens");
        FakeDiscord {
            routes,
            address,
            stop: Some(stop),
            server: Some(server),
        }
    }

    pub fn base(&self) -> String {
        format!("http://{}/api/v10", self.address)
    }

    pub fn on(&self, line: &str, answers: Vec<Answer>) {
        self.routes
            .lock()
            .expect("the routes")
            .answers
            .insert(line.to_owned(), answers);
    }

    pub fn calls(&self) -> Vec<Call> {
        self.routes.lock().expect("the routes").calls.clone()
    }

    pub fn messages(&self) -> usize {
        self.message_count()()
    }

    pub fn message_count(&self) -> impl Fn() -> usize + Send + use<> {
        let routes = Arc::clone(&self.routes);
        move || routes.lock().expect("the routes").messages.len()
    }

    pub fn lines(&self) -> Vec<String> {
        self.calls().iter().map(Call::line).collect()
    }
}

async fn answer(
    routes: &Mutex<Routes>,
    request: Request<Incoming>,
) -> Result<Response<Full<Bytes>>, io::Error> {
    let method = request.method().to_string();
    let path = request
        .uri()
        .path()
        .strip_prefix("/api/v10/")
        .unwrap_or_else(|| request.uri().path())
        .to_owned();
    let query = request.uri().query().map(str::to_owned);
    let header = |name: hyper::header::HeaderName| {
        request
            .headers()
            .get(name)
            .and_then(|value| value.to_str().ok())
            .map(str::to_owned)
    };
    let authorization = header(hyper::header::AUTHORIZATION);
    let content_type = header(hyper::header::CONTENT_TYPE);
    let body = request
        .into_body()
        .collect()
        .await
        .map(|collected| collected.to_bytes().to_vec())
        .unwrap_or_default();
    let call = Call {
        method,
        path,
        query,
        authorization,
        content_type,
        body,
    };
    let found = routes.lock().expect("the routes").answer(call);
    tokio::time::sleep(found.delay).await;
    if found.lost {
        return Err(io::Error::other("the fake breaks the connection"));
    }
    let mut response = Response::builder()
        .status(StatusCode::from_u16(found.status).expect("a status"))
        .header("content-type", "application/json");
    for (name, value) in &found.headers {
        response = response.header(name, value);
    }
    Ok(response
        .body(Full::new(Bytes::from(found.body)))
        .expect("a response"))
}
