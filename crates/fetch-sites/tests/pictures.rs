#![cfg(test)]

mod common;

use std::fs;
use std::io::Cursor;
use std::path::Path;
use std::sync::Mutex;
use std::time::Duration;

use common::{Machine, arguments, converted, missing, probed, programs, spoken, still, value_of};
use fetch_sites::curl::AS_CHROME;
use fetch_sites::fake::{FakeRunner, Recorded};
use fetch_sites::hosts::Reach;
use fetch_sites::reel::Reel;
use fetch_sites::stage::{Ending, Ran, Runner, Stage};
use serde_json::{Value, json};
use team_clock::{Clock, FakeClock, Timestamp};
use team_fetch::failure::Failure;
use team_fetch::fetcher::Fetcher;
use team_fetch::link::{Host, Kind, Link};
use team_fetch::record::Fetched;

const PHOTO: &str = "https://www.instagram.com/p/Cinvented03/";
const PHOTOS: &str = "https://www.instagram.com/p/Cinvented05/";
const POST: &str = "https://www.instagram.com/p/Cinvented04/";
const CAPTION: &str = "How to fold a paper lantern in four steps.\n\n1. Fold the sheet in half.\n2. Cut the slits.\n3. Roll it.\n4. Glue the handle.";
const CDN: &str = "scontent-a.cdninstagram.com";
const START: i64 = 1_790_000_000;
const RED: [u8; 3] = [200, 30, 10];
const BLUE: [u8; 3] = [10, 40, 220];
const GREEN: [u8; 3] = [20, 180, 60];
const NO_CAPTION: &str = "The post has no caption.";

struct Visit {
    machine: Machine,
    clock: FakeClock,
    asked: Mutex<Vec<i64>>,
}

impl Runner for Visit {
    fn ready(&self) -> Result<(), Failure> {
        self.machine.runner.ready()
    }

    fn run(&self, stage: &Stage, work: &Path) -> Result<Ran, Failure> {
        if stage.network.is_some() {
            let at = self.clock.now().as_second() - START;
            self.asked.lock().unwrap().push(at);
        }
        self.clock.advance(Duration::from_secs(2));
        self.machine.runner.run(stage, work)
    }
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
            clock: FakeClock::new(Timestamp::from_second(START).unwrap()),
            asked: Mutex::default(),
        }
    }

    fn fetch(&self, link: &str) -> Result<Fetched, Failure> {
        let work = tempfile::tempdir().unwrap();
        let reel = Reel::new(
            &self.machine.platform,
            self,
            &self.clock,
            self.machine.capabilities(),
            work.path(),
        );
        reel.fetch(&Link::parse(link)?)
    }

    fn stages(&self) -> Vec<Stage> {
        self.machine.runner.stages()
    }

    fn asked_for(&self) -> Vec<String> {
        let stages = self.stages();
        let curls = stages
            .iter()
            .filter(|stage| stage.program.ends_with("curl"));
        curls
            .map(|stage| arguments(stage).last().unwrap().to_string())
            .collect()
    }
}

fn recorded(name: &str) -> Value {
    let fixtures = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/reel");
    serde_json::from_str(&fs::read_to_string(fixtures.join(name)).unwrap()).unwrap()
}

fn copy(place: usize, size: &str) -> String {
    format!(
        "https://{CDN}/v/t51.2885-15/slide-{place}-{size}.jpg?stp=dst-jpg_e35&_nc_ht={CDN}&oh=made-up"
    )
}

fn copies(place: usize) -> Value {
    json!([
        { "url": copy(place, "150"), "width": 150, "height": 150 },
        { "url": copy(place, "1080"), "width": 1080, "height": 1350 },
        { "url": copy(place, "640"), "width": 640, "height": 800 }
    ])
}

fn slide(place: usize, thumbnails: Value) -> Value {
    let mut entry = recorded("photos.json")["entries"][0].clone();
    entry["id"] = format!("2000000{place:04}").into();
    entry["playlist_index"] = place.into();
    entry["thumbnails"] = thumbnails;
    entry
}

fn slides(count: usize) -> Vec<Value> {
    (1..=count)
        .map(|place| slide(place, copies(place)))
        .collect()
}

fn post_of(entries: Vec<Value>) -> Recorded {
    let mut answer = recorded("photos.json");
    answer["entries"] = entries.into();
    Recorded::printing(answer.to_string()).reaching("www.instagram.com")
}

