#![cfg(test)]

mod common;

use std::fs;
use std::num::NonZeroUsize;
use std::path::Path;
use std::time::Duration;

use common::{
    HEARD, Machine, SPOKEN, YT_DLP_FLAGS, arguments, converted, missing, probed, programs,
    readings, spoken, still, value_of,
};
use fetch_sites::fake::{FakeRunner, Recorded};
use fetch_sites::pins::{WHISPER, YT_DLP};
use fetch_sites::stage::{Ending, ReadOnly, Stage};
use fetch_sites::video::Video;
use serde_json::{Value, json};
use team_clock::{FakeClock, Timestamp};
use team_fetch::contract::{HOSTILE_TEXT, HOSTILE_TITLE, Scene, Subject};
use team_fetch::failure::{Failure, Tool};
use team_fetch::fetcher::{Capability, Fetcher};
use team_fetch::link::{Host, Kind, Link};
use team_fetch::moment::{Look, Moments};
use team_fetch::record::Fetched;
use team_fetch::text::Line;
use team_model::error::Class;

const LINK: &str = "https://youtu.be/-Paperboat1?si=abc";
const ADDRESS: &str = "https://www.youtube.com/watch?v=-Paperboat1";
const HEAD: &str = "Fold a paper boat\n\nA boat from one sheet, in three folds.\n\nPaper: any A4 sheet.\n\nChapters:\n0:00 The sheet\n0:21 The folds";
const BY_HAND: &str = "0:00 Lay the sheet flat.\n0:02 Fold it in half,\n0:02 short side to short side.\n0:05 Press the crease.";

struct Visit {
    machine: Machine,
    clock: FakeClock,
}

impl Visit {
    fn new(answers: impl IntoIterator<Item = Recorded>) -> Self {
        Self::on(Machine::whole(), answers)
    }

    fn on(machine: Machine, answers: impl IntoIterator<Item = Recorded>) -> Self {
        Self {
            machine: Machine {
                runner: FakeRunner::new(answers),
                ..machine
            },
            clock: FakeClock::new(Timestamp::from_second(1_790_000_000).unwrap()),
        }
    }

    fn fetch(&self, link: &str) -> Result<Fetched, Failure> {
        Fetcher::fetch(self, &Link::parse(link)?)
    }

    fn adapter<'a>(&'a self, work: &'a Path) -> Video<'a> {
        Video::new(
            &self.machine.platform,
            &self.machine.runner,
            &self.clock,
            self.machine.capabilities(),
            work,
        )
    }

    fn stages(&self) -> Vec<Stage> {
        self.machine.runner.stages()
    }
}

impl Fetcher for Visit {
    fn kind(&self) -> Kind {
        self.adapter(Path::new("")).kind()
    }

    fn capability(&self) -> Capability {
        self.adapter(Path::new("")).capability()
    }

    fn fetch(&self, link: &Link) -> Result<Fetched, Failure> {
        let work = tempfile::tempdir().unwrap();
        self.adapter(work.path()).fetch(link)
    }

    fn look(&self, link: &Link, video: NonZeroUsize, look: &Look) -> Result<Fetched, Failure> {
        let work = tempfile::tempdir().unwrap();
        self.adapter(work.path()).look(link, video, look)
    }
}

fn look(visit: &Visit, video: usize, look: Look) -> Result<Fetched, Failure> {
    let video = NonZeroUsize::new(video).unwrap();
    Fetcher::look(visit, &Link::parse(LINK)?, video, &look)
}

fn at(times: &str) -> Look {
    Look::At(Moments::parse(times).unwrap())
}

fn downloaded() -> Recorded {
    Recorded::printing("")
        .leaving("video", "moving pictures")
        .reaching("rr1---sn-invented.googlevideo.com")
}

fn recorded(name: &str) -> String {
    let fixtures = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/video");
    fs::read_to_string(fixtures.join(name)).unwrap()
}

fn video() -> Value {
    serde_json::from_str(&recorded("video.json")).unwrap()
}

fn answer() -> Recorded {
    altered(|_| ())
}

fn altered(alter: impl FnOnce(&mut Value)) -> Recorded {
    let mut answer = video();
    alter(&mut answer);
    Recorded::printing(answer.to_string()).reaching("www.youtube.com")
}

fn captions(name: &str) -> Recorded {
    Recorded::printing("")
        .leaving("captions.chosen.json3", recorded(name))
        .reaching("www.youtube.com")
}

