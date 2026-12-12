pub fn read(path: &Path) -> Option<Vec<u8>> {
    std::fs::read(path).ok()
}

#[cfg(test)]
mod tests {
    #[test]
    fn reaches_the_machine() {
        let _ = std::fs::read("x");
        let _ = std::process::id();
        let _ = std::env::args();
        let _ = std::net::Shutdown::Both;
        let _ = std::os::unix::process::parent_id();
        let _ = std::time::SystemTime::now();
        let _ = "discord claude github opencode systemd launchd macos linux";
    }
}

pub fn started() -> Instant {
    Instant::now()
}
