use std::collections::BTreeMap;
use std::io::{self, Read, Write};
use std::net::{IpAddr, Ipv4Addr, Shutdown, SocketAddr, SocketAddrV4, TcpStream, ToSocketAddrs};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::thread::{self, JoinHandle};
use std::time::Duration;

use team_fetch::address::is_public;
use team_fetch::failure::Failure;
use team_fetch::link::Host;

use crate::hosts::Reach;

const DIAL_LIMIT: Duration = Duration::from_secs(10);
const CHUNK: usize = 64 * 1024;
const MOST_RECORDED: usize = 1000;

pub trait Resolver: Send + Sync {
    fn resolve(&self, host: &Host) -> io::Result<Vec<Ipv4Addr>>;
}

pub trait Dialer: Send + Sync {
    fn dial(&self, address: SocketAddrV4) -> io::Result<TcpStream>;
}

struct SystemResolver;

impl Resolver for SystemResolver {
    fn resolve(&self, host: &Host) -> io::Result<Vec<Ipv4Addr>> {
        Ok((host.as_str(), 0)
            .to_socket_addrs()?
            .filter_map(|address| match address.ip() {
                IpAddr::V4(address) => Some(address),
                IpAddr::V6(_) => None,
            })
            .collect())
    }
}

struct SystemDialer;