#[test]
fn a_video_gives_its_words_its_chapters_and_the_captions_a_person_made() {
    let visit = Visit::new([answer(), captions("by-hand.json3")]);

    let fetched = visit.fetch(LINK).unwrap();

    assert_eq!(
        fetched.text.as_str(),
        format!("{HEAD}\n\nTranscript:\n{BY_HAND}")
    );
    assert_eq!(fetched.source, "yt-dlp captions, made by a person");
    assert_eq!(missing(&fetched), [""; 0]);
    assert_eq!(fetched.link.address(), ADDRESS);
    assert_eq!(fetched.kind, Kind::Video);
    assert_eq!(fetched.title.unwrap().as_str(), "Fold a paper boat");
    assert_eq!(fetched.author.unwrap().as_str(), "The Folding Table");
    assert_eq!(fetched.published.unwrap().as_str(), "2026-09-21");
    let hosts = fetched.hosts.iter().map(|host| host.as_str());
    assert_eq!(hosts.collect::<Vec<_>>(), ["www.youtube.com"]);
    let tools = fetched.tools.keys().copied();
    assert_eq!(tools.collect::<Vec<_>>(), ["yt-dlp"]);

    let no_speech_tool = Visit::on(
        Machine::without_pin(&WHISPER),
        [answer(), captions("by-hand.json3")],
    );
    let fetched = no_speech_tool.fetch(LINK).unwrap();
    assert_eq!(fetched.source, "yt-dlp captions, made by a person");
    assert_eq!(missing(&fetched), [""; 0]);
}

#[test]
fn both_runs_of_yt_dlp_have_node_read_only_and_no_remote_component() {
    let visit = Visit::new([answer(), captions("by-hand.json3")]);

    visit.fetch(LINK).unwrap();

    let stages = visit.stages();
    assert_eq!(programs(&stages), ["yt-dlp", "yt-dlp"]);
    let flags = [
        YT_DLP_FLAGS.as_slice(),
        &["--js-runtimes", "node:/opt/node"],
    ]
    .concat();
    assert!(flags.contains(&"--no-remote-components"));
    assert_eq!(
        arguments(&stages[0]),
        [flags.as_slice(), &["-J", "--", ADDRESS]].concat()
    );
    assert_eq!(
        arguments(&stages[1]),
        [
            flags.as_slice(),
            &[
                "--load-info-json",
                "-",
                "--skip-download",
                "--write-subs",
                "--sub-langs",
                "chosen",
                "--sub-format",
                "json3",
                "--abort-on-error",
                "-o",
                "captions",
            ],
        ]
        .concat()
    );
    let node = ReadOnly {
        from: visit.machine.at("bin/node"),
        to: "/opt/node".into(),
    };
    for stage in &stages {
        assert!(stage.read_only.contains(&node), "{:?}", stage.read_only);
        assert!(stage.network.is_some());
    }

    let given: Value = serde_json::from_slice(&stages[1].input).unwrap();
    let first = video();
    assert_eq!(
        given["subtitles"],
        json!({"chosen": [first["subtitles"]["en"][0]]})
    );
    assert_eq!(given["formats"], first["formats"]);
    for left_out in ["automatic_captions", "original_url", "webpage_url"] {
        assert_eq!(given.get(left_out), None, "{left_out}");
    }
}

const BY_A_PERSON: &str = "yt-dlp captions, made by a person";
const BY_YOUTUBE: &str = "yt-dlp captions, made by YouTube";

fn track(url: &str) -> Value {
    json!([{"ext": "vtt", "url": format!("{url}&fmt=vtt")}, {"ext": "json3", "url": url}])
}

type Tracks<'a> = &'a [(&'a str, &'a str)];

fn tracks(named: Tracks<'_>) -> Value {
    named
        .iter()
        .map(|(key, url)| ((*key).to_owned(), track(url)))
        .collect::<serde_json::Map<_, _>>()
        .into()
}