fn wordless(entries: Vec<Value>) -> Recorded {
    let mut answer = recorded("photos.json");
    answer["entries"] = entries.into();
    answer["description"] = Value::Null;
    Recorded::printing(answer.to_string()).reaching("www.instagram.com")
}

fn picture(place: usize) -> Recorded {
    Recorded::printing("200")
        .leaving(format!("picture-{place}"), "a site's own picture bytes")
        .reaching(CDN)
}

fn answered(status: &str, code: i32) -> Recorded {
    Recorded::printing(status).exiting(code).reaching(CDN)
}

fn shown(fetched: &Fetched) -> Vec<String> {
    let shown = fetched.images.iter().map(|image| image.shows.to_string());
    shown.collect()
}

fn decoded(png: &[u8]) -> (u32, u32, Vec<u8>) {
    let mut reader = png::Decoder::new(Cursor::new(png)).read_info().unwrap();
    let mut pixels = vec![0; reader.output_buffer_size().unwrap()];
    let frame = reader.next_frame(&mut pixels).unwrap();
    pixels.truncate(frame.buffer_size());
    (frame.width, frame.height, pixels)
}

fn cdn() -> Host {
    Host::parse(CDN).unwrap()
}

#[test]
fn a_post_of_three_photos_gives_each_picture_in_order_and_asks_instagram_for_the_post_once() {
    let visit = Visit::new([
        post_of(slides(3)),
        picture(1),
        still(4, 5, RED),
        picture(2),
        still(3, 2, BLUE),
        picture(3),
        still(2, 2, GREEN),
    ]);

    let fetched = visit.fetch(PHOTOS).unwrap();

    assert_eq!(fetched.text.as_str(), CAPTION);
    assert_eq!(fetched.source, "yt-dlp pictures");
    assert_eq!(missing(&fetched), [""; 0]);
    assert_eq!(
        shown(&fetched),
        ["picture 1 of 3", "picture 2 of 3", "picture 3 of 3"]
    );
    let pixels = fetched.images.iter().map(|image| decoded(&image.png));
    assert_eq!(
        pixels.collect::<Vec<_>>(),
        [
            (4, 5, RED.repeat(20)),
            (3, 2, BLUE.repeat(6)),
            (2, 2, GREEN.repeat(4)),
        ]
    );
    let hosts = fetched.hosts.iter().map(Host::as_str);
    assert_eq!(hosts.collect::<Vec<_>>(), ["www.instagram.com", CDN]);

    let stages = visit.stages();
    assert_eq!(
        programs(&stages),
        [
            "yt-dlp", "curl", "ffmpeg", "curl", "ffmpeg", "curl", "ffmpeg"
        ]
    );
    let answers = stages
        .iter()
        .filter(|stage| arguments(stage).contains(&"-J"));
    assert_eq!(answers.count(), 1, "Instagram is asked for the post once");
    assert_eq!(*visit.asked.lock().unwrap(), [0, 7, 14, 21]);

    assert_eq!(
        arguments(&stages[1]),
        [
            "-q",
            "--globoff",
            "--silent",
            "--show-error",
            "--proxy",
            "http://127.0.0.1:3128",
            "--connect-timeout",
            "20",
            "--user-agent",
            AS_CHROME,
            "--proto",
            "=https",
            "--max-filesize",
            "20971520",
            "--referer",
            "https://www.instagram.com/",
            "--fail",
            "--output",
            "picture-1",
            "--write-out",
            "%{http_code}",
            "--",
            &copy(1, "1080"),
        ]
    );
    assert_eq!(stages[1].network, Some(Reach::of(Kind::Reel)));
    assert_eq!(stages[1].limit, Duration::from_secs(60));
    assert!(
        !arguments(&stages[1])
            .iter()
            .any(|arg| arg.contains("location")),
        "no redirect is followed"
    );

    assert_eq!(
        arguments(&stages[2]),
        [
            "-nostdin",
            "-v",
            "error",
            "-protocol_whitelist",
            "file",
            "-i",
            "picture-1",
            "-map",
            "0:v:0",
            "-frames:v",
            "1",
            "-vf",
            "scale=w='min(iw,1920)':h='min(ih,1920)':force_original_aspect_ratio=decrease",
            "-pix_fmt",
            "rgb24",
            "-c:v",
            "ppm",
            "-f",
            "image2pipe",
            "-",
        ]
    );
    assert_eq!(stages[2].network, None);
    assert_eq!(stages[2].limit, Duration::from_secs(60));
    assert_eq!(value_of(&stages[4], "-i"), "picture-2");
    assert_eq!(value_of(&stages[5], "--output"), "picture-3");
}

