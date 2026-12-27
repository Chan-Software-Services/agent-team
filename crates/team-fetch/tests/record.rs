#![cfg(test)]

use std::collections::BTreeMap;

use serde_json::json;
use team_fetch::link::{Host, Kind, Link};
use team_fetch::moment::Moment;
use team_fetch::record::{
    Fetched, Image, Missing, NoTranscript, NotSeen, Record, RecordId, Run, Shows,
};
use team_fetch::text::{Line, MOST_CHARACTERS, Text};
use team_model::ids::Ts;

const GIVEN: &str = "https://instagram.com/reels/DAbc_12-xyz/?igsh=x";

fn fetched(text: &str, missing: Vec<Missing>) -> Fetched {
    Fetched {
        link: Link::parse(GIVEN).unwrap(),
        kind: Kind::Reel,
        title: Line::read("A caption's first line"),
        author: Line::read("some.account"),
        published: Line::read("2026-12-01"),
        text: Text::read(text).unwrap(),
        source: "embed page",
        missing,
        hosts: vec![
            Host::parse("www.instagram.com").unwrap(),
            Host::parse("cdn.example.org").unwrap(),
        ],
        tools: BTreeMap::from([("yt-dlp", Line::read("2026.11.30").unwrap())]),
        images: Vec::new(),
    }
}

fn run() -> Run {
    let at = Ts::new("2026-12-10T07:45:01Z").unwrap();
    Run {
        id: RecordId::new(&at, [0x0a, 0x1b, 0x2c]),
        text_file: "/home/someone/fetches/20261210T074501Z-0a1b2c.txt".into(),
        fetched_at: at,
        milliseconds: 4210,
        images: Vec::new(),
    }
}

#[test]
fn a_record_is_written_with_the_specs_fields() {
    let fetched = fetched("Four", vec![Missing::Transcript(NoTranscript::NoSound)]);
    let record = Record::new(run(), &Link::parse(GIVEN).unwrap(), &fetched);
    assert_eq!(
        serde_json::to_value(&record).unwrap(),
        json!({
            "version": 1,
            "id": "20261210T074501Z-0a1b2c",
            "link": "https://instagram.com/reels/DAbc_12-xyz/?igsh=x",
            "address": "https://www.instagram.com/reel/DAbc_12-xyz/",
            "kind": "reel",
            "title": "A caption's first line",
            "author": "some.account",
            "published": "2026-12-01",
            "text_file": "/home/someone/fetches/20261210T074501Z-0a1b2c.txt",
            "characters": 4,
            "source": "embed page",
            "missing": [{
                "name": "transcript",
                "sentence": "no transcript: the site gave no sound, so this is the caption alone"
            }],
            "images": [],
            "hosts": ["www.instagram.com", "cdn.example.org"],
            "tools": { "yt-dlp": "2026.11.30" },
            "fetched_at": "2026-12-10T07:45:01Z",
            "milliseconds": 4210
        })
    );
}

#[test]
fn a_records_images_are_its_files_each_with_the_moment_it_shows() {
    let frame = |second| Image {
        png: b"not read here".to_vec(),
        shows: Shows::At(Moment::from_second(second)),
    };
    let fetched = Fetched {
        images: vec![frame(12), frame(3870)],
        ..fetched("Frames at:\n0:12\n1:04:30", Vec::new())
    };
    let run = Run {
        images: vec!["/f/frame-01.png".into(), "/f/frame-02.png".into()],
        ..run()
    };
    let record = Record::new(run, &Link::parse(GIVEN).unwrap(), &fetched);
    assert_eq!(
        serde_json::to_value(&record).unwrap()["images"],
        json!([
            { "file": "/f/frame-01.png", "at": "0:12" },
            { "file": "/f/frame-02.png", "at": "1:04:30" }
        ])
    );
    assert_eq!(record.images[1].shows.to_string(), "frame at 1:04:30");
}

#[test]
fn a_records_pictures_are_its_files_each_with_its_place_in_the_post() {
    let picture = |place| Image {
        png: b"not read here".to_vec(),
        shows: Shows::Picture { place, of: 12 },
    };
    let fetched = Fetched {
        images: vec![picture(1), picture(3)],
        ..fetched("The post has no caption.", Vec::new())
    };
    let run = Run {
        images: vec!["/f/picture-01.png".into(), "/f/picture-03.png".into()],
        ..run()
    };
    let record = Record::new(run, &Link::parse(GIVEN).unwrap(), &fetched);
    assert_eq!(
        serde_json::to_value(&record).unwrap()["images"],
        json!([
            { "file": "/f/picture-01.png", "picture": 1 },
            { "file": "/f/picture-03.png", "picture": 3 }
        ])
    );
    assert_eq!(record.images[1].shows.to_string(), "picture 3 of 12");
}