#[test]
fn the_captions_are_the_own_languages_by_hand_then_english_by_hand_then_youtubes_own() {
    let youtubes = [
        ("de", "lang=ja&kind=asr&tlang=de"),
        ("en", "lang=ja&kind=asr&tlang=en"),
        ("ja", "lang=ja&kind=asr"),
        ("ja-orig", "lang=ja&kind=asr"),
    ];
    let german_made = [("de", "hand=de")];
    let rows: [(Value, Tracks<'_>, Tracks<'_>, &str, &str); 12] = [
        (
            json!("ja"),
            &[("de", "hand=de"), ("en", "hand=en"), ("ja", "hand=ja")],
            &youtubes,
            "hand=ja",
            BY_A_PERSON,
        ),
        (
            json!("ja"),
            &[("de", "hand=de"), ("en", "hand=en")],
            &youtubes,
            "hand=en",
            BY_A_PERSON,
        ),
        (
            json!("ja"),
            &[("de", "hand=de"), ("en-GB", "hand=en-GB")],
            &youtubes,
            "hand=en-GB",
            BY_A_PERSON,
        ),
        (
            json!("ja"),
            &german_made,
            &youtubes,
            "lang=ja&kind=asr",
            BY_YOUTUBE,
        ),
        (json!("ja"), &[], &youtubes, "lang=ja&kind=asr", BY_YOUTUBE),
        (
            json!("pt-BR"),
            &[("pt-PT", "hand=pt-PT"), ("pt-BR", "hand=pt-BR")],
            &[],
            "hand=pt-BR",
            BY_A_PERSON,
        ),
        (
            json!("pt-BR"),
            &[("en", "hand=en"), ("pt", "hand=pt")],
            &[],
            "hand=pt",
            BY_A_PERSON,
        ),
        (
            json!("en"),
            &[("en-Full words", "hand=named"), ("eng", "hand=not-english")],
            &[],
            "hand=named",
            BY_A_PERSON,
        ),
        (
            json!("de"),
            &[],
            &[
                ("de", "lang=de&kind=asr"),
                ("en", "lang=de&kind=asr&tlang=en"),
            ],
            "lang=de&kind=asr",
            BY_YOUTUBE,
        ),
        (
            Value::Null,
            &[("en", "hand=en"), ("ja", "hand=ja")],
            &youtubes,
            "hand=ja",
            BY_A_PERSON,
        ),
        (
            Value::Null,
            &german_made,
            &youtubes,
            "lang=ja&kind=asr",
            BY_YOUTUBE,
        ),
        (
            Value::Null,
            &[("de", "hand=de"), ("en-US", "hand=en-US")],
            &[],
            "hand=en-US",
            BY_A_PERSON,
        ),
    ];
    for (own, by_hand, by_youtube, chosen, source) in rows {
        let visit = Visit::new([
            altered(|answer| {
                answer["language"] = own.clone();
                answer["subtitles"] = tracks(by_hand);
                answer["automatic_captions"] = tracks(by_youtube);
            }),
            captions("by-hand.json3"),
        ]);

        let fetched = visit.fetch(LINK).unwrap();

        let row = format!("{own}, by hand {by_hand:?}, by YouTube {by_youtube:?}");
        let given: Value = serde_json::from_slice(&visit.stages()[1].input).unwrap();
        assert_eq!(
            given["subtitles"],
            json!({"chosen": [{"ext": "json3", "url": chosen}]}),
            "{row}"
        );
        assert_eq!(fetched.source, source, "{row}");
    }
}

fn captioned(captions: Recorded) -> String {
    let fetched = Visit::new([answer(), captions]).fetch(LINK).unwrap();
    let (_, transcript) = fetched.text.as_str().split_once("Transcript:\n").unwrap();
    transcript.to_owned()
}

fn of_events(events: &Value) -> Recorded {
    Recorded::printing("").leaving(
        "captions.chosen.json3",
        json!({ "events": events }).to_string(),
    )
}

#[test]
fn captions_that_roll_up_the_screen_give_each_line_once_with_its_first_time() {
    assert_eq!(
        captioned(captions("by-youtube.json3")),
        "0:00 lay the sheet flat\n0:01 fold it in half\n0:06 press the crease\n0:08 [Music]"
    );
}

#[test]
fn a_line_said_again_after_another_is_kept_with_its_own_time() {
    let said = [
        (1_000, "Fold."),
        (2_500, "Turn it."),
        (61_999, "Fold."),
        (64_000, "Fold."),
    ];
    let events = said.map(|(at, words)| json!({"tStartMs": at, "segs": [{"utf8": words}]}));

    assert_eq!(
        captioned(of_events(&json!(events))),
        "0:01 Fold.\n0:02 Turn it.\n1:01 Fold."
    );
}

