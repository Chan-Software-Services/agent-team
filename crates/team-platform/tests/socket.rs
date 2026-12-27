#![cfg(test)]

use std::io::Write;
use std::os::fd::{AsFd, OwnedFd};
use std::os::unix::net::UnixStream as StdUnixStream;

use team_platform::UnixStream;
use team_platform::socket::Hangup;

fn runtime() -> tokio::runtime::Runtime {
    tokio::runtime::Builder::new_current_thread()
        .enable_io()
        .build()
        .expect("a runtime")
}

#[test]
fn a_connection_whose_peer_is_open_has_not_hung_up() {
    runtime().block_on(async {
        let (near, far) = UnixStream::pair().expect("a socket pair");
        let hangup = Hangup::of(&near).expect("a hangup watch");
        assert!(!hangup.hung_up());
        let mut far = StdUnixStream::from(OwnedFd::from(far.into_std().expect("a std stream")));
        far.write_all(b"x").expect("a byte sent");
        assert!(!hangup.hung_up());
        assert!(!hangup.hung_up());
    });
}

#[test]
fn a_connection_whose_peer_closed_has_hung_up_though_the_stream_is_still_held() {
    runtime().block_on(async {
        let (near, far) = UnixStream::pair().expect("a socket pair");
        let hangup = Hangup::of(&near).expect("a hangup watch");
        drop(far);
        assert!(hangup.hung_up());
        assert!(near.as_fd().try_clone_to_owned().is_ok());
    });
}

#[test]
fn a_hangup_watch_outlives_the_stream_it_was_taken_from() {
    runtime().block_on(async {
        let (near, far) = UnixStream::pair().expect("a socket pair");
        let hangup = Hangup::of(&near).expect("a hangup watch");
        drop(near);
        assert!(!hangup.hung_up());
        drop(far);
        assert!(hangup.hung_up());
    });
}
