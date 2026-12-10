#![cfg(test)]

use std::collections::VecDeque;
use std::io::{self, Read, Write};
use std::net::{Ipv4Addr, SocketAddrV4, TcpListener, TcpStream};
use std::os::unix::net::UnixStream;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use fetch_sites::hosts::Reach;
use fetch_sites::proxy::{Dialer, Limits, Proxy, Reason, Resolver, WayOut};
use team_fetch::link::{Host, Kind};
use tempfile::TempDir;

const PUBLIC: Ipv4Addr = Ipv4Addr::new(93, 184, 215, 14);
const OPEN: &str = "HTTP/1.1 200 Connection established\r\n\r\n";
const PATIENCE: Duration = Duration::from_secs(10);

#[derive(Default)]
struct Answers {
    left: Mutex<VecDeque<Vec<Ipv4Addr>>>,
    asked: Mutex<Vec<String>>,
}

impl Resolver for Answers {
    fn resolve(&self, host: &Host) -> io::Result<Vec<Ipv4Addr>> {
        self.asked.lock().unwrap().push(host.to_string());
        let mut left = self.left.lock().unwrap();
        Ok(match left.len() {
            0 => Vec::new(),
            1 => left[0].clone(),
            _ => left.pop_front().unwrap(),
        })
    }
}

struct ToServer {
    server: SocketAddrV4,
    dialed: Mutex<Vec<SocketAddrV4>>,
}

impl Dialer for ToServer {
    fn dial(&self, address: SocketAddrV4) -> io::Result<TcpStream> {
        self.dialed.lock().unwrap().push(address);
        TcpStream::connect(self.server)
    }
}

struct Desk {
    _directory: TempDir,
    socket: PathBuf,
    proxy: Proxy,
    answers: Arc<Answers>,
    dialer: Arc<ToServer>,
}

impl Desk {
    fn open(reach: Reach, answers: &[&[Ipv4Addr]]) -> Self {
        Self::limited(reach, answers, Limits::STAGE)
    }

    fn limited(reach: Reach, answers: &[&[Ipv4Addr]], limits: Limits) -> Self {
        let directory = tempfile::tempdir().unwrap();
        let socket = directory.path().join("proxy");
        let answers = Arc::new(Answers {
            left: Mutex::new(answers.iter().map(|one| one.to_vec()).collect()),
            asked: Mutex::default(),
        });
        let dialer = Arc::new(ToServer {
            server: echo_server(),
            dialed: Mutex::default(),
        });
        let way_out = WayOut {
            resolver: answers.clone(),
            dialer: dialer.clone(),
            limits,
        };
        let proxy = Proxy::start(&socket, reach, &way_out).unwrap();
        Self {
            _directory: directory,
            socket,
            proxy,
            answers,
            dialer,
        }
    }

    fn connect(&self) -> UnixStream {
        let stream = UnixStream::connect(&self.socket).unwrap();
        let _ = stream.set_read_timeout(Some(PATIENCE));
        stream
    }

    fn ask(&self, request: &str) -> String {
        let mut stream = self.connect();
        let _ = stream.write_all(request.as_bytes());
        head(&mut stream)
    }

    fn refusals(&self) -> Vec<(Option<String>, Reason)> {
        self.proxy
            .traffic()
            .refusals
            .into_iter()
            .map(|refusal| (refusal.host.map(|host| host.to_string()), refusal.reason))
            .collect()
    }

    fn dialed(&self) -> Vec<SocketAddrV4> {
        self.dialer.dialed.lock().unwrap().clone()
    }
}

fn echo_server() -> SocketAddrV4 {
    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).unwrap();
    let port = listener.local_addr().unwrap().port();
    thread::spawn(move || {
        for stream in listener.incoming() {
            let mut stream = stream.unwrap();
            thread::spawn(move || {
                let mut copy = stream.try_clone().unwrap();
                let _ = io::copy(&mut copy, &mut stream);
                let _ = stream.shutdown(std::net::Shutdown::Write);
            });
        }
    });
    SocketAddrV4::new(Ipv4Addr::LOCALHOST, port)
}