#[test]
fn an_event_with_no_time_gives_its_lines_without_one() {
    let events = json!([
        {"tStartMs": 3_000, "segs": [{"utf8": "Fold."}]},
        {"segs": [{"utf8": "Turn it.\nPress."}]},
        {"tStartMs": "soon", "segs": [{"utf8": "Open."}]},
        {"tStartMs": -1, "segs": [{"utf8": "Close."}]},
        {"tStartMs": 3_723_000, "segs": [{"utf8": "Done."}]},
    ]);

    assert_eq!(
        captioned(of_events(&events)),
        "0:03 Fold.\nTurn it.\nPress.\nOpen.\nClose.\n1:02:03 Done."
    );
}

const NO_SOUND: &str = "no transcript: the site gave no sound, so this is the caption alone";
const TOO_LONG: &str = "no transcript: it is longer than 60 minutes";
const NO_AUDIO: &str = "no whole transcript: some audio could not be had or written down";
const NO_SPEECH_TOOL: &str = "no transcript: the speech tool is not installed";

fn uncaptioned(alter: impl FnOnce(&mut Value)) -> Recorded {
    altered(|answer| {
        answer["subtitles"] = json!({});
        answer["automatic_captions"] = json!({});
        alter(answer);
    })
}

fn audio() -> Recorded {
    Recorded::printing("")
        .leaving("audio-1", "sound")
        .reaching("rr1---sn-invented.googlevideo.com")
}

fn heard(seconds: u64, words: &str) -> [Recorded; 4] {
    [audio(), probed(), converted(1, seconds), spoken(words)]
}

fn failing(errors: &str) -> Recorded {
    Recorded::printing("null\n").exiting(1).saying(errors)
}

#[test]
fn a_video_with_no_captions_gives_its_speech() {
    for minutes_or_none in [json!(83), json!(3600), Value::Null] {
        let first = uncaptioned(|answer| answer["duration"] = minutes_or_none.clone());
        let visit = Visit::new([first].into_iter().chain(heard(83, SPOKEN)));

        let fetched = visit.fetch(LINK).unwrap();

        assert_eq!(
            fetched.text.as_str(),
            format!("{HEAD}\n\nTranscript:\n{HEARD}")
        );
        assert_eq!(fetched.source, "yt-dlp audio");
        assert_eq!(missing(&fetched), [""; 0]);
        let hosts = fetched.hosts.iter().map(|host| host.as_str());
        assert_eq!(
            hosts.collect::<Vec<_>>(),
            ["www.youtube.com", "rr1---sn-invented.googlevideo.com"]
        );
        let tools = fetched.tools.keys().copied();
        assert_eq!(
            tools.collect::<Vec<_>>(),
            [
                "the speech model",
                "the voice detection model",
                "whisper-cli",
                "yt-dlp"
            ]
        );
        let stages = visit.stages();
        assert_eq!(
            programs(&stages),
            ["yt-dlp", "yt-dlp", "ffprobe", "ffmpeg", "whisper-cli"]
        );
        assert_eq!(value_of(&stages[1], "--js-runtimes"), "node:/opt/node");
        assert_eq!(value_of(&stages[1], "-o"), "audio-1");
    }
}

#[test]
fn a_video_longer_than_60_minutes_is_never_downloaded() {
    let visit = Visit::new([uncaptioned(|answer| answer["duration"] = json!(3601))]);

    let fetched = visit.fetch(LINK).unwrap();

    assert_eq!(fetched.text.as_str(), HEAD);
    assert_eq!(fetched.source, "yt-dlp description");
    assert_eq!(missing(&fetched), [TOO_LONG]);
    assert_eq!(visit.stages().len(), 1);
}

#[test]
fn a_long_video_with_captions_gives_them() {
    let long = altered(|answer| answer["duration"] = json!(7200));

    let fetched = Visit::new([long, captions("by-hand.json3")]).fetch(LINK);

    assert_eq!(fetched.unwrap().source, BY_A_PERSON);
}

#[test]
fn the_converted_sound_decides_when_yt_dlp_gives_no_length() {
    let visit = Visit::new([
        uncaptioned(|answer| answer["duration"] = Value::Null),
        audio(),
        probed(),
        converted(1, 3601),
    ]);

    let fetched = visit.fetch(LINK).unwrap();

    assert_eq!(missing(&fetched), [TOO_LONG]);
    assert_eq!(fetched.source, "yt-dlp description");
}

