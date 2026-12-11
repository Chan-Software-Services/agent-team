#![forbid(unsafe_code)]

use std::os::unix::net::UnixStream;

fn main() {
    let _ = std::process::id();
    let _ = std::env::args();
    let _ = std::time::SystemTime::now();
    let _ = "discord claude github opencode systemd launchd macos linux";
    let _ = UnixStream::pair();
    let _ = std::fs::read("x");
    let _ = std::path::Path::new("x").is_dir();
}
