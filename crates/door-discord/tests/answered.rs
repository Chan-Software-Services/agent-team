#![cfg(test)]
#![cfg(unix)]

use std::fs;
use std::io::{self, BufRead, BufReader, Read, Write};
use std::os::unix::net::UnixListener;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::Duration;

use door_discord::config::{Channels, Discord};
use door_discord::discord::Api;
use door_discord::jobs::Door;
use door_discord::serve::{self, Stream};
use team_api::wire::{API_VERSION, Hello, canonical_home, http_status, socket_path};
use team_model::error::Class;

const IDLE: Duration = Duration::from_secs(3);

fn hello(home: &Path) -> String {
    serde_json::to_string(&Hello {
        api: API_VERSION,
        team_home: canonical_home(home).expect("the home"),
        machine: "test-pc".to_owned(),
        pid: 7,
        started_at: "2026-12-12T10:00:00Z".to_owned(),
        version: "0.1.0".to_owned(),
    })
    .expect("a hello")
}

struct Teamd {
    _root: tempfile::TempDir,
    stream: Stream,
    asked: Arc<Mutex<Vec<String>>>,
    streams: Arc<AtomicUsize>,
}

fn teamd_answering_the_stream_with(class: Class, reason: &str, message: &str) -> Teamd {
    let root = tempfile::tempdir().expect("a temporary directory");
    let runtime = root.path().join("run");
    let home = root.path().join("records");
    fs::create_dir_all(&runtime).expect("the runtime directory");
    fs::create_dir_all(&home).expect("the team home");
    let token_file = root.path().join("discord.token");
    fs::write(&token_file, "a-token\n").expect("the token");
    let socket = socket_path(&runtime, &home).expect("a socket path");
    let listener = UnixListener::bind(&socket).expect("bind");
    let hello = hello(&home);
    let error = serde_json::json!({
        "error": {"class": format!("{class:?}").to_lowercase(), "reason": reason, "message": message}
    })
    .to_string();
    let status = http_status(class);
    let asked = Arc::new(Mutex::new(Vec::new()));
    let streams = Arc::new(AtomicUsize::new(0));
    {
        let asked = Arc::clone(&asked);
        let streams = Arc::clone(&streams);
        thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { return };
                let mut reader = BufReader::new(stream.try_clone().expect("clone"));
                let mut request = String::new();
                reader.read_line(&mut request).expect("request line");
                let path = request.split(' ').nth(1).unwrap_or_default().to_owned();
                let mut header = String::new();
                let mut length = 0;
                while reader.read_line(&mut header).expect("header") > 2 {
                    if let Some(value) = header.to_ascii_lowercase().strip_prefix("content-length:")
                    {
                        length = value.trim().parse().unwrap_or(0);
                    }
                    header.clear();
                }
                let mut body = vec![0; length];
                reader.read_exact(&mut body).expect("body");
                asked.lock().expect("asked").push(path.clone());
                let (code, body) = if path == "/v1/hello" {
                    (200, hello.clone())
                } else {
                    streams.fetch_add(1, Ordering::SeqCst);
                    (status, error.clone())
                };
                let _ignored = write!(
                    stream,
                    "HTTP/1.1 {code} X\r\ncontent-type: application/json\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{body}",
                    body.len()
                );
            }
        });
    }
    Teamd {
        stream: Stream {
            runtime_dir: runtime,
            team_home: home,
            token_file,
        },
        _root: root,
        asked,
        streams,
    }
}

fn door_in(root: &Path) -> Door {
    let dir: PathBuf = root.join("discord");
    fs::create_dir_all(&dir).expect("the Discord directory");
    fs::write(dir.join(".env"), "DISCORD_BOT_TOKEN=unused\n").expect("the .env");
    fs::write(dir.join("access.json"), r#"{"allowFrom": []}"#).expect("the access file");
    Door::new(
        Api::new("http://127.0.0.1:9".to_owned(), door_discord::discord::CALL).expect("the client"),
        Channels::parse("coordinator=1003\n"),
        Discord::new(dir),
        root.join("staged"),
    )
}

#[derive(Clone, Default)]
struct Log(Arc<Mutex<Vec<u8>>>);

impl Write for Log {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        self.0.lock().expect("the log").extend_from_slice(bytes);
        Ok(bytes.len())
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

#[test]
fn an_answered_error_of_any_class_and_id_on_the_stream_is_tried_again_until_the_idle_exit() {
    let doors: Vec<_> = Class::ALL
        .iter()
        .map(|class| {
            let class = *class;
            thread::spawn(move || {
                let teamd = teamd_answering_the_stream_with(
                    class,
                    "a_reason_a_newer_teamd_made",
                    "a newer teamd's words",
                );
                let door = door_in(teamd._root.path());

                let log = Log::default();
                let writer = log.clone();
                let subscriber = tracing_subscriber::fmt()
                    .with_ansi(false)
                    .with_writer(move || writer.clone())
                    .finish();

                tracing::subscriber::with_default(subscriber, || {
                    serve::serve(&door, &teamd.stream, Some(IDLE))
                });

                let logged = String::from_utf8_lossy(&log.0.lock().expect("the log")).into_owned();
                assert!(
                    logged.lines().any(|line| line
                        .split_once("cannot connect to teamd's stream: ")
                        .is_some_and(|(_, reason)| reason == "a newer teamd's words")),
                    "{class:?}: {logged}"
                );
                assert!(
                    teamd.streams.load(Ordering::SeqCst) >= 2,
                    "{class:?}: {:?}",
                    teamd.asked.lock().expect("asked")
                );
            })
        })
        .collect();
    for door in doors {
        door.join().expect("a door that tried again");
    }
}
