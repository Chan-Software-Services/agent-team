use std::collections::VecDeque;
use std::convert::Infallible;
use std::io;
use std::os::unix::net::UnixListener;
use std::path::{Path, PathBuf};
use std::pin::Pin;
use std::sync::{Arc, Mutex, PoisonError};
use std::task::{Context, Poll};
use std::thread::{self, JoinHandle};
use std::time::Duration;

use http_body_util::combinators::BoxBody;
use http_body_util::{BodyExt, Full};
use hyper::body::{Body, Bytes, Frame, Incoming};
use hyper::service::service_fn;
use hyper::{Request, Response};
use hyper_util::rt::TokioIo;
use tokio::sync::Notify;

use team_model::authority::Verb;

use crate::wire::{API_VERSION, Hello, socket_path};

pub type Script = Arc<dyn Fn(&Call) -> Reply + Send + Sync>;

pub type Greeting = Arc<dyn Fn(usize) -> Option<Reply> + Send + Sync>;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Call {
    pub method: String,
    pub path: String,
    pub query: Option<String>,
    pub body: String,
    pub home: PathBuf,
    pub nth: usize,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Reply {
    status: u16,
    content: Content,
    delay: Duration,
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum Content {
    Text(String),
    Chunks(Vec<Vec<u8>>),
    Hold,
    Close,
}

impl Reply {
    fn of(status: u16, content: Content) -> Reply {
        Reply {
            status,
            content,
            delay: Duration::ZERO,
        }
    }

    #[must_use]
    pub fn json(status: u16, text: impl Into<String>) -> Reply {
        Reply::of(status, Content::Text(text.into()))
    }

    #[must_use]
    pub fn status(status: u16) -> Reply {
        Reply::json(status, "")
    }

    #[must_use]
    pub fn chunked(chunks: Vec<Vec<u8>>) -> Reply {
        Reply::of(200, Content::Chunks(chunks))
    }

    #[must_use]
    pub fn hold() -> Reply {
        Reply::of(200, Content::Hold)
    }

    #[must_use]
    pub fn close() -> Reply {
        Reply::of(200, Content::Close)
    }

    #[must_use]
    pub fn after(self, delay: Duration) -> Reply {
        Reply { delay, ..self }
    }
}

#[derive(Debug, Clone, Default)]
pub struct Seen {
    calls: Arc<Mutex<Vec<Call>>>,
    left: Arc<Mutex<Vec<String>>>,
}

impl Seen {
    #[must_use]
    pub fn all(&self) -> Vec<Call> {
        self.calls
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }

    #[must_use]
    pub fn left(&self) -> Vec<String> {
        self.left
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }

    #[must_use]
    pub fn except_hello(&self) -> Vec<Call> {
        self.all()
            .into_iter()
            .filter(|call| call.path != Verb::Hello.path())
            .collect()
    }

    fn record(&self, mut call: Call) -> Call {
        let mut calls = self.calls.lock().unwrap_or_else(PoisonError::into_inner);
        call.nth = calls
            .iter()
            .filter(|before| before.method == call.method && before.path == call.path)
            .count();
        calls.push(call.clone());
        call
    }
}

#[must_use]
pub fn hello_of(home: &Path) -> Hello {
    Hello {
        api: API_VERSION,
        team_home: home.to_path_buf(),
        machine: "test-pc".to_owned(),
        pid: 7,
        started_at: "2026-12-02T10:00:00Z".to_owned(),
        version: "0.1.0".to_owned(),
    }
}

pub struct Fake {
    seen: Seen,
    socket: PathBuf,
    stop: Arc<Notify>,
    thread: Option<JoinHandle<()>>,
}

impl Fake {
    pub fn serve(
        runtime: &Path,
        home: &Path,
        script: impl Fn(&Call) -> Reply + Send + Sync + 'static,
    ) -> io::Result<Fake> {
        let canonical = home.canonicalize()?;
        let hello = hello_of(&canonical);
        Fake::serve_as(runtime, home, &hello, script)
    }

    pub fn serve_as(
        runtime: &Path,
        home: &Path,
        hello: &Hello,
        script: impl Fn(&Call) -> Reply + Send + Sync + 'static,
    ) -> io::Result<Fake> {
        Fake::start(runtime, home, hello, Arc::new(|_| None), Arc::new(script))
    }

    pub fn serve_hello(
        runtime: &Path,
        home: &Path,
        greeting: impl Fn(usize) -> Option<Reply> + Send + Sync + 'static,
        script: impl Fn(&Call) -> Reply + Send + Sync + 'static,
    ) -> io::Result<Fake> {
        let hello = hello_of(&home.canonicalize()?);
        Fake::start(runtime, home, &hello, Arc::new(greeting), Arc::new(script))
    }

    fn start(
        runtime: &Path,
        home: &Path,
        hello: &Hello,
        greeting: Greeting,
        script: Script,
    ) -> io::Result<Fake> {
        let socket = socket_path(runtime, home).map_err(io::Error::other)?;
        let canonical = home.canonicalize()?;
        let hello = serde_json::to_string(hello).map_err(io::Error::other)?;
        let listener = UnixListener::bind(&socket)?;
        listener.set_nonblocking(true)?;
        let seen = Seen::default();
        let stop = Arc::new(Notify::new());
        let serving = Serving {
            seen: seen.clone(),
            home: canonical,
            hello,
            greeting,
            script,
        };
        let stopped = Arc::clone(&stop);
        let thread = thread::spawn(move || run(listener, &serving, &stopped));
        Ok(Fake {
            seen,
            socket,
            stop,
            thread: Some(thread),
        })
    }

    #[must_use]
    pub fn seen(&self) -> Seen {
        self.seen.clone()
    }

    #[must_use]
    pub fn socket(&self) -> &Path {
        &self.socket
    }

    pub fn detach(mut self) -> Seen {
        self.thread = None;
        self.seen.clone()
    }
}

impl Drop for Fake {
    fn drop(&mut self) {
        if let Some(thread) = self.thread.take() {
            self.stop.notify_one();
            let _ignored = thread.join();
        }
    }
}

#[derive(Clone)]
struct Serving {
    seen: Seen,
    home: PathBuf,
    hello: String,
    greeting: Greeting,
    script: Script,
}

fn run(listener: UnixListener, serving: &Serving, stop: &Notify) {
    let Ok(runtime) = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
    else {
        return;
    };
    runtime.block_on(async move {
        let Ok(listener) = tokio::net::UnixListener::from_std(listener) else {
            return;
        };
        loop {
            tokio::select! {
                accepted = listener.accept() => {
                    let Ok((stream, _)) = accepted else {
                        return;
                    };
                    tokio::spawn(connection(serving.clone(), stream));
                }
                () = stop.notified() => return,
            }
        }
    });
}

async fn connection(serving: Serving, stream: tokio::net::UnixStream) {
    let left = Arc::clone(&serving.seen.left);
    let waiting = Arc::new(Mutex::new(None));
    let unanswered = Arc::clone(&waiting);
    let service = service_fn(move |request: Request<Incoming>| {
        let serving = serving.clone();
        let waiting = Arc::clone(&waiting);
        async move {
            *waiting.lock().unwrap_or_else(PoisonError::into_inner) =
                Some(request.uri().path().to_owned());
            let response = answer(&serving, request).await;
            *waiting.lock().unwrap_or_else(PoisonError::into_inner) = None;
            response.ok_or_else(|| io::Error::other("closed"))
        }
    });
    let _ignored = hyper::server::conn::http1::Builder::new()
        .serve_connection(TokioIo::new(stream), service)
        .await;
    let gone = unanswered
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .take();
    if let Some(path) = gone {
        left.lock()
            .unwrap_or_else(PoisonError::into_inner)
            .push(path);
    }
}

async fn answer(
    serving: &Serving,
    request: Request<Incoming>,
) -> Option<Response<BoxBody<Bytes, Infallible>>> {
    let method = request.method().as_str().to_owned();
    let path = request.uri().path().to_owned();
    let query = request.uri().query().map(str::to_owned);
    let body = match request.into_body().collect().await {
        Ok(collected) => String::from_utf8_lossy(&collected.to_bytes()).into_owned(),
        Err(_) => String::new(),
    };
    let call = serving.seen.record(Call {
        method,
        path,
        query,
        body,
        home: serving.home.clone(),
        nth: 0,
    });
    let reply = if call.path == Verb::Hello.path() {
        (serving.greeting)(call.nth).unwrap_or_else(|| Reply::json(200, serving.hello.clone()))
    } else {
        (serving.script)(&call)
    };
    tokio::time::sleep(reply.delay).await;
    let body = match reply.content {
        Content::Text(text) => Full::new(Bytes::from(text)).boxed(),
        Content::Chunks(chunks) => Chunks(chunks.into_iter().map(Bytes::from).collect()).boxed(),
        Content::Hold => std::future::pending().await,
        Content::Close => return None,
    };
    let mut response = Response::new(body);
    *response.status_mut() = hyper::StatusCode::from_u16(reply.status)
        .unwrap_or(hyper::StatusCode::INTERNAL_SERVER_ERROR);
    response.headers_mut().insert(
        hyper::header::CONTENT_TYPE,
        hyper::header::HeaderValue::from_static("application/json"),
    );
    Some(response)
}

struct Chunks(VecDeque<Bytes>);

impl Body for Chunks {
    type Data = Bytes;
    type Error = Infallible;

    fn poll_frame(
        mut self: Pin<&mut Self>,
        _context: &mut Context<'_>,
    ) -> Poll<Option<Result<Frame<Bytes>, Infallible>>> {
        Poll::Ready(self.0.pop_front().map(|chunk| Ok(Frame::data(chunk))))
    }
}
