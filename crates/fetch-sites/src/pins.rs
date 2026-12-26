use std::fs::{self, File};
use std::io::{self, Read};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};

use sha2::{Digest, Sha256};

pub const YT_DLP: Pin = Pin {
    name: "yt-dlp",
    version: "2026.12.06",
    address: "https://github.com/yt-dlp/yt-dlp/releases/download/2026.12.06/yt-dlp_linux",
    size: 41_146_552,
    sha256: "babeaad74de6d6457ea026b3934fff8de57e0d65a353d93895957af07c427046",
    place: "yt-dlp-2026.12.06",
    contents: Contents::Program,
};

pub const WHISPER: Pin = Pin {
    name: "whisper-cli",
    version: "b5907",
    address: "https://github.com/ggml-org/whisper.cpp/releases/download/b5907/whisper-bin-ubuntu-x64.tar.gz",
    size: 10_413_708,
    sha256: "a6199027fe5b4239c84171d2bca4c0ff44ec86a515494d5a39b237b212d429bd",
    place: "whisper-b5907",
    contents: Contents::Archive {
        program: "whisper-cli",
        size: 976_112,
        sha256: "83dc7b79be42a240583f83ee7f8ebfe7b5e06b527a8f217c18a1d4101d215dff",
    },
};

pub const SPEECH_MODEL: Pin = Pin {
    name: "the speech model",
    version: "ggml-small",
    address: "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-small.bin",
    size: 487_601_967,
    sha256: "1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b",
    place: "ggml-small.bin",
    contents: Contents::Model,
};

pub const VOICE_MODEL: Pin = Pin {
    name: "the voice detection model",
    version: "ggml-silero-v6.2.0",
    address: "https://huggingface.co/ggml-org/whisper-vad/resolve/9ffd54a1e1ee413ddf265af9913beaf518d1639b/ggml-silero-v6.2.0.bin",
    size: 885_098,
    sha256: "2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987",
    place: "ggml-silero-v6.2.0.bin",
    contents: Contents::Model,
};

pub const PINS: [Pin; 4] = [YT_DLP, WHISPER, SPEECH_MODEL, VOICE_MODEL];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Pin {
    pub name: &'static str,
    pub version: &'static str,
    pub address: &'static str,
    pub size: u64,
    pub sha256: &'static str,
    pub place: &'static str,
    pub contents: Contents,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Contents {
    Program,
    Model,
    Archive {
        program: &'static str,
        size: u64,
        sha256: &'static str,
    },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Installed {
    pub path: PathBuf,
    pub size: u64,
    pub sha256: &'static str,
}

impl Pin {
    #[must_use]
    pub fn installed(&self, tools: &Path) -> Installed {
        self.at(&tools.join(self.place))
    }

    #[must_use]
    pub fn is_installed(&self, tools: &Path) -> bool {
        self.is_at(&tools.join(self.place))
    }

    pub(crate) fn is_at(&self, place: &Path) -> bool {
        let installed = self.at(place);
        let looks_right = fs::metadata(&installed.path).is_ok_and(|found| {
            let runs = found.permissions().mode() & 0o111 != 0;
            found.is_file()
                && found.len() == installed.size
                && (runs || matches!(self.contents, Contents::Model))
        });
        looks_right
            && File::open(&installed.path)
                .and_then(|file| sha256(&file))
                .is_ok_and(|read| read == installed.sha256)
    }

    pub(crate) fn at(&self, place: &Path) -> Installed {
        match self.contents {
            Contents::Program | Contents::Model => Installed {
                path: place.to_path_buf(),
                size: self.size,
                sha256: self.sha256,
            },
            Contents::Archive {
                program,
                size,
                sha256,
            } => Installed {
                path: place.join(program),
                size,
                sha256,
            },
        }
    }
}

pub(crate) fn sha256(mut file: &File) -> io::Result<String> {
    let mut digest = Sha256::new();
    let mut buffer = vec![0; 1024 * 1024];
    loop {
        let read = file.read(&mut buffer)?;
        if read == 0 {
            break;
        }
        digest.update(buffer.get(..read).unwrap_or_default());
    }
    Ok(digest
        .finalize()
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect())
}