#[test]
fn a_post_of_one_photo_reads_the_picture_its_answer_lists_for_itself() {
    let mut answer = recorded("photo.json");
    answer["thumbnails"] = copies(1);
    let visit = Visit::new([
        Recorded::printing(answer.to_string()).reaching("www.instagram.com"),
        picture(1),
        still(2, 2, RED),
    ]);

    let fetched = visit.fetch(PHOTO).unwrap();

    assert_eq!(shown(&fetched), ["picture 1 of 1"]);
    assert_eq!(fetched.source, "yt-dlp pictures");
    assert_eq!(visit.asked_for(), [copy(1, "1080")]);
}

#[test]
fn each_picture_is_the_largest_copy_listed_and_the_last_when_none_says_its_size() {
    let no_size = json!([
        { "url": copy(2, "first") },
        { "url": copy(2, "middle"), "width": 1080 },
        { "url": copy(2, "last") }
    ]);
    let partly = json!([
        { "url": copy(3, "unsized") },
        { "url": copy(3, "wide"), "width": 1440, "height": 600 },
        { "url": copy(3, "tall"), "width": 1080, "height": 1440 },
        { "url": copy(3, "small"), "width": 320, "height": 400 },
        { "url": 7, "width": 4000, "height": 4000 }
    ]);
    let visit = Visit::new([
        post_of(vec![
            slide(1, copies(1)),
            slide(2, no_size),
            slide(3, partly),
        ]),
        picture(1),
        still(2, 2, RED),
        picture(2),
        still(2, 2, RED),
        picture(3),
        still(2, 2, RED),
    ]);

    visit.fetch(PHOTOS).unwrap();

    assert_eq!(
        visit.asked_for(),
        [copy(1, "1080"), copy(2, "last"), copy(3, "tall")]
    );
}

#[test]
fn an_address_not_https_or_outside_instagrams_hosts_is_never_asked_for_and_is_counted() {
    let only = |address: Value| json!([{ "url": address, "width": 1080, "height": 1350 }]);
    let visit = Visit::new([
        post_of(vec![
            slide(1, only(copy(1, "1080").replace("https:", "http:").into())),
            slide(2, only("https://example.org/slide-2.jpg".into())),
            slide(3, only("not an address".into())),
            slide(4, json!([])),
            slide(5, Value::Null),
            slide(6, copies(6)),
        ]),
        picture(6),
        still(2, 2, RED),
    ]);

    let fetched = visit.fetch(PHOTOS).unwrap();

    assert_eq!(visit.asked_for(), [copy(6, "1080")]);
    assert_eq!(shown(&fetched), ["picture 6 of 6"]);
    assert_eq!(
        missing(&fetched),
        ["5 of the post's 6 pictures were not read"]
    );
}

#[test]
fn a_private_address_among_the_pictures_decides_the_fetchs_failure() {
    for (address, host) in [
        ("https://127.0.0.1/slide.jpg", "127.0.0.1"),
        ("https://printer.local/slide.jpg", "printer.local"),
    ] {
        let private = json!([{ "url": address, "width": 1080, "height": 1350 }]);
        let visit = Visit::new([post_of(vec![slide(1, copies(1)), slide(2, private)])]);

        let failure = visit.fetch(PHOTOS).unwrap_err();

        let (Ok(host) | Err(Failure::PrivateAddress { host })) = Host::parse(host) else {
            panic!("{host} is a host");
        };
        assert_eq!(failure, Failure::PrivateAddress { host });
        assert_eq!(programs(&visit.stages()), ["yt-dlp"], "nothing is asked");
    }

    let resolved_private = Visit::new([post_of(slides(2)), picture(1).refusing(CDN)]);
    assert_eq!(
        resolved_private.fetch(PHOTOS).unwrap_err(),
        Failure::PrivateAddress { host: cdn() }
    );
    assert_eq!(programs(&resolved_private.stages()), ["yt-dlp", "curl"]);
}