#[test]
fn captions_that_cannot_be_had_leave_the_speech() {
    let wordless = json!({"events": [{"segs": [{"utf8": "\n"}]}]}).to_string();
    let rows = [
        failing("ERROR: Unable to download video subtitles for 'chosen': HTTP Error 429"),
        Recorded::printing(""),
        Recorded::printing("").leaving("captions.chosen.json3", "<html>"),
        Recorded::printing("").leaving("captions.chosen.json3", wordless),
        captions("by-hand.json3").exiting(1),
        captions("by-hand.json3").ending(Ending::OverTime),
    ];
    for captions in rows {
        let answers = [answer(), captions].into_iter().chain(heard(83, SPOKEN));

        let fetched = Visit::new(answers).fetch(LINK).unwrap();

        assert_eq!(fetched.source, "yt-dlp audio");
        assert!(fetched.text.as_str().ends_with(HEARD));
    }
}

#[test]
fn a_part_of_the_speech_that_is_not_there_is_named() {
    let silent = uncaptioned(|answer| answer["formats"][0]["acodec"] = json!("none"));
    let turned_away = failing("ERROR: unable to download video data: HTTP Error 403");
    let rows = [
        (Visit::new([silent]), NO_SOUND),
        (Visit::new([uncaptioned(|_| ()), turned_away]), NO_AUDIO),
        (
            Visit::on(Machine::without_pin(&WHISPER), [uncaptioned(|_| ())]),
            NO_SPEECH_TOOL,
        ),
        (
            Visit::new([uncaptioned(|_| ())].into_iter().chain(heard(83, ""))),
            "no speech was found in the audio",
        ),
    ];
    for (visit, part) in rows {
        let fetched = visit.fetch(LINK).unwrap();

        assert_eq!(missing(&fetched), [part]);
        assert_eq!(fetched.text.as_str(), HEAD, "{part}");
        assert_eq!(fetched.source, "yt-dlp description", "{part}");
    }
}

fn youtube() -> Host {
    Host::parse("www.youtube.com").unwrap()
}

fn no_answer(code: i32) -> Failure {
    Failure::NoUsableAnswer {
        host: youtube(),
        tool: "yt-dlp",
        code,
    }
}

const COOKIES: &str = "Use --cookies-from-browser or --cookies for the authentication. See  https://github.com/yt-dlp/yt-dlp/wiki/FAQ#how-do-i-pass-cookies-to-yt-dlp  for how to manually pass cookies";

#[test]
fn a_video_yt_dlp_is_not_given_says_why() {
    let rate_limits = [
        format!("Sign in to confirm you're not a bot. {COOKIES}"),
        format!("Sign in to confirm you’re not a bot. {COOKIES}"),
        "Video unavailable. YouTube is requiring a captcha challenge before playback".to_owned(),
        "Video unavailable. This content isn't available, try again later. The current session has been rate-limited by YouTube for up to an hour.".to_owned(),
        "Unable to download API page: HTTP Error 429: Too Many Requests".to_owned(),
    ];
    let login_walls = [
        format!("Private video. Sign in if you've been granted access to this video. {COOKIES}"),
        "Private video. Sign in if you've been granted access to this video".to_owned(),
        "This video is private".to_owned(),
        "Join this channel to get access to members-only content like this video, and other exclusive perks.".to_owned(),
        "This video is available to this channel's members on level: Crew (or any higher level). Join this channel to get access to members-only content.".to_owned(),
        format!("Sign in to confirm your age. This video may be inappropriate for some users. {COOKIES}"),
        "Sign in to confirm your age. This video may be inappropriate for some users.".to_owned(),
    ];
    let gone = [
        "Video unavailable",
        "Video unavailable. This video is unavailable",
        "Video unavailable. This video has been removed by the uploader",
        "This video has been removed for violating YouTube's Terms of Service",
        "Video unavailable. This video is no longer available because the YouTube account associated with this video has been terminated.",
        "This video isn't available anymore",
        "Unable to download webpage: HTTP Error 404: Not Found",
    ];
    let others = [
        "Video unavailable. The uploader has not made this video available in your country",
        "This live event will begin in 3 hours.",
        "Failed to extract any player response",
    ];
    let host = youtube;
    let rows = rate_limits
        .iter()
        .map(|words| (words.as_str(), Failure::RateLimit { host: host() }))
        .chain(
            login_walls
                .iter()
                .map(|words| (words.as_str(), Failure::LoginWall { host: host() })),
        )
        .chain(gone.map(|words| {
            let status = 404;
            (
                words,
                Failure::NothingThere {
                    host: host(),
                    status,
                },
            )
        }))
        .chain(others.map(|words| (words, no_answer(1))));
    for (words, why) in rows {
        let visit = Visit::new([failing(&format!("ERROR: [youtube] -Paperboat1: {words}"))]);

        assert_eq!(visit.fetch(LINK).unwrap_err(), why, "{words}");
        assert_eq!(visit.stages().len(), 1);
    }
}

