use std::ffi::OsString;
use std::io;
use std::net::{Ipv4Addr, Shutdown, SocketAddrV4, TcpListener, TcpStream};
use std::os::unix::net::UnixStream;
use std::os::unix::process::ExitStatusExt;
use std::path::Path;
use std::process::{Command, ExitStatus};
use std::thread;

use rustix::process::{Resource, Rlimit, getrlimit, setrlimit};

pub const PROXY: &str = "http://127.0.0.1:3128";
pub(crate) const SOCKET: &str = "/inside/way-out";

const WAY_OUT: &str = "--way-out";
const LISTEN: SocketAddrV4 = SocketAddrV4::new(Ipv4Addr::LOCALHOST, 3128);
const MOST: [(Resource, u64); 3] = [
    (Resource::Core, 0),
    (Resource::Fsize, 512 * 1024 * 1024),
    (Resource::Data, 4 * 1024 * 1024 * 1024),
];
const NOT_STARTED: i32 = 127;
const SIGNALLED: i32 = 128;

pub(crate) fn arguments(has_network: bool, program: &Path, args: &[OsString]) -> Vec<OsString> {
    has_network
        .then(|| WAY_OUT.into())
        .into_iter()
        .chain([program.into()])
        .chain(args.iter().cloned())
        .collect()
}

pub(crate) fn code(status: ExitStatus) -> i32 {
    status
        .code()
        .unwrap_or_else(|| SIGNALLED + status.signal().unwrap_or_default())
}

pub fn run(args: impl IntoIterator<Item = OsString>) -> i32 {
    match started(args.into_iter().collect()) {
        Ok(status) => code(status),
        Err(error) => {
            eprintln!("fetch-inside: {error}");
            NOT_STARTED
        }
    }
}

fn started(mut args: Vec<OsString>) -> io::Result<ExitStatus> {
    if args.first().is_some_and(|first| first == WAY_OUT) {
        args.remove(0);
        let listener = TcpListener::bind(LISTEN)?;
        thread::Builder::new().spawn(move || relay(&listener))?;
    }
    let [program, args @ ..] = &args[..] else {
        return Err(io::Error::other("no program was named"));
    };
    for (resource, most) in MOST {
        bound(resource, most)?;
    }
    Command::new(program).args(args).status()
}

fn bound(resource: Resource, most: u64) -> io::Result<()> {
    let most = getrlimit(resource)
        .maximum
        .map_or(most, |maximum| maximum.min(most));
    setrlimit(
        resource,
        Rlimit {
            current: Some(most),
            maximum: Some(most),
        },
    )?;
    Ok(())
}

fn relay(listener: &TcpListener) {
    for tool in listener.incoming().flatten() {
        let _ = thread::Builder::new().spawn(move || pass(&tool));
    }
}

fn pass(tool: &TcpStream) -> io::Result<()> {
    let proxy = UnixStream::connect(SOCKET)?;
    thread::scope(|scope| {
        thread::Builder::new().spawn_scoped(scope, || {
            let _ = io::copy(&mut &*tool, &mut &proxy);
            let _ = proxy.shutdown(Shutdown::Write);
        })?;
        let _ = io::copy(&mut &proxy, &mut &*tool);
        let _ = tool.shutdown(Shutdown::Write);
        Ok(())
    })
}
