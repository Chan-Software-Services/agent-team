use std::time::Duration;

use team_fetch::link::{Link, Place};

use crate::curl;
use crate::hosts::Reach;
use crate::stage::Stage;

pub const NAME: &str = "pdftotext";
pub const DOWNLOAD: &str = "paper.pdf";

const DOWNLOAD_LIMIT: Duration = Duration::from_secs(300);
const TEXT_LIMIT: Duration = Duration::from_secs(120);
const MOST_BYTES: &str = "52428800";

#[must_use]
pub fn download(link: &Link) -> Stage {
    let address = if let Place::Arxiv { id } = link.place() {
        format!("https://arxiv.org/pdf/{id}")
    } else {
        link.address().to_owned()
    };
    curl::stage(
        Reach::AnyPublicHost,
        DOWNLOAD_LIMIT,
        curl::user_agent(link),
        [
            "--proxytunnel",
            "--location",
            "--max-redirs",
            "5",
            "--proto",
            "=http,https",
            "--proto-redir",
            "=http,https",
            "--max-filesize",
            MOST_BYTES,
            "--cookie",
            "",
            "--fail",
            "--output",
            DOWNLOAD,
            "--",
            &address,
        ],
    )
}

#[must_use]
pub fn text_of(file: &str) -> Stage {
    Stage {
        args: ["-enc", "UTF-8", "-nopgbrk", file, "-"]
            .map(Into::into)
            .into(),
        ..Stage::new("/usr/bin/pdftotext", TEXT_LIMIT)
    }
}