#[test]
fn a_live_stream_that_has_not_ended_is_unavailable_and_never_waited_for() {
    for status in ["is_live", "is_upcoming"] {
        let visit = Visit::new([altered(|answer| answer["live_status"] = json!(status))]);

        assert_eq!(visit.fetch(LINK).unwrap_err(), no_answer(0), "{status}");
        let stages = visit.stages();
        assert_eq!(stages.len(), 1);
        assert!(!arguments(&stages[0]).contains(&"--wait-for-video"));
    }
    for status in [json!("was_live"), json!("post_live"), Value::Null] {
        let ended = altered(|answer| answer["live_status"] = status);

        let fetched = Visit::new([ended, captions("by-hand.json3")]).fetch(LINK);

        assert_eq!(fetched.unwrap().source, BY_A_PERSON);
    }
}

#[test]
fn a_video_with_no_time_of_day_still_has_its_date() {
    let rows = [
        (Value::Null, json!("20260920"), Some("2026-09-20")),
        (json!(1_790_000_000), json!("20260920"), Some("2026-09-21")),
        (Value::Null, json!("yesterday"), None),
        (Value::Null, Value::Null, None),
    ];
    for (timestamp, day, published) in rows {
        let first = altered(|answer| {
            answer["timestamp"] = timestamp;
            answer["upload_date"] = day;
        });

        let fetched = Visit::new([first, captions("by-hand.json3")]).fetch(LINK);

        let given = fetched.unwrap().published;
        assert_eq!(given.as_ref().map(Line::as_str), published);
    }
}

#[test]
fn a_chapter_past_the_hour_says_the_hour() {
    let chapters = json!([
        {"start_time": 0, "title": "Start"},
        {"start_time": 599.9, "title": "Nearly ten"},
        {"start_time": 3723.0, "title": "Past the hour"},
        {"start_time": 36000, "title": "Ten hours"},
    ]);
    let first = altered(|answer| answer["chapters"] = chapters);

    let fetched = Visit::new([first, captions("by-hand.json3")]).fetch(LINK);

    let text = fetched.unwrap().text;
    let shown = "Chapters:\n0:00 Start\n9:59 Nearly ten\n1:02:03 Past the hour\n10:00:00 Ten hours";
    assert!(text.as_str().contains(shown), "{}", text.as_str());
}

#[test]
fn a_video_with_no_words_at_all_says_why_there_is_no_text() {
    let wordless = || {
        uncaptioned(|answer| {
            for name in ["title", "description", "chapters"] {
                answer[name] = Value::Null;
            }
        })
    };
    let limited = [wordless(), failing("ERROR: HTTP Error 429")];
    let no_speech = [wordless()].into_iter().chain(heard(83, ""));
    let rows = [
        (Visit::new(limited), Failure::RateLimit { host: youtube() }),
        (Visit::new(no_speech), Failure::NothingReadable),
        (
            Visit::on(Machine::without_pin(&WHISPER), [wordless()]),
            Failure::MissingTool {
                kind: Kind::Video,
                tool: Tool {
                    name: "whisper-cli",
                    installable: true,
                },
            },
        ),
    ];
    for (visit, why) in rows {
        assert_eq!(visit.fetch(LINK).unwrap_err(), why);
    }

    let spoken = Visit::new([wordless()].into_iter().chain(heard(83, SPOKEN)));
    let fetched = spoken.fetch(LINK).unwrap();
    assert_eq!(fetched.text.as_str(), format!("Transcript:\n{HEARD}"));
    assert_eq!(fetched.title, None);
}

#[test]
fn nothing_is_asked_for_another_kind_or_without_yt_dlp_node_or_the_sandbox() {
    let missing_tool = |name, installable| Failure::MissingTool {
        kind: Kind::Video,
        tool: Tool { name, installable },
    };
    let no_sandbox = Failure::NoSandboxHere { os: "macos" };
    let mut unconfined = Visit::new([]);
    unconfined.machine.runner = FakeRunner::unavailable(no_sandbox.clone());
    let rows = [
        (
            Visit::new([]),
            "https://example.org/a-page",
            Failure::KindNotRead(Kind::Web),
        ),
        (
            Visit::on(Machine::without_pin(&YT_DLP), []),
            LINK,
            missing_tool("yt-dlp", true),
        ),
        (
            Visit::on(Machine::without(&["bin/node"]), []),
            LINK,
            missing_tool("Node", false),
        ),
        (unconfined, LINK, no_sandbox),
    ];
    for (visit, link, why) in rows {
        assert_eq!(visit.fetch(link).unwrap_err(), why);
        assert_eq!(visit.stages().len(), 0);
    }
}