fn head(stream: &mut UnixStream) -> String {
    let mut head = Vec::new();
    let mut byte = [0];
    while !head.ends_with(b"\r\n\r\n") && stream.read(&mut byte).unwrap() == 1 {
        head.push(byte[0]);
    }
    String::from_utf8(head).unwrap()
}

fn connect_to(authority: &str) -> String {
    format!("CONNECT {authority} HTTP/1.1\r\nHost: {authority}\r\n\r\n")
}

#[test]
fn a_public_host_is_reached_through_the_address_the_proxy_resolved() {
    let desk = Desk::open(Reach::AnyPublicHost, &[&[PUBLIC]]);
    let mut stream = desk.connect();
    stream
        .write_all(connect_to("Example.org:443").as_bytes())
        .unwrap();
    assert_eq!(head(&mut stream), OPEN);
    stream.write_all(b"hello").unwrap();
    stream.shutdown(std::net::Shutdown::Write).unwrap();
    let mut answer = String::new();
    stream.read_to_string(&mut answer).unwrap();

    assert_eq!(answer, "hello");
    assert_eq!(desk.dialed(), [SocketAddrV4::new(PUBLIC, 443)]);
    let traffic = desk.proxy.traffic();
    assert_eq!(traffic.hosts, [Host::parse("example.org").unwrap()]);
    assert_eq!(traffic.refusals, []);
}

fn assert_refused(desk: &Desk, request: &str, status: &str, host: Option<&str>, reason: Reason) {
    let answer = desk.ask(request);
    assert!(
        answer.starts_with(&format!("HTTP/1.1 {status}")),
        "{request:?} got {answer:?}"
    );
    assert_eq!(
        desk.refusals(),
        [(host.map(str::to_owned), reason)],
        "{request:?}"
    );
    assert_eq!(desk.dialed(), [], "{request:?} dialed");
}

#[test]
fn a_name_with_a_private_address_is_refused_whatever_else_it_answers() {
    for addresses in [
        &[Ipv4Addr::new(192, 168, 1, 1)][..],
        &[Ipv4Addr::LOCALHOST],
        &[PUBLIC, Ipv4Addr::new(10, 0, 0, 7)],
        &[Ipv4Addr::new(169, 254, 169, 254), PUBLIC],
    ] {
        let desk = Desk::open(Reach::AnyPublicHost, &[addresses]);
        assert_refused(
            &desk,
            &connect_to("example.org:443"),
            "403",
            Some("example.org"),
            Reason::PrivateAddress,
        );
    }
}

#[test]
fn a_private_address_named_outright_is_refused_unresolved() {
    for (authority, host) in [
        ("192.168.1.1:80", "192.168.1.1"),
        ("0x7f.1:80", "127.0.0.1"),
        ("[::1]:443", "[::1]"),
        ("localhost:80", "localhost"),
        ("nas.lan:443", "nas.lan"),
    ] {
        let desk = Desk::open(Reach::AnyPublicHost, &[&[PUBLIC]]);
        assert_refused(
            &desk,
            &connect_to(authority),
            "403",
            Some(host),
            Reason::PrivateAddress,
        );
        assert!(desk.answers.asked.lock().unwrap().is_empty());
    }
}

#[test]
fn a_host_outside_the_kinds_list_is_refused_unresolved() {
    let desk = Desk::open(Reach::of(Kind::Reel), &[&[PUBLIC]]);
    assert_refused(
        &desk,
        &connect_to("example.org:443"),
        "403",
        Some("example.org"),
        Reason::OutsideTheKind,
    );
    assert!(desk.answers.asked.lock().unwrap().is_empty());
    assert_eq!(desk.ask(&connect_to("www.instagram.com:443")), OPEN);
}

#[test]
fn a_private_name_outside_the_kinds_list_is_outside_the_kind_and_an_address_stays_private() {
    for (host, reason) in [
        ("any.words.it.likes.local", Reason::OutsideTheKind),
        ("localhost", Reason::OutsideTheKind),
        ("192.168.1.1", Reason::PrivateAddress),
        ("[::1]", Reason::PrivateAddress),
    ] {
        let desk = Desk::open(Reach::of(Kind::Reel), &[&[PUBLIC]]);
        let request = connect_to(&format!("{host}:443"));
        assert_refused(&desk, &request, "403", Some(host), reason);
        assert!(desk.answers.asked.lock().unwrap().is_empty());
    }
}