#[test]
fn a_picture_that_fails_or_that_ffmpeg_cannot_read_is_left_out_and_counted() {
    let bad_header = Recorded::printing("P6\n2 2\n255\nshort");
    let over_size = Recorded::printing("200")
        .leaving_length("picture-2", 20 * 1024 * 1024 + 1)
        .reaching(CDN);
    let fails: [(&str, Vec<Recorded>); 7] = [
        ("not found", vec![answered("404", 22)]),
        (
            "a redirect",
            vec![answered("302", 0).leaving("picture-2", "<html>moved</html>")],
        ),
        ("over time", vec![answered("", 0).ending(Ending::OverTime)]),
        ("over the size", vec![over_size]),
        (
            "ffmpeg fails",
            vec![picture(2), Recorded::printing("").exiting(1)],
        ),
        (
            "ffmpeg prints nothing",
            vec![picture(2), Recorded::printing("")],
        ),
        ("no right PPM", vec![picture(2), bad_header]),
    ];
    for (why, second) in fails {
        let answers = [post_of(slides(3)), picture(1), still(2, 2, RED)]
            .into_iter()
            .chain(second)
            .chain([picture(3), still(2, 2, BLUE)]);
        let visit = Visit::new(answers);

        let fetched = visit.fetch(PHOTOS).unwrap();

        assert_eq!(
            shown(&fetched),
            ["picture 1 of 3", "picture 3 of 3"],
            "{why}"
        );
        assert_eq!(
            missing(&fetched),
            ["1 of the post's 3 pictures was not read"],
            "{why}"
        );
        assert_eq!(fetched.source, "yt-dlp pictures", "{why}");
    }

    let two_lost = Visit::new([
        post_of(slides(3)),
        answered("404", 22),
        picture(2),
        still(2, 2, RED),
        answered("500", 22),
    ]);
    let fetched = two_lost.fetch(PHOTOS).unwrap();
    assert_eq!(shown(&fetched), ["picture 2 of 3"]);
    assert_eq!(
        missing(&fetched),
        ["2 of the post's 3 pictures were not read"]
    );

    let none_had = Visit::new([
        post_of(slides(3)),
        answered("404", 22),
        answered("404", 22),
        answered("404", 22),
    ]);
    let fetched = none_had.fetch(PHOTOS).unwrap();
    assert_eq!(fetched.text.as_str(), CAPTION);
    assert_eq!(fetched.source, "yt-dlp caption");
    assert_eq!(missing(&fetched), ["the post's 3 pictures were not read"]);
    assert_eq!(fetched.images, []);
}

#[test]
fn a_login_wall_or_a_rate_limit_ends_the_asking_and_keeps_the_pictures_had() {
    for status in ["401", "407", "429"] {
        let visit = Visit::new([
            post_of(slides(3)),
            picture(1),
            still(2, 2, RED),
            answered(status, 22),
        ]);

        let fetched = visit.fetch(PHOTOS).unwrap();

        assert_eq!(shown(&fetched), ["picture 1 of 3"], "{status}");
        assert_eq!(
            missing(&fetched),
            ["2 of the post's 3 pictures were not read"],
            "{status}"
        );
        assert_eq!(
            programs(&visit.stages()),
            ["yt-dlp", "curl", "ffmpeg", "curl"],
            "{status}"
        );
    }
}

#[test]
fn a_post_of_21_photos_gives_the_first_20_and_says_so() {
    let answers = (1..=20).flat_map(|place| [picture(place), still(2, 2, RED)]);
    let visit = Visit::new([post_of(slides(21))].into_iter().chain(answers));

    let fetched = visit.fetch(PHOTOS).unwrap();

    assert_eq!(fetched.images.len(), 20);
    assert_eq!(shown(&fetched)[19], "picture 20 of 21");
    assert_eq!(
        missing(&fetched),
        ["the post has 21 pictures, and only the first 20 are read"]
    );
    assert_eq!(
        fetched
            .missing
            .iter()
            .map(|part| part.name())
            .collect::<Vec<_>>(),
        ["picture_limit"]
    );
    assert_eq!(visit.asked_for().len(), 20);
    assert!(!visit.asked_for().contains(&copy(21, "1080")));

    let some_lost = (1..=20).flat_map(|place| match place {
        3 => vec![answered("404", 22)],
        _ => vec![picture(place), still(2, 2, RED)],
    });
    let visit = Visit::new([post_of(slides(24))].into_iter().chain(some_lost));
    let fetched = visit.fetch(PHOTOS).unwrap();
    assert_eq!(
        missing(&fetched),
        [
            "1 of the post's 24 pictures was not read",
            "the post has 24 pictures, and only the first 20 are read",
        ]
    );
}

