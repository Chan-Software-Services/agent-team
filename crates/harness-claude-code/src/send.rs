use std::io::Write;
use std::net::Shutdown;
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde_json::json;
use team_model::error::{Error, Reason};

use crate::verbs::Places;

const LONGEST_SOCKET: usize = 103;
const WRITE_LIMIT: Duration = Duration::from_secs(10);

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

pub fn deliver(socket: &Path, text: &str, limit: Option<Duration>) -> Result<(), Error> {
    let failed = |error: std::io::Error| {
        Error::unavailable(Reason::SendFailed {
            socket: socket.to_path_buf(),
            cause: error.to_string(),
        })
    };
    let mut stream = UnixStream::connect(socket).map_err(failed)?;
    let limit = limit
        .filter(|limit| !limit.is_zero())
        .unwrap_or(WRITE_LIMIT);
    stream.set_write_timeout(Some(limit)).map_err(failed)?;
    stream.write_all(line(text).as_bytes()).map_err(failed)?;
    stream.shutdown(Shutdown::Write).map_err(failed)
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        clippy::panic,
        reason = "a failed expectation is the test's report"
    )]

    use std::path::PathBuf;

    use super::{line, socket};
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
}