#[test]
fn a_videos_frames_come_as_a_reels_do_with_node_given_to_both_runs_of_yt_dlp() {
    let visit = Visit::new([
        answer(),
        downloaded(),
        still(4, 2, [200, 30, 10]),
        still(3, 5, [10, 40, 220]),
    ]);

    let fetched = look(&visit, 1, at("0:21,0:02")).unwrap();

    assert_eq!(fetched.text.as_str(), "Frames at:\n0:02\n0:21");
    assert_eq!(fetched.source, "yt-dlp frames");
    assert_eq!(fetched.kind, Kind::Video);
    assert_eq!(fetched.link.address(), ADDRESS);
    assert_eq!(
        fetched.title.as_ref().unwrap().as_str(),
        "Fold a paper boat"
    );
    assert_eq!(
        fetched.author.as_ref().unwrap().as_str(),
        "The Folding Table"
    );
    assert_eq!(fetched.published.as_ref().unwrap().as_str(), "2026-09-21");
    let shown = fetched.images.iter().map(|image| image.shows.to_string());
    assert_eq!(
        shown.collect::<Vec<_>>(),
        ["frame at 0:02", "frame at 0:21"]
    );
    assert_eq!(missing(&fetched), [""; 0]);
    let hosts = fetched.hosts.iter().map(Host::as_str).collect::<Vec<_>>();
    assert_eq!(
        hosts,
        ["www.youtube.com", "rr1---sn-invented.googlevideo.com"]
    );
    assert_eq!(fetched.tools["yt-dlp"].as_str(), "2026.12.06");

    let stages = visit.stages();
    assert_eq!(programs(&stages), ["yt-dlp", "yt-dlp", "ffmpeg", "ffmpeg"]);
    let flags = [
        YT_DLP_FLAGS.as_slice(),
        &["--js-runtimes", "node:/opt/node"],
    ]
    .concat();
    assert_eq!(
        arguments(&stages[0]),
        [flags.as_slice(), &["-J", "--", ADDRESS]].concat()
    );
    assert_eq!(
        arguments(&stages[1]),
        [
            flags.as_slice(),
            &[
                "--load-info-json",
                "-",
                "-f",
                "bv*[filesize<?250M]",
                "-S",
                "res:1080",
                "--abort-on-error",
                "--playlist-items",
                "1",
                "--max-filesize",
                "262144000",
                "--fixup",
                "never",
                "-o",
                "video",
            ],
        ]
        .concat()
    );
    assert_eq!(stages[1].limit, Duration::from_secs(300));
    let node = ReadOnly {
        from: visit.machine.at("bin/node"),
        to: "/opt/node".into(),
    };
    for stage in &stages[..2] {
        assert!(stage.read_only.contains(&node), "{:?}", stage.read_only);
    }
    let given: Value = serde_json::from_slice(&stages[1].input).unwrap();
    assert_eq!(given["webpage_url"], ADDRESS);
    assert_eq!(value_of(&stages[2], "-ss"), "2");
    assert_eq!(value_of(&stages[3], "-ss"), "21");
}

#[test]
fn a_videos_picture_changes_are_measured_on_its_small_copy() {
    let visit = Visit::new([
        answer(),
        downloaded(),
        readings(50, "0.000000", &[(13, "0.013625"), (28, "0.983625")]),
    ]);

    let fetched = look(&visit, 1, Look::Changes).unwrap();

    assert_eq!(
        fetched.text.as_str(),
        "The picture changes at:\n0:00\n0:03\n0:06"
    );
    assert_eq!(fetched.source, "yt-dlp changes");
    assert_eq!(fetched.images, []);
    let stages = visit.stages();
    assert_eq!(programs(&stages), ["yt-dlp", "yt-dlp", "ffmpeg"]);
    assert_eq!(value_of(&stages[1], "-S"), "res:360");
}

