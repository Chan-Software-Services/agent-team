use std::fs;
use std::io::{ErrorKind, Read, Write};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::thread;
use std::time::Duration;

use serde_json::{Value, json};
use team_api::wire::{canonical_home, socket_path};

struct Raised<'a>(&'a AtomicBool);

impl Drop for Raised<'_> {
    fn drop(&mut self) {
        self.0.store(true, Ordering::SeqCst);
    }
}

pub fn hello(home: &Path, pid: u32) -> Value {
    json!({
        "api": 1,
        "team_home": canonical_home(home).expect("the home"),
        "machine": "home-pc",
        "pid": pid,
        "started_at": "2026-12-01T00:00:00Z",
        "version": "0.1.0"
    })
}

fn answer(mut asked: UnixStream, hello: &Value) {
    asked.set_nonblocking(false).expect("a blocking stream");
    let mut request = Vec::new();
    let mut part = [0_u8; 512];
    while !request.ends_with(b"\r\n\r\n") {
        match asked.read(&mut part) {
            Ok(read) if read > 0 => request.extend_from_slice(&part[..read]),
            Ok(_) | Err(_) => return,
        }
    }
    let hello = hello.to_string();
    let _ignored = write!(
        asked,
        "HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{hello}",
        hello.len()
    );
}

pub fn while_answering<T>(
    runtime_dir: &Path,
    home: &Path,
    after: Duration,
    hello: impl Fn() -> Value + Sync,
    body: impl FnOnce() -> T,
) -> T {
    fs::create_dir_all(runtime_dir).expect("the runtime directory");
    let path = socket_path(runtime_dir, home).expect("the socket path");
    let _ignored = fs::remove_file(&path);
    let over = AtomicBool::new(false);
    thread::scope(|scope| {
        scope.spawn(|| {
            thread::sleep(after);
            let listener = UnixListener::bind(&path).expect("the socket");
            listener
                .set_nonblocking(true)
                .expect("a listener that polls");
            while !over.load(Ordering::SeqCst) {
                match listener.accept() {
                    Ok((asked, _)) => answer(asked, &hello()),
                    Err(error) if error.kind() == ErrorKind::WouldBlock => {
                        thread::sleep(Duration::from_millis(5));
                    }
                    Err(error) => panic!("the socket: {error}"),
                }
            }
        });
        let _raised = Raised(&over);
        body()
    })
}
