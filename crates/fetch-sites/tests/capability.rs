#![cfg(test)]

mod common;

use std::fs;

use common::{LINKEDOM, Machine, READABILITY, write};
use fetch_sites::fake::FakeRunner;
use fetch_sites::pins::{PINS, SPEECH_MODEL, VOICE_MODEL, WHISPER, YT_DLP};
use team_fetch::failure::{Failure, Tool};
use team_fetch::fetcher::{Capability, Extent};
use team_fetch::link::Kind;

const KINDS: [Kind; 5] = [
    Kind::Reel,
    Kind::Video,
    Kind::Paper,
    Kind::Repository,
    Kind::Web,
];

fn can(machine: &Machine, kind: Kind) -> Capability {
    machine.capabilities().of(kind)
}

fn all(machine: &Machine) -> Vec<(Kind, Capability)> {
    KINDS.map(|kind| (kind, can(machine, kind))).into()
}

fn whole() -> Capability {
    naming(Extent::Whole, &[])
}

fn naming(extent: Extent, missing: &[&'static str]) -> Capability {
    Capability {
        extent,
        missing: missing
            .iter()
            .map(|name| Tool {
                name,
                installable: PINS.iter().any(|pin| pin.name == *name),
            })
            .collect(),
    }
}

fn with(changed: &[(Kind, Capability)]) -> Vec<(Kind, Capability)> {
    KINDS
        .map(|kind| {
            let found = changed.iter().find(|(changed, _)| *changed == kind);
            (kind, found.map_or_else(whole, |(_, can)| can.clone()))
        })
        .into()
}

#[test]
fn a_machine_with_every_tool_fetches_every_kind_whole() {
    assert_eq!(all(&Machine::whole()), with(&[]));
}

#[test]
fn no_kind_is_fetched_without_what_the_sandbox_needs() {
    for (place, name) in [("bin/bwrap", "bubblewrap"), ("bin/bash", "bash")] {
        let none = naming(Extent::None, &[name]);
        assert_eq!(
            all(&Machine::without(&[place])),
            KINDS.map(|kind| (kind, none.clone()))
        );
    }
}

#[test]
fn no_kind_is_fetched_where_the_sandbox_does_not_start() {
    let machine = Machine {
        runner: FakeRunner::unavailable(Failure::SandboxNotStarted { line: None }),
        ..Machine::whole()
    };
    let none = naming(Extent::None, &["a sandbox that starts"]);
    assert_eq!(all(&machine), KINDS.map(|kind| (kind, none.clone())));
}

#[test]
fn each_kind_names_the_tools_it_cannot_do_without() {
    for (place, name, kinds) in [
        (
            "system/curl",
            "curl",
            [Kind::Paper, Kind::Repository, Kind::Web].as_slice(),
        ),
        ("system/pdftotext", "pdftotext", &[Kind::Paper]),
        ("bin/node", "Node", &[Kind::Video, Kind::Paper, Kind::Web]),
        (
            READABILITY,
            "the npm package @mozilla/readability",
            &[Kind::Paper, Kind::Web],
        ),
        (
            LINKEDOM,
            "the npm package linkedom",
            &[Kind::Paper, Kind::Web],
        ),
    ] {
        let none = naming(Extent::None, &[name]);
        let expected: Vec<_> = kinds.iter().map(|kind| (*kind, none.clone())).collect();
        assert_eq!(all(&Machine::without(&[place])), with(&expected), "{name}");
    }

    let none = naming(Extent::None, &["yt-dlp"]);
    assert_eq!(
        all(&Machine::without_pin(&YT_DLP)),
        with(&[(Kind::Reel, none.clone()), (Kind::Video, none)])
    );
}

#[test]
fn without_a_speech_tool_a_reel_is_its_caption_alone_and_a_video_keeps_its_captions() {
    let missing = |machine: Machine, name| {
        assert_eq!(
            all(&machine),
            with(&[
                (Kind::Reel, naming(Extent::CaptionAlone, &[name])),
                (Kind::Video, naming(Extent::Whole, &[name])),
            ]),
            "{name}"
        );
    };
    for name in ["ffmpeg", "ffprobe"] {
        missing(Machine::without(&[&format!("system/{name}")]), name);
    }
    for pin in [WHISPER, SPEECH_MODEL, VOICE_MODEL] {
        missing(Machine::without_pin(&pin), pin.name);
    }
}

#[test]
fn chrome_is_any_of_its_names_and_a_page_is_read_without_it() {
    let machine = Machine::without(&["bin/google-chrome"]);
    assert_eq!(
        all(&machine),
        with(&[(Kind::Web, naming(Extent::Whole, &["Chrome"]))])
    );
    for name in [
        "google-chrome-stable",
        "google-chrome",
        "chromium",
        "chromium-browser",
    ] {
        let machine = Machine::without(&["bin/google-chrome"]);
        machine.put(&format!("bin/{name}"), "x", 0o755);
        assert_eq!(can(&machine, Kind::Web), whole(), "{name}");
    }
}

#[test]
fn what_stops_a_fetch_is_named_before_what_only_lessens_it() {
    let machine = Machine::without(&["system/ffmpeg", "bin/bwrap", "bin/google-chrome"]);
    fs::remove_file(machine.pinned(&YT_DLP)).unwrap();
    assert_eq!(
        can(&machine, Kind::Reel),
        naming(Extent::None, &["bubblewrap", "yt-dlp", "ffmpeg"])
    );
    assert_eq!(
        can(&machine, Kind::Web),
        naming(Extent::None, &["bubblewrap", "Chrome"])
    );
}

#[test]
fn a_tool_of_another_size_or_that_cannot_run_is_missing() {
    let machine = Machine::whole();
    write(&machine.pinned(&YT_DLP), "yt-dl", 0o755);
    write(&machine.pinned(&SPEECH_MODEL), "", 0o644);
    machine.put("system/ffmpeg", "x", 0o644);
    assert_eq!(
        can(&machine, Kind::Reel),
        naming(Extent::None, &["yt-dlp", "ffmpeg", "the speech model"])
    );
}

#[test]
fn a_program_a_stage_could_not_see_does_not_count() {
    let machine = Machine::without(&["system/curl"]);
    machine.put("bin/curl", "x", 0o755);
    assert_eq!(
        can(&machine, Kind::Repository),
        naming(Extent::None, &["curl"])
    );
}

#[test]
fn a_tool_of_the_pinned_size_with_other_bytes_is_missing() {
    let machine = Machine::whole();
    write(&machine.pinned(&YT_DLP), "yt-dlq", 0o755);
    write(&machine.pinned(&WHISPER), "whisper-clj", 0o755);
    assert_eq!(
        can(&machine, Kind::Reel),
        naming(Extent::None, &["yt-dlp", "whisper-cli"])
    );
}