#[test]
fn a_shared_links_record_keeps_the_link_given_and_the_address_read() {
    let given = Link::parse("https://www.instagram.com/share/reel/BAabc123_x").unwrap();
    let record = Record::new(run(), &given, &fetched("Four", Vec::new()));
    assert_eq!(
        (record.link.as_str(), record.address.as_str()),
        (
            "https://www.instagram.com/share/reel/BAabc123_x",
            "https://www.instagram.com/reel/DAbc_12-xyz/"
        )
    );
    assert_eq!(record.missing, []);
}

#[test]
fn a_records_missing_parts_keep_their_order_in_its_json() {
    let missing = vec![
        Missing::Transcript(NoTranscript::NoAudio),
        Missing::Pictures { unread: 2, of: 2 },
    ];
    let record = Record::new(
        run(),
        &Link::parse(GIVEN).unwrap(),
        &fetched("Four", missing),
    );
    assert_eq!(
        serde_json::to_value(&record).unwrap()["missing"],
        json!([
            {
                "name": "transcript",
                "sentence": "no whole transcript: some audio could not be had or written down"
            },
            { "name": "pictures", "sentence": "the post's 2 pictures were not read" }
        ])
    );
}

#[test]
fn a_cut_text_says_so_in_what_is_missing() {
    let long = "a".repeat(MOST_CHARACTERS + 1);
    let record = Record::new(
        run(),
        &Link::parse(GIVEN).unwrap(),
        &fetched(&long, vec![Missing::Speech]),
    );
    assert_eq!(record.missing, [Missing::Speech, Missing::Cut]);
    assert_eq!(record.characters, 400_000);
}

#[test]
fn each_missing_part_has_its_name_and_its_sentence() {
    for (missing, name, sentence) in [
        (
            Missing::Transcript(NoTranscript::NoSound),
            "transcript",
            "no transcript: the site gave no sound, so this is the caption alone",
        ),
        (
            Missing::Transcript(NoTranscript::NoAudio),
            "transcript",
            "no whole transcript: some audio could not be had or written down",
        ),
        (
            Missing::Transcript(NoTranscript::NoSpeechTool),
            "transcript",
            "no transcript: the speech tool is not installed",
        ),
        (
            Missing::Transcript(NoTranscript::TooLong),
            "transcript",
            "no transcript: it is longer than 60 minutes",
        ),
        (
            Missing::Speech,
            "speech",
            "no speech was found in the audio",
        ),
        (Missing::Body, "body", "only the abstract could be had"),
        (
            Missing::Subscribers,
            "subscribers",
            "the site says the full text is for subscribers",
        ),
        (
            Missing::Cut,
            "cut",
            "the text was cut at 400,000 characters",
        ),
        (
            Missing::Pictures { unread: 1, of: 1 },
            "pictures",
            "the post's picture was not read",
        ),
        (
            Missing::Pictures { unread: 2, of: 2 },
            "pictures",
            "the post's 2 pictures were not read",
        ),
        (
            Missing::Pictures { unread: 12, of: 12 },
            "pictures",
            "the post's 12 pictures were not read",
        ),
        (
            Missing::Pictures { unread: 1, of: 3 },
            "pictures",
            "1 of the post's 3 pictures was not read",
        ),
        (
            Missing::Pictures { unread: 2, of: 3 },
            "pictures",
            "2 of the post's 3 pictures were not read",
        ),
        (
            Missing::Pictures { unread: 3, of: 12 },
            "pictures",
            "3 of the post's 12 pictures were not read",
        ),
        (
            Missing::PictureLimit(24),
            "picture_limit",
            "the post has 24 pictures, and only the first 20 are read",
        ),
        (
            Missing::Frame {
                at: Moment::from_second(130),
                why: NotSeen::PastTheEnd,
            },
            "frame",
            "no frame at 2:10: the video ends before it",
        ),
        (
            Missing::Frame {
                at: Moment::from_second(3870),
                why: NotSeen::Unreadable,
            },
            "frame",
            "no frame at 1:04:30: it could not be read",
        ),
    ] {
        assert_eq!(missing.name(), name);
        assert_eq!(missing.to_string(), sentence);
        assert_eq!(
            serde_json::to_value(missing).unwrap(),
            json!({ "name": name, "sentence": sentence })
        );
    }
}

#[test]
fn an_ids_time_is_read_back_and_no_other_name_has_one() {
    let at = Ts::new("2026-12-10T07:45:01Z").unwrap();
    let id = RecordId::new(&at, [0x0a, 0x1b, 0x2c]);
    assert_eq!(RecordId::time_in(id.as_str()), Some(at));
    for name in [
        "",
        "log.jsonl",
        "20261210T074501Z",
        "20261210T074501Z-",
        "20261210T074501Z-0a1b2",
        "20261210T074501Z-0a1b2c3",
        "20261210T074501Z-0A1B2C",
        "20261210T074501Z-0a1b2g",
        "2026x210T074501Z-0a1b2c",
        "2026-12-10T07:45:01Z-0a1b2c",
        "2026121\u{e9}T07450Z-0a1b2c",
    ] {
        assert_eq!(RecordId::time_in(name), None, "{name}");
    }
}