#[test]
fn a_port_but_80_and_443_is_refused() {
    for port in ["22", "8080", "0"] {
        let desk = Desk::open(Reach::AnyPublicHost, &[&[PUBLIC]]);
        assert_refused(
            &desk,
            &connect_to(&format!("example.org:{port}")),
            "403",
            Some("example.org"),
            Reason::Port,
        );
        assert_eq!(desk.ask(&connect_to("example.org:80")), OPEN);
    }
}

#[test]
fn any_method_but_connect_is_refused() {
    for request in [
        "GET http://example.org/ HTTP/1.1\r\nHost: example.org\r\n\r\n",
        "POST http://example.org:443 HTTP/1.1\r\n\r\n",
        "connect example.org:443 HTTP/1.1\r\n\r\n",
    ] {
        let desk = Desk::open(Reach::AnyPublicHost, &[&[PUBLIC]]);
        assert_refused(&desk, request, "405", None, Reason::Method);
    }
}

#[test]
fn a_request_the_proxy_cannot_read_is_refused() {
    for request in [
        "\r\n\r\n",
        "CONNECT example.org HTTP/1.1\r\n\r\n",
        "CONNECT example.org:+443 HTTP/1.1\r\n\r\n",
        "CONNECT example.org:443\r\n\r\n",
        "CONNECT example.org:443 HTTP/1.1 more\r\n\r\n",
        "CONNECT user@example.org:443 HTTP/1.1\r\n\r\n",
        "CONNECT exa/mple.org:443 HTTP/1.1\r\n\r\n",
    ] {
        let desk = Desk::open(Reach::AnyPublicHost, &[&[PUBLIC]]);
        assert_refused(&desk, request, "400", None, Reason::UnreadableRequest);
    }
}

#[test]
fn a_requests_head_holds_8_kib_at_most() {
    let desk = Desk::open(Reach::AnyPublicHost, &[&[PUBLIC]]);
    let filled = |length: usize| {
        let start = "CONNECT example.org:443 HTTP/1.1\r\nX: ";
        format!("{start}{}\r\n\r\n", "x".repeat(length - start.len() - 4))
    };
    assert_refused(
        &desk,
        &filled(8 * 1024 + 1),
        "400",
        None,
        Reason::UnreadableRequest,
    );
    assert_eq!(desk.ask(&filled(8 * 1024)), OPEN);
}

#[test]
fn the_proxy_connects_to_the_address_it_checked_when_a_second_answer_differs() {
    let desk = Desk::open(
        Reach::AnyPublicHost,
        &[&[PUBLIC], &[Ipv4Addr::new(192, 168, 1, 1)]],
    );
    assert_eq!(desk.ask(&connect_to("example.org:443")), OPEN);
    assert_eq!(desk.dialed(), [SocketAddrV4::new(PUBLIC, 443)]);
    assert_eq!(desk.answers.asked.lock().unwrap().len(), 1);
}

#[test]
fn a_name_with_no_ipv4_address_is_refused() {
    let desk = Desk::open(Reach::AnyPublicHost, &[]);
    assert_refused(
        &desk,
        &connect_to("example.org:443"),
        "502",
        Some("example.org"),
        Reason::NoAddress,
    );
}

fn open_tunnel(desk: &Desk) -> UnixStream {
    let mut stream = desk.connect();
    stream
        .write_all(connect_to("example.org:443").as_bytes())
        .unwrap();
    assert_eq!(head(&mut stream), OPEN);
    stream
}

fn wait_until(what: &str, is_so: impl Fn() -> bool) {
    let start = Instant::now();
    while !is_so() {
        assert!(start.elapsed() < PATIENCE, "never {what}");
        thread::sleep(Duration::from_millis(5));
    }
}

