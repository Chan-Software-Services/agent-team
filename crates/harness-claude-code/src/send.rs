use std::io::{self, Write};
use std::net::Shutdown;
use std::os::fd::OwnedFd;
use std::os::unix::net::UnixStream;
use std::path::PathBuf;
use std::time::{Duration, Instant};

use rustix::net::sockopt::{Timeout, set_socket_timeout};
use rustix::net::{AddressFamily, SocketAddrUnix, SocketType};
use serde_json::json;
use team_model::error::{Error, HarnessReason};
use team_platform::Platform;

use crate::verbs::Places;

const LONGEST_SOCKET: usize = 103;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Located {
    pub path: PathBuf,
    pub fallback: Option<String>,
}

#[must_use]
pub fn locate(platform: &dyn Platform, places: &Places, pid: u32, left: Duration) -> Located {
    let name = format!("{pid}.sock");
    let fallback = match platform.bound_sockets(pid, left) {
        Ok(bound) => {
            if let Some(path) = bound
                .iter()
                .find(|path| path.file_name().is_some_and(|file| *file == *name))
            {
                return Located {
                    path: path.clone(),
                    fallback: None,
                };
            }
            let named = if bound.is_empty() {
                "none".to_owned()
            } else {
                bound
                    .iter()
                    .map(|path| path.display().to_string())
                    .collect::<Vec<_>>()
                    .join(", ")
            };
            format!("process {pid} has bound no socket named {name} (it has bound: {named})")
        }
        Err(error) => error.to_string(),
    };
    let path = socket(places, pid);
    Located {
        fallback: Some(format!(
            "{fallback}, so this is where teamd's own directories put it"
        )),
        path,
    }
}

#[must_use]
pub fn socket(places: &Places, pid: u32) -> PathBuf {
    let name = format!("{pid}.sock");
    let preferred = places.sockets.join(&name);
    if preferred.as_os_str().len() <= LONGEST_SOCKET {
        preferred
    } else {
        places.fallback_sockets.join(name)
    }
}

#[must_use]
pub fn line(text: &str) -> String {
    let message = json!({"type": "user", "message": {"role": "user", "content": text}});
    format!("{message}\n")
}

#[cfg(not(target_vendor = "apple"))]
fn unconnected() -> rustix::io::Result<OwnedFd> {
    rustix::net::socket_with(
        AddressFamily::UNIX,
        SocketType::STREAM,
        rustix::net::SocketFlags::CLOEXEC,
        None,
    )
}

#[cfg(target_vendor = "apple")]
fn unconnected() -> rustix::io::Result<OwnedFd> {
    let socket = rustix::net::socket(AddressFamily::UNIX, SocketType::STREAM, None)?;
    rustix::io::fcntl_setfd(&socket, rustix::io::FdFlags::CLOEXEC)?;
    Ok(socket)
}

pub fn deliver(
    located: &Located,
    text: &str,
    started: Instant,
    limit: Duration,
) -> Result<(), Error> {
    let socket = located.path.as_path();
    let failed = |cause: String| {
        let cause = match &located.fallback {
            Some(looked) => format!("{cause} ({looked})"),
            None => cause,
        };
        Error::from(HarnessReason::SendFailed {
            socket: socket.to_path_buf(),
            cause,
        })
    };
    let io_failed = |error: io::Error| failed(error.to_string());
    let errno_failed = |errno: rustix::io::Errno| io_failed(errno.into());
    let left = || {
        let left = limit.saturating_sub(started.elapsed());
        if left.is_zero() {
            Err(failed(format!(
                "the send's {} s ran out",
                limit.as_secs_f64()
            )))
        } else {
            Ok(left)
        }
    };
    let address = SocketAddrUnix::new(socket).map_err(errno_failed)?;
    let sender = unconnected().map_err(errno_failed)?;
    set_socket_timeout(&sender, Timeout::Send, Some(left()?)).map_err(errno_failed)?;
    rustix::net::connect(&sender, &address).map_err(errno_failed)?;
    let mut stream = UnixStream::from(sender);
    stream.set_write_timeout(Some(left()?)).map_err(io_failed)?;
    stream.write_all(line(text).as_bytes()).map_err(io_failed)?;
    stream.shutdown(Shutdown::Write).map_err(io_failed)
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        clippy::panic,
        reason = "a failed expectation is the test's report"
    )]

    use std::path::PathBuf;

    use std::time::Duration;

    use team_platform::fake::{FakePlatform, Operation};

    use super::{line, locate, socket};
    use crate::verbs::Places;

    fn places(sockets: &str) -> Places {
        Places {
            program: PathBuf::from("claude"),
            environment: Vec::new(),
            projects: PathBuf::from("/home/someone/.claude/projects"),
            sockets: PathBuf::from(sockets),
            fallback_sockets: PathBuf::from("/tmp/cc-socks-1000"),
        }
    }

    #[test]
    fn a_short_socket_path_is_under_the_runtime_directory() {
        assert_eq!(
            socket(&places("/run/user/1000/cc-socks"), 721_290),
            PathBuf::from("/run/user/1000/cc-socks/721290.sock")
        );
    }

    #[test]
    fn a_socket_path_longer_than_103_bytes_falls_back_to_tmp() {
        let at_limit = format!("/{}", "r".repeat(103 - "/cc-socks/42.sock".len() - 1));
        let fits = format!("{at_limit}/cc-socks");
        assert_eq!(socket(&places(&fits), 42).as_os_str().len(), 103);
        assert_eq!(
            socket(&places(&fits), 42),
            PathBuf::from(format!("{fits}/42.sock"))
        );
        let over = format!("{at_limit}x/cc-socks");
        assert_eq!(
            socket(&places(&over), 42),
            PathBuf::from("/tmp/cc-socks-1000/42.sock")
        );
    }

    #[test]
    fn the_line_is_a_user_message_holding_the_text() {
        assert_eq!(
            line("say \"hi\"\nthen é"),
            "{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":\"say \\\"hi\\\"\\nthen é\"}}\n"
        );
    }

    #[test]
    fn the_bound_sockets_read_is_given_the_time_left_of_the_sends_limit() {
        let root = tempfile::tempdir().expect("a temporary directory");
        let platform = FakePlatform::new(root.path()).expect("a fake platform");
        let _located = locate(
            &platform,
            &places("/run/user/1000/cc-socks"),
            42,
            Duration::from_millis(2300),
        );
        assert_eq!(
            platform.operations().last(),
            Some(&Operation::BoundSockets {
                pid: 42,
                limit: Duration::from_millis(2300),
            })
        );
    }
}
