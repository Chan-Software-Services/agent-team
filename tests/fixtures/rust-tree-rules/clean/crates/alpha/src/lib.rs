#![forbid(unsafe_code)]
#![cfg(target_os = "linux")]

pub mod nested;

pub fn url() -> &'static str {
    "https://example.com/a//b"
}

pub fn trailing() -> u8 {
    1 // trailing comments are review's
}