#[test]
fn a_post_of_photos_and_videos_gives_the_transcripts_and_the_photos() {
    let mut answer = recorded("several.json");
    answer["entries"][1]["thumbnails"] = copies(2);
    let visit = Visit::new([
        Recorded::printing(answer.to_string()).reaching("www.instagram.com"),
        Recorded::printing("")
            .leaving("audio-1", "sound")
            .reaching(CDN),
        probed(),
        Recorded::printing("")
            .leaving("audio-2", "sound")
            .reaching(CDN),
        probed(),
        converted(1, 12),
        converted(2, 20),
        spoken("[00:00:01.200 --> 00:00:02.000]  Fold the sheet.\n"),
        spoken("[00:00:03.900 --> 00:00:05.000]  Glue the handle.\n"),
        picture(1),
        still(2, 2, RED),
    ]);

    let fetched = visit.fetch(POST).unwrap();

    assert_eq!(
        fetched.text.as_str(),
        format!(
            "{CAPTION}\n\nTranscript of video 1:\n0:01 Fold the sheet.\n\nTranscript of video 2:\n0:03 Glue the handle."
        )
    );
    assert_eq!(fetched.source, "yt-dlp audio");
    assert_eq!(shown(&fetched), ["picture 1 of 1"]);
    assert_eq!(missing(&fetched), [""; 0]);
    assert_eq!(visit.asked_for(), [copy(2, "1080")]);
}

#[test]
fn a_post_with_no_caption_gives_its_pictures_and_says_it_has_no_caption() {
    let visit = Visit::new([
        wordless(slides(2)),
        picture(1),
        still(2, 2, RED),
        picture(2),
        still(2, 2, RED),
    ]);
    let fetched = visit.fetch(PHOTOS).unwrap();
    assert_eq!(fetched.text.as_str(), NO_CAPTION);
    assert_eq!(fetched.source, "yt-dlp pictures");
    assert_eq!(shown(&fetched), ["picture 1 of 2", "picture 2 of 2"]);

    let none_had = Visit::new([
        wordless(slides(2)),
        answered("404", 22),
        answered("404", 22),
    ]);
    assert_eq!(
        none_had.fetch(PHOTOS).unwrap_err(),
        Failure::NothingReadable
    );

    for (status, why) in [
        ("401", Failure::LoginWall { host: cdn() }),
        ("429", Failure::RateLimit { host: cdn() }),
    ] {
        let turned_away = Visit::new([wordless(slides(2)), answered(status, 22)]);
        assert_eq!(turned_away.fetch(PHOTOS).unwrap_err(), why, "{status}");
    }
}

#[test]
fn without_ffmpeg_no_picture_is_asked_for_and_the_missing_line_says_so() {
    let visit = Visit::on(Machine::without(&["system/ffmpeg"]), [post_of(slides(3))]);

    let fetched = visit.fetch(PHOTOS).unwrap();

    assert_eq!(fetched.text.as_str(), CAPTION);
    assert_eq!(fetched.source, "yt-dlp caption");
    assert_eq!(missing(&fetched), ["the post's 3 pictures were not read"]);
    assert_eq!(programs(&visit.stages()), ["yt-dlp"]);
}

#[test]
fn a_wall_met_at_the_audio_asks_for_no_picture() {
    let mut answer = recorded("several.json");
    answer["entries"][1]["thumbnails"] = copies(2);
    let wall = "ERROR: [Instagram] Cinvented04: Requested content is not available, rate-limit reached or login required. Use --cookies";
    let visit = Visit::new([
        Recorded::printing(answer.to_string()).reaching("www.instagram.com"),
        Recorded::printing("null\n").exiting(1).saying(wall),
    ]);

    let fetched = visit.fetch(POST).unwrap();

    assert_eq!(
        missing(&fetched),
        [
            "no whole transcript: some audio could not be had or written down",
            "the post's picture was not read",
        ]
    );
    assert_eq!(programs(&visit.stages()), ["yt-dlp", "yt-dlp"]);
}