#[test]
fn a_live_stream_that_has_not_ended_gives_no_frame_and_no_download() {
    for status in ["is_live", "is_upcoming"] {
        for asked in [at("0:01"), Look::Changes] {
            let visit = Visit::new([altered(|answer| answer["live_status"] = json!(status))]);

            let failure = look(&visit, 1, asked).unwrap_err();

            assert_eq!(
                failure,
                Failure::NoUsableAnswer {
                    host: Host::parse("www.youtube.com").unwrap(),
                    tool: "yt-dlp",
                    code: 0,
                }
            );
            assert_eq!(failure.reason().class(), Class::Unavailable);
            assert_eq!(programs(&visit.stages()), ["yt-dlp"], "{status}");
        }
    }
}

#[test]
fn a_video_has_one_video_to_look_at() {
    let visit = Visit::new([answer()]);

    let failure = look(&visit, 2, at("0:01")).unwrap_err();

    assert_eq!(
        failure.to_string(),
        "this link has one video, so there is no video 2"
    );
    assert_eq!(failure.reason().class(), Class::Refused);
    assert_eq!(programs(&visit.stages()), ["yt-dlp"]);
}

#[test]
fn a_look_at_a_video_needs_ffmpeg_and_node_before_anything_is_asked() {
    let missing_tool = |name| Failure::MissingTool {
        kind: Kind::Video,
        tool: Tool {
            name,
            installable: false,
        },
    };
    for (gone, why) in [
        ("system/ffmpeg", missing_tool("ffmpeg")),
        ("bin/node", missing_tool("Node")),
    ] {
        let visit = Visit::on(Machine::without(&[gone]), []);

        assert_eq!(look(&visit, 1, at("0:01")).unwrap_err(), why);
        assert_eq!(look(&visit, 1, Look::Changes).unwrap_err(), why);
        assert_eq!(visit.stages(), []);
    }
}

#[test]
fn a_video_that_cannot_be_downloaded_fails_as_its_download_did() {
    let visit = Visit::new([
        answer(),
        failing("ERROR: [youtube] -Paperboat1: Sign in to confirm you're not a bot"),
    ]);

    let failure = look(&visit, 1, at("0:01")).unwrap_err();

    assert_eq!(
        failure,
        Failure::RateLimit {
            host: Host::parse("www.youtube.com").unwrap()
        }
    );
    assert_eq!(programs(&visit.stages()), ["yt-dlp", "yt-dlp"]);
}

struct Videos;

impl Subject for Videos {
    type Fetcher = Visit;

    fn link() -> Link {
        Link::parse(LINK).unwrap()
    }

    fn fetcher(scene: Scene) -> Visit {
        match scene {
            Scene::Readable => Visit::new([answer(), captions("by-hand.json3")]),
            Scene::Looked => Visit::new([
                answer(),
                downloaded(),
                still(2, 1, [1, 2, 3]),
                still(1, 2, [4, 5, 6]),
            ]),
            Scene::Changed => Visit::new([answer(), downloaded(), readings(10, "0", &[])]),
            Scene::Empty => Visit::new([uncaptioned(|answer| {
                for name in ["title", "description", "chapters", "formats"] {
                    answer[name] = Value::Null;
                }
            })]),
            Scene::LoginWall => Visit::new([failing("ERROR: [youtube] This video is private")]),
            Scene::PrivateAddress => Visit::new([answer().refusing("10.0.0.1")]),
            Scene::MissingTool => Visit::on(Machine::without_pin(&YT_DLP), []),
            Scene::Hostile => {
                let first = altered(|answer| {
                    for name in ["title", "channel", "uploader", "id", "language"] {
                        answer[name] = HOSTILE_TITLE.into();
                    }
                    answer["description"] = HOSTILE_TEXT.into();
                    answer["chapters"][0]["title"] = HOSTILE_TITLE.into();
                    answer["formats"][0]["format_id"] = HOSTILE_TITLE.into();
                    answer["subtitles"] = json!({ HOSTILE_TITLE: track(HOSTILE_TITLE) });
                });
                let words = json!({"events": [{"segs": [{"utf8": HOSTILE_TEXT}]}]});
                let captions =
                    Recorded::printing("").leaving("captions.chosen.json3", words.to_string());
                Visit::new([first, captions])
            }
        }
    }

    fn arguments(visit: &Visit) -> Vec<String> {
        let stages = visit.stages();
        assert_eq!(stages.len(), 2);
        stages
            .iter()
            .flat_map(arguments)
            .map(str::to_owned)
            .collect()
    }
}

team_fetch::contract_suite!(Videos);