#[test]
fn the_byte_limit_counts_both_ways_over_every_tunnel_and_ends_them_all() {
    let desk = Desk::limited(
        Reach::AnyPublicHost,
        &[&[PUBLIC]],
        Limits {
            bytes: 4000,
            ..Limits::STAGE
        },
    );
    let mut first = open_tunnel(&desk);
    let mut second = open_tunnel(&desk);
    let mut back = [0; 1000];
    for stream in [&mut first, &mut second] {
        stream.write_all(&[7; 1000]).unwrap();
        stream.read_exact(&mut back).unwrap();
    }
    assert!(!desk.proxy.is_over_bytes());

    first.write_all(&[7]).unwrap();
    wait_until("over its bytes", || desk.proxy.is_over_bytes());
    for stream in [&mut first, &mut second] {
        assert_eq!(stream.read(&mut back).unwrap_or(0), 0);
    }
    let mut late = desk.connect();
    let _ = late.write_all(connect_to("example.org:443").as_bytes());
    assert_eq!(late.read(&mut back).unwrap_or(0), 0);
}

#[test]
fn the_bytes_sent_along_with_the_request_arrive_and_count() {
    let desk = Desk::limited(
        Reach::AnyPublicHost,
        &[&[PUBLIC]],
        Limits {
            bytes: 10,
            ..Limits::STAGE
        },
    );
    let mut stream = desk.connect();
    let request = format!("{}hello", connect_to("example.org:443"));
    stream.write_all(request.as_bytes()).unwrap();
    assert_eq!(head(&mut stream), OPEN);
    let mut back = [0; 5];
    stream.read_exact(&mut back).unwrap();
    assert_eq!(&back, b"hello");
    assert!(!desk.proxy.is_over_bytes());
    stream.write_all(b"!").unwrap();
    wait_until("over its bytes", || desk.proxy.is_over_bytes());
}

#[test]
fn a_stage_holds_64_connections_at_most() {
    let desk = Desk::open(Reach::AnyPublicHost, &[&[PUBLIC]]);
    let mut open = (0..64).map(|_| open_tunnel(&desk)).collect::<Vec<_>>();
    let mut one_more = desk.connect();
    assert!(head(&mut one_more).starts_with("HTTP/1.1 503"));
    assert_eq!(desk.refusals(), [(None, Reason::TooManyConnections)]);
    assert_eq!(desk.dialed().len(), 64);

    open.pop();
    wait_until("a connection free", || {
        desk.ask(&connect_to("example.org:443")) == OPEN
    });
}

#[test]
fn the_record_names_each_host_once_and_never_grows_without_end() {
    let desk = Desk::open(Reach::of(Kind::Repository), &[&[PUBLIC]]);
    for _ in 0..2 {
        assert_eq!(desk.ask(&connect_to("api.github.com:443")), OPEN);
        desk.ask(&connect_to("example.org:443"));
    }
    let outside = (Some("example.org".to_owned()), Reason::OutsideTheKind);
    assert_eq!(desk.proxy.traffic().hosts.len(), 1);
    assert_eq!(desk.refusals(), [outside]);

    for number in 0..1100 {
        desk.ask(&connect_to(&format!("n{number}.example.org:443")));
    }
    assert_eq!(desk.refusals().len(), 1000);
    desk.ask(&connect_to("192.168.1.1:443"));
    let private = (Some("192.168.1.1".to_owned()), Reason::PrivateAddress);
    assert!(desk.refusals().contains(&private));
}

#[test]
fn every_tunnel_ends_with_the_proxy() {
    let desk = Desk::open(Reach::AnyPublicHost, &[&[PUBLIC]]);
    let mut stream = open_tunnel(&desk);
    let socket = desk.socket.clone();
    drop(desk.proxy);
    assert_eq!(stream.read(&mut [0; 1]).unwrap_or(0), 0);
    assert!(UnixStream::connect(&socket).is_err());
}

#[test]
fn a_host_resolved_after_the_proxys_end_is_not_dialed() {
    let desk = Desk::open(Reach::AnyPublicHost, &[&[PUBLIC]]);
    let mut stream = desk.connect();
    let unanswered = desk.answers.left.lock().unwrap();
    stream
        .write_all(connect_to("example.org:443").as_bytes())
        .unwrap();
    wait_until("asked for the host", || {
        !desk.answers.asked.lock().unwrap().is_empty()
    });
    drop(desk.proxy);
    drop(unanswered);
    wait_until("done with the request", || {
        Arc::strong_count(&desk.dialer) == 1
    });
    assert_eq!(*desk.dialer.dialed.lock().unwrap(), []);
}
