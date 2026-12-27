#![forbid(unsafe_code)]

pub fn door() -> &'static str {
    "discord, as a door on linux"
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
    }
}
