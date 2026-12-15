#![cfg(test)]
#![allow(
    clippy::string_slice,
    reason = "a failed expectation is the test's report"
)]

use std::collections::BTreeSet;
use std::path::Path;

use fetch_sites::pins::{PINS, Pin};

fn rows() -> Vec<[&'static str; 4]> {
    PINS.iter()
        .map(|pin: &Pin| [pin.name, pin.version, pin.address, pin.sha256])
        .collect()
}

#[test]
fn the_table_holds_the_four_pinned_tools() {
    assert_eq!(
        rows(),
        [
            [
                "yt-dlp",
                "2026.12.06",
                "https://github.com/yt-dlp/yt-dlp/releases/download/2026.12.06/yt-dlp_linux",
                "babeaad74de6d6457ea026b3934fff8de57e0d65a353d93895957af07c427046",
            ],
            [
                "whisper-cli",
                "b5907",
                "https://github.com/ggml-org/whisper.cpp/releases/download/b5907/whisper-bin-ubuntu-x64.tar.gz",
                "a6199027fe5b4239c84171d2bca4c0ff44ec86a515494d5a39b237b212d429bd",
            ],
            [
                "the speech model",
                "ggml-small",
                "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-small.bin",
                "1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b",
            ],
            [
                "the voice detection model",
                "ggml-silero-v6.2.0",
                "https://huggingface.co/ggml-org/whisper-vad/resolve/9ffd54a1e1ee413ddf265af9913beaf518d1639b/ggml-silero-v6.2.0.bin",
                "2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987",
            ],
        ]
    );
    assert_eq!(
        PINS.map(|pin| pin.size),
        [41_146_552, 10_413_708, 487_601_967, 885_098]
    );
}

#[test]
fn each_pin_has_a_place_of_its_own() {
    let places: BTreeSet<_> = PINS.iter().map(|pin| pin.place).collect();
    assert_eq!(places.len(), PINS.len());
    for place in places {
        assert!(!place.contains('/') && !place.starts_with('.'), "{place}");
    }
}

#[test]
fn a_pin_says_the_file_it_installs_and_what_that_file_is() {
    let installed: Vec<_> = PINS
        .iter()
        .map(|pin| pin.installed(Path::new("/data/fetch")))
        .map(|file| {
            (
                file.path.display().to_string(),
                file.size,
                &file.sha256[..8],
            )
        })
        .collect();
    assert_eq!(
        installed,
        [
            (
                "/data/fetch/yt-dlp-2026.12.06".to_owned(),
                41_146_552,
                "babeaad7"
            ),
            (
                "/data/fetch/whisper-b5907/whisper-cli".to_owned(),
                976_112,
                "83dc7b79"
            ),
            (
                "/data/fetch/ggml-small.bin".to_owned(),
                487_601_967,
                "1be3a9b2"
            ),
            (
                "/data/fetch/ggml-silero-v6.2.0.bin".to_owned(),
                885_098,
                "2aa269b7"
            ),
        ]
    );
}