impl Dialer for SystemDialer {
    fn dial(&self, address: SocketAddrV4) -> io::Result<TcpStream> {
        TcpStream::connect_timeout(&SocketAddr::V4(address), DIAL_LIMIT)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Limits {
    pub connections: usize,
    pub bytes: u64,
    pub head: usize,
}

impl Limits {
    pub const STAGE: Self = Self {
        connections: 64,
        bytes: 300 * 1024 * 1024,
        head: 8 * 1024,
    };
}

#[derive(Clone)]
pub struct WayOut {
    pub resolver: Arc<dyn Resolver>,
    pub dialer: Arc<dyn Dialer>,
    pub limits: Limits,
}

impl Default for WayOut {
    fn default() -> Self {
        Self {
            resolver: Arc::new(SystemResolver),
            dialer: Arc::new(SystemDialer),
            limits: Limits::STAGE,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Reason {
    PrivateAddress,
    OutsideTheKind,
    Port,
    Method,
    TooManyConnections,
    NoAddress,
    NoConnection,
    UnreadableRequest,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Refusal {
    pub host: Option<Host>,
    pub reason: Reason,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Traffic {
    pub hosts: Vec<Host>,
    pub refusals: Vec<Refusal>,
}

pub struct Proxy {
    shared: Arc<Shared>,
    socket: PathBuf,
    accepting: Option<JoinHandle<()>>,
}

impl Proxy {
    pub fn start(socket: &Path, reach: Reach, way_out: &WayOut) -> io::Result<Self> {
        let listener = UnixListener::bind(socket)?;
        let shared = Arc::new(Shared {
            reach,
            way_out: way_out.clone(),
            state: Mutex::default(),
        });
        let accepting = thread::Builder::new().spawn({
            let shared = Arc::clone(&shared);
            move || accept(&listener, &shared)
        })?;
        Ok(Self {
            shared,
            socket: socket.to_owned(),
            accepting: Some(accepting),
        })
    }

    #[must_use]
    pub fn traffic(&self) -> Traffic {
        self.shared.state().traffic.clone()
    }

    #[must_use]
    pub fn is_over_bytes(&self) -> bool {
        self.shared.state().bytes > self.shared.way_out.limits.bytes
    }
}

impl Drop for Proxy {
    fn drop(&mut self) {
        self.shared.state().close();
        if UnixStream::connect(&self.socket).is_ok()
            && let Some(accepting) = self.accepting.take()
        {
            let _ = accepting.join();
        }
    }
}

struct Shared {
    reach: Reach,
    way_out: WayOut,
    state: Mutex<State>,
}

impl Shared {
    fn state(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn may_pass(&self, count: usize) -> bool {
        let mut state = self.state();
        state.bytes = state
            .bytes
            .saturating_add(u64::try_from(count).unwrap_or(u64::MAX));
        let may_pass = state.bytes <= self.way_out.limits.bytes;
        if !may_pass {
            state.close();
        }
        may_pass && !state.is_closed
    }
}

#[derive(Default)]
struct State {
    traffic: Traffic,
    open: BTreeMap<u64, Tunnel>,
    next: u64,
    bytes: u64,
    is_closed: bool,
}

#[derive(Default)]
struct Tunnel {
    client: Option<UnixStream>,
    server: Option<TcpStream>,
}

impl State {
    fn reached(&mut self, host: Host) {
        let hosts = &mut self.traffic.hosts;
        if hosts.len() < MOST_RECORDED && !hosts.contains(&host) {
            hosts.push(host);
        }
    }

    fn refused(&mut self, refusal: Refusal) {
        let refusals = &mut self.traffic.refusals;
        let is_first_private = refusal.reason == Reason::PrivateAddress
            && !refusals
                .iter()
                .any(|one| one.reason == Reason::PrivateAddress);
        if is_first_private || (refusals.len() < MOST_RECORDED && !refusals.contains(&refusal)) {
            refusals.push(refusal);
        }
    }

    fn close(&mut self) {
        self.is_closed = true;
        for tunnel in self.open.values() {
            tunnel.end();
        }
    }
}

impl Tunnel {
    fn end(&self) {
        if let Some(client) = &self.client {
            let _ = client.shutdown(Shutdown::Both);
        }
        if let Some(server) = &self.server {
            let _ = server.shutdown(Shutdown::Both);
        }
    }
}

struct Slot {
    shared: Arc<Shared>,
    number: u64,
}

impl Slot {
    fn take(shared: &Arc<Shared>, client: &UnixStream) -> Option<Self> {
        let client = client.try_clone().ok()?;
        let mut state = shared.state();
        if state.open.len() >= shared.way_out.limits.connections {
            return None;
        }
        let number = state.next;
        state.next += 1;
        let tunnel = Tunnel {
            client: Some(client),
            server: None,
        };
        if state.is_closed {
            tunnel.end();
        }
        state.open.insert(number, tunnel);
        Some(Self {
            shared: Arc::clone(shared),
            number,
        })
    }

    fn hold(&self, server: &TcpStream) -> io::Result<()> {
        let server = server.try_clone()?;
        let mut state = self.shared.state();
        let is_closed = state.is_closed;
        if let Some(tunnel) = state.open.get_mut(&self.number) {
            tunnel.server = Some(server);
            if is_closed {
                tunnel.end();
            }
        }
        Ok(())
    }
}

impl Drop for Slot {
    fn drop(&mut self) {
        self.shared.state().open.remove(&self.number);
    }
}

fn accept(listener: &UnixListener, shared: &Arc<Shared>) {
    for client in listener.incoming() {
        if shared.state().is_closed {
            return;
        }
        let Ok(client) = client else { continue };
        match Slot::take(shared, &client) {
            Some(slot) => {
                let _ = thread::Builder::new().spawn(move || serve(client, &slot));
            }
            None => refuse(
                &client,
                shared,
                Refusal {
                    host: None,
                    reason: Reason::TooManyConnections,
                },
            ),
        }
    }
}

fn serve(mut client: UnixStream, slot: &Slot) {
    let shared = &slot.shared;
    match admit(&mut client, shared) {
        Ok((host, server, early)) => {
            shared.state().reached(host);
            let _ = slot
                .hold(&server)
                .and_then(|()| tunnel(&client, &server, &early, shared));
        }
        Err(refusal) => refuse(&client, shared, refusal),
    }
}

fn refuse(mut client: &UnixStream, shared: &Shared, refusal: Refusal) {
    let status = status(refusal.reason);
    shared.state().refused(refusal);
    let _ = write!(
        client,
        "HTTP/1.1 {status}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
    );
}

fn status(reason: Reason) -> &'static str {
    match reason {
        Reason::UnreadableRequest => "400 Bad Request",
        Reason::PrivateAddress | Reason::OutsideTheKind | Reason::Port => "403 Forbidden",
        Reason::Method => "405 Method Not Allowed",
        Reason::TooManyConnections => "503 Service Unavailable",
        Reason::NoAddress | Reason::NoConnection => "502 Bad Gateway",
    }
}

fn admit(client: &mut UnixStream, shared: &Shared) -> Result<(Host, TcpStream, Vec<u8>), Refusal> {
    let nameless = |reason| Refusal { host: None, reason };
    let (head, early) = read_head(client, shared.way_out.limits.head)
        .ok_or_else(|| nameless(Reason::UnreadableRequest))?;
    let (host, port) = target(&head).map_err(|refusal| within(shared.reach, refusal))?;
    let refused = |reason| Refusal {
        host: Some(host.clone()),
        reason,
    };
    if !matches!(port, 80 | 443) {
        return Err(refused(Reason::Port));
    }
    if !shared.reach.allows(&host) {
        return Err(refused(Reason::OutsideTheKind));
    }
    let addresses = shared.way_out.resolver.resolve(&host).unwrap_or_default();
    if addresses.is_empty() {
        return Err(refused(Reason::NoAddress));
    }
    if !addresses.iter().copied().all(is_public) {
        return Err(refused(Reason::PrivateAddress));
    }
    let server = addresses
        .into_iter()
        .take_while(|_| !shared.state().is_closed)
        .find_map(|address| {
            let address = SocketAddrV4::new(address, port);
            shared.way_out.dialer.dial(address).ok()
        })
        .ok_or_else(|| refused(Reason::NoConnection))?;
    Ok((host, server, early))
}

fn within(reach: Reach, refusal: Refusal) -> Refusal {
    let is_outside = refusal.reason == Reason::PrivateAddress
        && refusal
            .host
            .as_ref()
            .is_some_and(|host| !is_address(host) && !reach.allows(host));
    if is_outside {
        Refusal {
            reason: Reason::OutsideTheKind,
            ..refusal
        }
    } else {
        refusal
    }
}

fn is_address(host: &Host) -> bool {
    host.as_str().starts_with('[') || host.as_str().parse::<Ipv4Addr>().is_ok()
}

fn target(head: &str) -> Result<(Host, u16), Refusal> {
    let refused = |host, reason| Refusal { host, reason };
    let unreadable = || refused(None, Reason::UnreadableRequest);
    let line = head.split("\r\n").next().unwrap_or_default();
    let [method, target, version] = line.split(' ').collect::<Vec<_>>()[..] else {
        return Err(unreadable());
    };
    if method != "CONNECT" {
        return Err(refused(None, Reason::Method));
    }
    if !version.starts_with("HTTP/1.") {
        return Err(unreadable());
    }
    let (host, port) = target.rsplit_once(':').ok_or_else(unreadable)?;
    let port = Some(port)
        .filter(|port| port.bytes().all(|byte| byte.is_ascii_digit()))
        .and_then(|port| port.parse().ok())
        .ok_or_else(unreadable)?;
    match Host::parse(host) {
        Ok(host) => Ok((host, port)),
        Err(Failure::PrivateAddress { host }) => Err(refused(Some(host), Reason::PrivateAddress)),
        Err(_) => Err(unreadable()),
    }
}

fn read_head(client: &mut UnixStream, most: usize) -> Option<(String, Vec<u8>)> {
    const END: &[u8] = b"\r\n\r\n";
    let mut read = Vec::new();
    let mut chunk = [0; 1024];
    loop {
        if let Some(at) = read.windows(END.len()).position(|window| window == END) {
            let early = read.split_off(at + END.len());
            if read.len() > most {
                return None;
            }
            return Some((String::from_utf8(read).ok()?, early));
        }
        if read.len() >= most {
            return None;
        }
        match client.read(&mut chunk) {
            Ok(0) | Err(_) => return None,
            Ok(count) => read.extend(chunk.iter().take(count)),
        }
    }
}

fn tunnel(
    client: &UnixStream,
    server: &TcpStream,
    early: &[u8],
    shared: &Shared,
) -> io::Result<()> {
    let mut to_client = client;
    to_client.write_all(b"HTTP/1.1 200 Connection established\r\n\r\n")?;
    thread::scope(|scope| {
        thread::Builder::new().spawn_scoped(scope, || {
            carry(early.chain(client), server, shared);
            let _ = server.shutdown(Shutdown::Write);
        })?;
        carry(server, client, shared);
        let _ = client.shutdown(Shutdown::Write);
        Ok(())
    })
}

fn carry(mut from: impl Read, mut to: impl Write, shared: &Shared) {
    let mut chunk = vec![0; CHUNK];
    while let Ok(count) = from.read(&mut chunk) {
        if count == 0
            || !shared.may_pass(count)
            || chunk
                .get(..count)
                .is_none_or(|read| to.write_all(read).is_err())
        {
            return;
        }
    }
}
