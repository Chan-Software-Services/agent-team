#![cfg(test)]

mod common;

use std::fs;
use std::num::NonZeroUsize;
use std::path::Path;
use std::sync::Mutex;
use std::thread;
use std::time::Duration;

use common::{
    HEARD, Machine, SPOKEN, YT_DLP_FLAGS, arguments, converted, missing, probed, programs,
    readings, spoken, still, value_of,
};
use fetch_sites::fake::{FakeRunner, Recorded};
use fetch_sites::hosts::Reach;
use fetch_sites::pins::{WHISPER, YT_DLP};
use fetch_sites::reel::Reel;
use fetch_sites::stage::{Ending, Ran, Runner, Stage};
use serde_json::{Value, json};
use team_clock::{Clock, FakeClock, Timestamp};
use team_fetch::contract::{HOSTILE_TEXT, HOSTILE_TITLE, Scene, Subject};
use team_fetch::failure::{ChromeWas, Failure, Tool};
use team_fetch::fetcher::{Capability, Fetcher};
use team_fetch::link::{Host, Kind, Link};
use team_fetch::moment::Look;
use team_fetch::record::Fetched;
use team_platform::Platform;

const REEL: &str = "https://www.instagram.com/reel/Cinvented01/?igsh=abc";
const POST: &str = "https://www.instagram.com/p/Cinvented04/";
const CAPTION: &str = "How to fold a paper lantern in four steps.\n\n1. Fold the sheet in half.\n2. Cut the slits.\n3. Roll it.\n4. Glue the handle.";

const FOLD: &str = "[00:00:01.200 --> 00:00:02.000]  Fold the sheet.\n";
const GLUE: &str = "[00:00:03.900 --> 00:00:05.000]  Glue the handle.\n";

const START: i64 = 1_790_000_000;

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
        Fetcher::fetch(self, &Link::parse(link)?)
    }

    fn adapter<'a>(&'a self, work: &'a Path) -> Reel<'a> {
        Reel::new(
            &self.machine.platform,
            self,
            &self.clock,
            self.machine.capabilities(),
            work,
        )
    }

    fn stages(&self) -> Vec<Stage> {
        self.machine.runner.stages()
    }
}

fn recorded(name: &str) -> String {
    let fixtures = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/reel");
    fs::read_to_string(fixtures.join(name)).unwrap()
}

fn answer(name: &str) -> Recorded {
    Recorded::printing(recorded(name)).reaching("www.instagram.com")
}

fn altered(name: &str, alter: impl FnOnce(&mut Value)) -> Recorded {
    let mut answer = serde_json::from_str(&recorded(name)).unwrap();
    alter(&mut answer);
    Recorded::printing(answer.to_string()).reaching("www.instagram.com")
}

fn audio(number: usize) -> Recorded {
    Recorded::printing("")
        .leaving(format!("audio-{number}"), "sound")
        .reaching("scontent-a.cdninstagram.com")
}

const NO_SOUND: &str = "no transcript: the site gave no sound, so this is the caption alone";
const TOO_LONG: &str = "no transcript: it is longer than 60 minutes";
const NO_AUDIO: &str = "no whole transcript: some audio could not be had or written down";

fn caption_alone(visit: &Visit, link: &str, why: &str, ran: &[&str]) {
    caption_saying(visit, link, &[why], ran);
}

fn caption_saying(visit: &Visit, link: &str, said: &[&str], ran: &[&str]) {
    let fetched = visit.fetch(link).unwrap();
    assert_eq!(fetched.text.as_str(), CAPTION, "{said:?}");
    assert_eq!(missing(&fetched), said);
    assert_eq!(fetched.source, "yt-dlp caption");
    assert_eq!(programs(&visit.stages()), ran, "{said:?}");
}

const AN_HOUR: u64 = 60 * 60;

#[test]
fn a_reel_whose_formats_all_say_no_sound_is_the_caption_alone_and_nothing_is_downloaded() {
    let visit = Visit::new([answer("silent.json")]);

    let fetched = visit.fetch(REEL).unwrap();

    assert_eq!(fetched.text.as_str(), CAPTION);
    assert_eq!(
        missing(&fetched),
        ["no transcript: the site gave no sound, so this is the caption alone"]
    );
    assert_eq!(fetched.source, "yt-dlp caption");
    assert_eq!(fetched.title.unwrap().as_str(), "Video by lantern.kitchen");
    assert_eq!(fetched.author.unwrap().as_str(), "lantern.kitchen");
    assert_eq!(fetched.published.unwrap().as_str(), "2026-09-21");
    assert_eq!(fetched.hosts.len(), 1);
    assert_eq!(fetched.tools["yt-dlp"].as_str(), "2026.12.06");
    assert_eq!(programs(&visit.stages()), ["yt-dlp"]);
}

#[test]
fn a_reel_with_no_time_of_day_still_has_its_date() {
    let reel = altered("silent.json", |answer| {
        answer["timestamp"] = Value::Null;
        answer["upload_date"] = "20260920".into();
    });

    let fetched = Visit::new([reel]).fetch(REEL).unwrap();

    assert_eq!(fetched.published.unwrap().as_str(), "2026-09-20");
}

#[test]
fn a_reel_gives_its_caption_and_its_speech_and_instagram_is_asked_for_it_once() {
    let visit = Visit::new([
        answer("reel.json"),
        audio(1),
        probed(),
        converted(1, 12),
        spoken(SPOKEN),
    ]);

    let fetched = visit.fetch(REEL).unwrap();

    assert_eq!(
        fetched.text.as_str(),
        format!("{CAPTION}\n\nTranscript:\n{HEARD}")
    );
    assert_eq!(missing(&fetched), [""; 0]);
    assert_eq!(fetched.source, "yt-dlp audio");
    let hosts = fetched.hosts.iter().map(|host| host.as_str());
    assert_eq!(
        hosts.collect::<Vec<_>>(),
        ["www.instagram.com", "scontent-a.cdninstagram.com"]
    );
    let tools = fetched
        .tools
        .iter()
        .map(|(name, version)| (*name, version.as_str()));
    assert_eq!(
        tools.collect::<Vec<_>>(),
        [
            ("the speech model", "ggml-small"),
            ("the voice detection model", "ggml-silero-v6.2.0"),
            ("whisper-cli", "b5907"),
            ("yt-dlp", "2026.12.06"),
        ]
    );

    let stages = visit.stages();
    assert_eq!(
        programs(&stages),
        ["yt-dlp", "yt-dlp", "ffprobe", "ffmpeg", "whisper-cli"]
    );
    assert_eq!(
        arguments(&stages[0]),
        [
            YT_DLP_FLAGS.as_slice(),
            &[
                "-J",
                "--ignore-no-formats-error",
                "--",
                "https://www.instagram.com/reel/Cinvented01/",
            ],
        ]
        .concat()
    );
    assert_eq!(
        arguments(&stages[1]),
        [
            YT_DLP_FLAGS.as_slice(),
            &[
                "--load-info-json",
                "-",
                "-f",
                "ba/b[acodec!=?none]",
                "--abort-on-error",
                "--playlist-items",
                "1",
                "--max-filesize",
                "104857600",
                "--fixup",
                "never",
                "-o",
                "audio-1",
            ],
        ]
        .concat()
    );
    let given: Value = serde_json::from_slice(&stages[1].input).unwrap();
    let first: Value = serde_json::from_str(&recorded("reel.json")).unwrap();
    assert_eq!(given["formats"], first["formats"]);
    assert_eq!(
        given["webpage_url"],
        "https://www.instagram.com/reel/Cinvented01/"
    );
    assert_eq!(given.get("original_url"), None);
    assert_eq!(
        stages
            .iter()
            .map(|stage| stage.network.is_some())
            .collect::<Vec<_>>(),
        [true, true, false, false, false]
    );
    let threads = value_of(&stages[4], "-t");
    assert_eq!(
        arguments(&stages[4]),
        [
            "-l",
            "auto",
            "-np",
            "-sns",
            "--vad",
            "-vm",
            "/tools/voice-model",
            "-m",
            "/tools/speech-model",
            "-t",
            threads,
            "-f",
            "audio-1.wav",
        ]
    );
}

fn transcribed(words: &str) -> Result<Fetched, Failure> {
    let visit = Visit::new([
        wordless("reel.json"),
        audio(1),
        probed(),
        converted(1, 12),
        spoken(words),
    ]);
    visit.fetch(REEL)
}

#[test]
fn each_line_of_speech_has_its_time_rounded_down() {
    let words = concat!(
        "[00:00:00.999 --> 00:00:02.000]   Start with a square sheet.  \n",
        "[00:00:59.999 --> 00:01:02.000]Fold it in half.\n",
        "[00:01:00.000 --> 00:01:03.000]  Crease it.\n",
        "[01:02:05.500 --> 01:02:07.000]  Then open it.\n",
    );

    let fetched = transcribed(words).unwrap();

    assert_eq!(
        fetched.text.as_str(),
        "Transcript:\n0:00 Start with a square sheet.\n0:59 Fold it in half.\n1:00 Crease it.\n1:02:05 Then open it."
    );
}

#[test]
fn a_stamp_with_no_words_is_dropped_and_a_line_with_no_stamp_is_kept() {
    let words = concat!(
        "[00:00:01.000 --> 00:00:02.000]   \n",
        "  a line with no stamp  \n",
        "[00:00:04.000 --> 00:00:05.000]  Fold it.\n",
        "[00:00:06.000] not a whole stamp\n",
        "[00:00:07.000 -> 00:00:08.000]  an arrow that is not one\n",
        "[0:00:09.000 --> 00:00:10.000]  an hour of one digit\n",
        "[00:00:11.00 --> 00:00:12.000]  a fraction of two digits\n",
        "[00:60:13.000 --> 00:00:14.000]  sixty minutes\n",
    );

    let fetched = transcribed(words).unwrap();

    assert_eq!(
        fetched.text.as_str(),
        concat!(
            "Transcript:\n",
            "a line with no stamp\n",
            "0:04 Fold it.\n",
            "[00:00:06.000] not a whole stamp\n",
            "[00:00:07.000 -> 00:00:08.000]  an arrow that is not one\n",
            "[0:00:09.000 --> 00:00:10.000]  an hour of one digit\n",
            "[00:00:11.00 --> 00:00:12.000]  a fraction of two digits\n",
            "[00:60:13.000 --> 00:00:14.000]  sixty minutes",
        )
    );
}

#[test]
fn words_that_look_like_a_stamp_after_the_real_one_stay_words() {
    let words =
        "[00:00:03.000 --> 00:00:04.000]  [00:00:09.000 --> 00:00:10.000] is what it printed\n";

    let fetched = transcribed(words).unwrap();

    assert_eq!(
        fetched.text.as_str(),
        "Transcript:\n0:03 [00:00:09.000 --> 00:00:10.000] is what it printed"
    );
}

#[test]
fn sound_with_stamps_and_no_words_is_no_speech() {
    let words = "[00:00:00.000 --> 00:00:02.000]  \n\n[00:00:02.000 --> 00:00:04.000]\n";

    assert_eq!(transcribed(words).unwrap_err(), Failure::NothingReadable);

    let visit = Visit::new([
        answer("reel.json"),
        audio(1),
        probed(),
        converted(1, 12),
        spoken(words),
    ]);
    caption_alone(
        &visit,
        REEL,
        "no speech was found in the audio",
        &["yt-dlp", "yt-dlp", "ffprobe", "ffmpeg", "whisper-cli"],
    );
}

#[test]
fn a_format_that_does_not_say_its_sound_is_downloaded() {
    let visit = Visit::new([
        altered("reel.json", |answer| {
            let formats = answer["formats"].as_array_mut().unwrap();
            formats.remove(0);
            formats[0]["acodec"] = Value::Null;
            formats[1]["acodec"] = json!("none");
        }),
        audio(1),
        probed(),
        converted(1, 12),
        spoken(SPOKEN),
    ]);

    let fetched = visit.fetch(REEL).unwrap();

    assert_eq!(fetched.source, "yt-dlp audio");
}

#[test]
fn a_downloaded_file_with_no_sound_is_the_caption_alone() {
    let visit = Visit::new([answer("reel.json"), audio(1), Recorded::printing("")]);

    caption_alone(&visit, REEL, NO_SOUND, &["yt-dlp", "yt-dlp", "ffprobe"]);
}

#[test]
fn a_download_that_fails_leaves_the_caption() {
    let gone = Recorded::printing("")
        .exiting(1)
        .saying("ERROR: unable to download video data: HTTP Error 404: Not Found\n");
    let slow = Recorded::printing("").ending(Ending::OverTime);
    let endless = Recorded::printing("").ending(Ending::OverBytes);
    let nothing_left = Recorded::printing("");
    let too_large = Recorded::printing("").leaving_length("audio-1", 100 * 1024 * 1024 + 1);
    for download in [gone, slow, endless, nothing_left, too_large] {
        let visit = Visit::new([answer("reel.json"), download]);

        caption_alone(&visit, REEL, NO_AUDIO, &["yt-dlp", "yt-dlp"]);
    }
}

#[test]
fn a_file_no_tool_can_read_leaves_the_caption() {
    let failed = || Recorded::printing("").exiting(1);
    let fetches: [(&[Recorded], &[&str]); 3] = [
        (&[failed()], &["yt-dlp", "yt-dlp", "ffprobe"]),
        (
            &[probed(), failed()],
            &["yt-dlp", "yt-dlp", "ffprobe", "ffmpeg"],
        ),
        (
            &[probed(), converted(1, 12), failed()],
            &["yt-dlp", "yt-dlp", "ffprobe", "ffmpeg", "whisper-cli"],
        ),
    ];
    for (stages, ran) in fetches {
        let before = [answer("reel.json"), audio(1)];
        let visit = Visit::new(before.into_iter().chain(stages.iter().cloned()));

        caption_alone(&visit, REEL, NO_AUDIO, ran);
    }
}

#[test]
fn an_answer_with_no_length_is_measured_by_its_converted_sound() {
    let visit = Visit::new([
        altered("reel.json", |answer| answer["duration"] = Value::Null),
        audio(1),
        probed(),
        converted(1, AN_HOUR),
        spoken(SPOKEN),
    ]);

    let fetched = visit.fetch(REEL).unwrap();

    assert_eq!(fetched.source, "yt-dlp audio");
    let stages = visit.stages();
    assert_eq!(value_of(&stages[3], "-t"), "3601");
    assert_eq!(stages[4].limit.as_secs(), 120 + 2 * AN_HOUR);
}

#[test]
fn sound_over_60_minutes_is_not_transcribed() {
    let visit = Visit::new([
        answer("reel.json"),
        audio(1),
        probed(),
        converted(1, AN_HOUR + 1),
    ]);

    caption_alone(
        &visit,
        REEL,
        TOO_LONG,
        &["yt-dlp", "yt-dlp", "ffprobe", "ffmpeg"],
    );
}

#[test]
fn sound_with_no_speech_in_it_is_the_caption_and_says_so() {
    let visit = Visit::new([
        answer("reel.json"),
        audio(1),
        probed(),
        converted(1, 12),
        spoken("\n \n"),
    ]);

    caption_alone(
        &visit,
        REEL,
        "no speech was found in the audio",
        &["yt-dlp", "yt-dlp", "ffprobe", "ffmpeg", "whisper-cli"],
    );
}

#[test]
fn with_no_speech_tool_no_audio_is_downloaded() {
    let no_whisper = Visit::on(Machine::without_pin(&WHISPER), [answer("reel.json")]);
    let no_tool = "no transcript: the speech tool is not installed";
    caption_alone(&no_whisper, REEL, no_tool, &["yt-dlp"]);

    let silent = Visit::on(Machine::without_pin(&WHISPER), [answer("silent.json")]);
    caption_alone(&silent, REEL, NO_SOUND, &["yt-dlp"]);
}

#[test]
fn instagram_is_asked_at_most_once_in_5_seconds_across_fetches_too() {
    let visit = Visit::new([
        answer("silent.json"),
        answer("reel.json"),
        audio(1),
        Recorded::printing(""),
        answer("silent.json"),
        answer("silent.json"),
    ]);

    visit.fetch(REEL).unwrap();
    visit.fetch(REEL).unwrap();
    assert_eq!(*visit.asked.lock().unwrap(), [0, 7, 14]);

    visit.clock.advance(Duration::from_secs(60));
    visit.fetch(REEL).unwrap();
    assert_eq!(visit.asked.lock().unwrap()[3], 78);

    let an_hour_back = Timestamp::from_second(START - 3600).unwrap();
    visit.clock.set(an_hour_back);
    visit.fetch(REEL).unwrap();
    assert_eq!(visit.asked.lock().unwrap()[4], 5 - 3600);
}

struct Busy {
    visit: Visit,
    running: Mutex<Running>,
}

#[derive(Default)]
struct Running {
    asking: usize,
    speaking: usize,
    asked_at: Vec<i64>,
    spoke: usize,
}

impl Runner for Busy {
    fn ready(&self) -> Result<(), Failure> {
        Ok(())
    }

    fn run(&self, stage: &Stage, work: &Path) -> Result<Ran, Failure> {
        let asks = stage.network.is_some();
        let program = stage.program.file_name().unwrap().to_str().unwrap();
        let speaks = ["ffmpeg", "whisper-cli"].contains(&program);
        {
            let mut running = self.running.lock().unwrap();
            running.asking += usize::from(asks);
            running.speaking += usize::from(speaks);
            running.spoke += usize::from(speaks);
            assert!(running.asking <= 1, "two requests at once");
            assert!(running.speaking <= 1, "two speech stages at once");
            if asks {
                let at = self.visit.clock.now().as_second() - START;
                running.asked_at.push(at);
            }
        }
        thread::sleep(Duration::from_millis(20));
        let recorded = match program {
            "yt-dlp" if arguments(stage).contains(&"-J") => answer("reel.json"),
            "yt-dlp" => audio(1),
            "ffprobe" => probed(),
            "ffmpeg" => converted(1, 12),
            _ => spoken(SPOKEN),
        };
        let ran = FakeRunner::new([recorded]).run(stage, work);
        let mut running = self.running.lock().unwrap();
        running.asking -= usize::from(asks);
        running.speaking -= usize::from(speaks);
        ran
    }
}

#[test]
fn two_fetches_at_once_space_their_requests_and_take_turns_at_the_speech() {
    let busy = Busy {
        visit: Visit::new([]),
        running: Mutex::default(),
    };

    thread::scope(|scope| {
        let fetches = [(); 2].map(|()| {
            scope.spawn(|| {
                let work = tempfile::tempdir().unwrap();
                let machine = &busy.visit.machine;
                let clock = &busy.visit.clock;
                let capabilities = machine.capabilities();
                let reel = Reel::new(&machine.platform, &busy, clock, capabilities, work.path());
                reel.fetch(&Link::parse(REEL).unwrap()).unwrap()
            })
        });
        for fetch in fetches {
            assert_eq!(fetch.join().unwrap().source, "yt-dlp audio");
        }
    });

    let running = busy.running.into_inner().unwrap();
    assert_eq!(running.asked_at, [0, 5, 10, 15]);
    assert_eq!(running.spoke, 4);
}

const PHOTO: &str = "https://www.instagram.com/p/Cinvented03/";
const PHOTOS: &str = "https://www.instagram.com/p/Cinvented05/";

const A_PICTURE: &str = "the post's picture was not read";

#[test]
fn a_post_whose_pictures_list_no_address_is_its_caption_and_says_they_were_not_read() {
    for (link, name, why) in [
        (PHOTO, "photo.json", A_PICTURE),
        (PHOTOS, "photos.json", "the post's 2 pictures were not read"),
    ] {
        let visit = Visit::new([answer(name)]);

        let fetched = visit.fetch(link).unwrap();

        assert_eq!(fetched.text.as_str(), CAPTION);
        assert_eq!(missing(&fetched), [why], "{name}");
        assert_eq!(
            fetched
                .missing
                .iter()
                .map(|part| part.name())
                .collect::<Vec<_>>(),
            ["pictures"]
        );
        assert_eq!(fetched.source, "yt-dlp caption");
        assert_eq!(programs(&visit.stages()), ["yt-dlp"]);
    }
}

#[test]
fn a_post_of_photos_with_no_caption_is_still_nothing_readable() {
    for (link, name) in [(PHOTO, "photo.json"), (PHOTOS, "photos.json")] {
        let visit = Visit::new([wordless(name)]);

        assert_eq!(visit.fetch(link).unwrap_err(), Failure::NothingReadable);
    }
}

#[test]
fn a_video_the_site_gave_no_file_of_is_never_taken_for_a_photo() {
    let reel = Visit::new([altered("reel.json", |answer| answer["formats"] = json!([]))]);
    caption_alone(&reel, REEL, NO_SOUND, &["yt-dlp"]);

    let post = Visit::new([altered("photo.json", |answer| {
        answer["duration"] = json!(12.5);
    })]);
    caption_alone(&post, PHOTO, NO_SOUND, &["yt-dlp"]);
}

#[test]
fn a_reel_is_never_counted_a_picture_even_with_no_file_and_no_length() {
    for name in ["reel.json", "photo.json"] {
        let visit = Visit::new([altered(name, |answer| {
            answer["formats"] = json!([]);
            answer["duration"] = Value::Null;
        })]);
        caption_alone(&visit, REEL, NO_SOUND, &["yt-dlp"]);
    }
}

#[test]
fn a_post_of_two_videos_and_a_photo_gives_both_speeches_and_names_the_unread_picture() {
    let visit = Visit::new([
        answer("several.json"),
        audio(1).leaving_length("audio-1", 60 * 1024 * 1024),
        probed(),
        audio(2),
        probed(),
        converted(1, 12),
        converted(2, 20),
        spoken(FOLD),
        spoken(GLUE),
    ]);

    let fetched = visit.fetch(POST).unwrap();

    assert_eq!(
        fetched.text.as_str(),
        format!(
            "{CAPTION}\n\nTranscript of video 1:\n0:01 Fold the sheet.\n\nTranscript of video 2:\n0:03 Glue the handle."
        )
    );
    assert_eq!(missing(&fetched), [A_PICTURE]);
    let stages = visit.stages();
    let most = |stage| value_of(stage, "--max-filesize");
    assert_eq!(most(&stages[1]), "104857600");
    assert_eq!(most(&stages[3]), "41943040");
}

#[test]
fn a_second_ask_for_a_posts_video_is_for_that_video_at_the_links_own_address() {
    let elsewhere = "https://www.instagram.com/accounts/login/";
    let visit = Visit::new([
        altered("several.json", |answer| {
            for entry in answer["entries"].as_array_mut().unwrap() {
                entry["webpage_url"] = elsewhere.into();
                entry["original_url"] = elsewhere.into();
            }
        }),
        audio(1),
        Recorded::printing(""),
        audio(2),
        Recorded::printing(""),
    ]);

    visit.fetch(POST).unwrap();

    let stages = visit.stages();
    for (stage, place) in [(&stages[1], "1"), (&stages[3], "3")] {
        assert_eq!(value_of(stage, "--playlist-items"), place);
        let given: Value = serde_json::from_slice(&stage.input).unwrap();
        assert_eq!(given["webpage_url"], POST);
        assert_eq!(given.get("original_url"), None);
    }
}

#[test]
fn the_limits_count_a_posts_videos_together() {
    let too_many_bytes = Visit::new([
        answer("several.json"),
        audio(1).leaving_length("audio-1", 60 * 1024 * 1024),
        probed(),
        audio(2).leaving_length("audio-2", 40 * 1024 * 1024 + 1),
        converted(1, 12),
        spoken(FOLD),
    ]);
    let fetched = too_many_bytes.fetch(POST).unwrap();
    assert_eq!(
        fetched.text.as_str(),
        format!("{CAPTION}\n\nTranscript of video 1:\n0:01 Fold the sheet.")
    );
    assert_eq!(missing(&fetched), [NO_AUDIO, A_PICTURE]);

    let none_left = Visit::new([
        answer("several.json"),
        audio(1).leaving_length("audio-1", 100 * 1024 * 1024),
        probed(),
        converted(1, 12),
        spoken(FOLD),
    ]);
    assert_eq!(
        missing(&none_left.fetch(POST).unwrap()),
        [NO_AUDIO, A_PICTURE]
    );

    let too_long = Visit::new([
        answer("several.json"),
        audio(1),
        probed(),
        audio(2),
        probed(),
        converted(1, AN_HOUR - 10),
        converted(2, 11),
    ]);
    caption_saying(
        &too_long,
        POST,
        &[TOO_LONG, A_PICTURE],
        &[
            "yt-dlp", "yt-dlp", "ffprobe", "yt-dlp", "ffprobe", "ffmpeg", "ffmpeg",
        ],
    );
    let stages = too_long.stages();
    assert_eq!(value_of(&stages[6], "-t"), "11");
}

const RATE_LIMITS: [&str; 2] = [
    "ERROR: [Instagram] Cinvented01: The webpage request was redirected to the login page. You have exceeded the rate-limit for accessing posts anonymously. Use --cookies to log in",
    "ERROR: [Instagram] Cinvented01: Unable to download webpage: HTTP Error 429: Too Many Requests",
];
const LOGIN_WALLS: [&str; 4] = [
    "ERROR: [Instagram] Cinvented01: Instagram sent an empty media response. Check if this post is accessible in your browser without being logged-in. If it is not, then use --cookies-from-browser or --cookies for the authentication.",
    "ERROR: [Instagram] Cinvented01: This content is only available for registered users who follow this account",
    "ERROR: [Instagram] Cinvented01: Unable to download webpage: HTTP Error 401: Unauthorized",
    "ERROR: [Instagram] Cinvented01: Unable to download webpage: HTTP Error 407: Proxy Authentication Required",
];

fn failing(errors: &str) -> Recorded {
    Recorded::printing("null\n").exiting(1).saying(errors)
}

fn instagram() -> Host {
    Host::parse("www.instagram.com").unwrap()
}

#[test]
fn a_reel_yt_dlp_is_not_given_says_why() {
    let host = instagram;
    let rate_limits =
        RATE_LIMITS.map(|words| (failing(words), Failure::RateLimit { host: host() }));
    let walls = LOGIN_WALLS.map(|words| (failing(words), Failure::LoginWall { host: host() }));
    let gone = [404, 410].map(|status| {
        let words = format!(
            "WARNING: [Instagram] a warning\nERROR: [Instagram] Cinvented01: Unable to download webpage: HTTP Error {status}: Gone"
        );
        let nothing = Failure::NothingThere {
            host: host(),
            status,
        };
        (failing(&words), nothing)
    });
    let no_answer = |code| Failure::NoUsableAnswer {
        host: host(),
        tool: "yt-dlp",
        code,
    };
    let others = [
        (
            failing("ERROR: [Instagram] Cinvented01: Unable to extract data"),
            no_answer(1),
        ),
        (
            failing("WARNING: use --cookies\nERROR: [Instagram] a word"),
            no_answer(1),
        ),
        (
            Recorded::printing("").ending(Ending::OverTime),
            Failure::TookTooLong {
                host: host(),
                seconds: 120,
            },
        ),
        (Recorded::printing("null\n"), no_answer(0)),
        (Recorded::printing("not JSON"), no_answer(0)),
    ];
    let answers = rate_limits.into_iter().chain(walls).chain(gone);
    for (answer, why) in answers.chain(others) {
        let visit = Visit::new([answer]);

        assert_eq!(visit.fetch(REEL).unwrap_err(), why);
        assert_eq!(visit.stages().len(), 1);
    }
}

#[test]
fn a_wall_or_a_limit_met_at_the_audio_leaves_the_caption_and_ends_the_asking() {
    for words in [RATE_LIMITS[1], LOGIN_WALLS[2]] {
        let visit = Visit::new([answer("several.json"), failing(words)]);
        caption_saying(&visit, POST, &[NO_AUDIO, A_PICTURE], &["yt-dlp", "yt-dlp"]);

        let after_one = Visit::new([
            answer("several.json"),
            audio(1),
            probed(),
            failing(words),
            converted(1, 12),
            spoken(FOLD),
        ]);
        let fetched = after_one.fetch(POST).unwrap();
        assert_eq!(fetched.source, "yt-dlp audio");
        assert_eq!(missing(&fetched), [NO_AUDIO, A_PICTURE]);
    }
}

fn wordless(name: &str) -> Recorded {
    altered(name, |answer| answer["description"] = Value::Null)
}

#[test]
fn speech_with_no_caption_is_still_a_text() {
    let visit = Visit::new([
        wordless("reel.json"),
        audio(1),
        probed(),
        converted(1, 12),
        spoken(FOLD),
    ]);

    let fetched = visit.fetch(REEL).unwrap();

    assert_eq!(fetched.text.as_str(), "Transcript:\n0:01 Fold the sheet.");
    assert_eq!(missing(&fetched), [""; 0]);
}

#[test]
fn a_reel_with_no_caption_and_no_speech_says_why_there_is_no_text() {
    let limited = [wordless("reel.json"), failing(RATE_LIMITS[1])];
    let walled = [wordless("reel.json"), failing(LOGIN_WALLS[2])];
    let failed = [wordless("reel.json"), failing("ERROR: a word")];
    let silent = [wordless("silent.json")];
    let no_speech = [
        wordless("reel.json"),
        audio(1),
        probed(),
        converted(1, 12),
        spoken(""),
    ];
    let photo = [wordless("photo.json")];
    let host = instagram;
    let no_answer = Failure::NoUsableAnswer {
        host: host(),
        tool: "yt-dlp",
        code: 1,
    };
    let fetches: [(&[Recorded], Failure); 6] = [
        (&limited, Failure::RateLimit { host: host() }),
        (&walled, Failure::LoginWall { host: host() }),
        (&failed, no_answer),
        (&silent, Failure::NothingReadable),
        (&no_speech, Failure::NothingReadable),
        (&photo, Failure::NothingReadable),
    ];
    for (answers, why) in fetches {
        let visit = Visit::new(answers.iter().cloned());

        assert_eq!(visit.fetch(REEL).unwrap_err(), why);
    }

    let no_tool = Visit::on(Machine::without_pin(&WHISPER), [wordless("reel.json")]);
    let missing_tool = Failure::MissingTool {
        kind: Kind::Reel,
        tool: Tool {
            name: "whisper-cli",
            installable: true,
        },
    };
    assert_eq!(no_tool.fetch(REEL).unwrap_err(), missing_tool);
}

#[test]
fn a_link_of_another_kind_is_not_read_here() {
    let visit = Visit::new([]);

    let failure = visit.fetch("https://example.org/a-page").unwrap_err();

    assert_eq!(failure, Failure::KindNotRead(Kind::Web));
    assert_eq!(visit.stages().len(), 0);
}

#[test]
fn nothing_is_asked_without_the_sandbox_or_yt_dlp() {
    let no_sandbox = Failure::NoSandboxHere { os: "macos" };
    let mut visit = Visit::new([]);
    visit.machine.runner = FakeRunner::unavailable(no_sandbox.clone());
    assert_eq!(visit.fetch(REEL).unwrap_err(), no_sandbox);

    let visit = Visit::on(Machine::without_pin(&YT_DLP), []);
    let missing_tool = Failure::MissingTool {
        kind: Kind::Reel,
        tool: Tool {
            name: "yt-dlp",
            installable: true,
        },
    };
    assert_eq!(visit.fetch(REEL).unwrap_err(), missing_tool);
    assert_eq!(visit.stages().len(), 0);
}

#[test]
fn a_state_directory_that_cannot_be_made_is_not_called_a_sandbox_that_does_not_start() {
    let visit = Visit::new([answer("silent.json")]);
    let state = visit.machine.platform.state_dir();
    fs::remove_dir_all(state.join("fetch")).unwrap();
    fs::write(state.join("fetch"), "a file in its place").unwrap();

    let failure = visit.fetch(REEL).unwrap_err();

    assert!(
        matches!(failure, Failure::LocalError { line: Some(_) }),
        "{failure}"
    );
    assert_eq!(visit.stages(), []);
}

const SHARE: &str = "https://www.instagram.com/share/reel/Binvented09/";

fn leading_to(status: u16, address: &str) -> Recorded {
    Recorded::printing(format!("{status} {address}")).reaching("www.instagram.com")
}

#[test]
fn a_share_link_is_followed_once_to_its_reel() {
    let visit = Visit::new([
        leading_to(
            302,
            "https://www.instagram.com/reel/Cinvented01/?igsh=abc%3D",
        ),
        answer("silent.json"),
    ]);

    let fetched = visit.fetch(SHARE).unwrap();

    assert_eq!(fetched.text.as_str(), CAPTION);
    assert_eq!(
        fetched.link.address(),
        "https://www.instagram.com/reel/Cinvented01/"
    );
    assert_eq!(fetched.hosts, [instagram()]);
    assert_eq!(*visit.asked.lock().unwrap(), [0, 7]);
    let stages = visit.stages();
    assert_eq!(programs(&stages), ["curl", "yt-dlp"]);
    assert_eq!(
        arguments(&stages[0]),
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
            "link-fetcher/1",
            "--proto",
            "=https",
            "--output",
            "/dev/null",
            "--write-out",
            "%{http_code} %{redirect_url}",
            "--",
            SHARE,
        ]
    );
    assert_eq!(
        arguments(&stages[1]).last(),
        Some(&"https://www.instagram.com/reel/Cinvented01/")
    );
}

#[test]
fn a_share_link_as_instagram_hands_it_out_reads_the_post_it_redirects_to() {
    let handed = "https://www.instagram.com/share/Binvented10";
    for (to, read) in [
        (
            "https://www.instagram.com/p/Cinvented02/?utm_source=ig_web_copy_link&igsh=MzRlODBiNWFlZA==",
            "https://www.instagram.com/p/Cinvented02/",
        ),
        (
            "https://www.instagram.com/reel/Cinvented03/?igsh=MzRlODBiNWFlZA%3D%3D",
            "https://www.instagram.com/reel/Cinvented03/",
        ),
    ] {
        let visit = Visit::new([leading_to(302, to), answer("silent.json")]);

        let fetched = visit.fetch(handed).unwrap();

        assert_eq!(fetched.text.as_str(), CAPTION);
        assert_eq!(fetched.link.address(), read);
    }
}

#[test]
fn a_share_link_that_leads_to_no_reel_says_why() {
    let host = instagram;
    let wall = || Failure::LoginWall { host: host() };
    let no_answer = |code| Failure::NoUsableAnswer {
        host: host(),
        tool: "curl",
        code,
    };
    let private = Failure::PrivateAddress {
        host: match Host::parse("192.168.1.1") {
            Err(Failure::PrivateAddress { host }) => host,
            other => panic!("{other:?}"),
        },
    };
    let gone = |status| Failure::NothingThere {
        host: host(),
        status,
    };
    let login = "https://www.instagram.com/accounts/login/?next=/reel/Cinvented01/";
    let answers = [
        (leading_to(302, login), wall()),
        (leading_to(302, "https://www.instagram.com/"), wall()),
        (leading_to(302, "https://instagram.com/?next=a"), wall()),
        (leading_to(401, ""), wall()),
        (leading_to(407, ""), wall()),
        (leading_to(429, ""), Failure::RateLimit { host: host() }),
        (leading_to(404, ""), gone(404)),
        (leading_to(410, ""), gone(410)),
        (leading_to(302, "https://192.168.1.1/reel/a/"), private),
        (leading_to(0, "").exiting(7), no_answer(7)),
        (
            Recorded::printing("").ending(Ending::OverTime),
            Failure::TookTooLong {
                host: host(),
                seconds: 60,
            },
        ),
    ];
    for (answer, why) in answers {
        let visit = Visit::new([answer]);

        assert_eq!(visit.fetch(SHARE).unwrap_err(), why);
        assert_eq!(visit.stages().len(), 1);
    }
}

fn browsed(head: &str) -> Recorded {
    Recorded::printing(format!(
        "<html><head>{head}</head><body><div id=\"mount_0_0\"></div></body></html>"
    ))
    .reaching("www.instagram.com")
    .reaching("static.cdninstagram.com")
}

fn sharing(address: &str) -> Recorded {
    browsed(&format!(
        r#"<meta property="og:site_name" content="Instagram"><meta property="og:url" content="{address}">"#
    ))
}

fn not_resolved(chrome: ChromeWas) -> Failure {
    Failure::ShareNotResolved {
        host: instagram(),
        chrome,
    }
}

#[test]
fn a_share_link_whose_redirect_is_instagrams_error_route_is_resolved_in_chrome() {
    for (resolved, read) in [
        (
            "https://www.instagram.com/someone/reel/Cinvented01/",
            "https://www.instagram.com/reel/Cinvented01/",
        ),
        (
            "https://www.instagram.com/p/Cinvented02/?img_index=1",
            "https://www.instagram.com/p/Cinvented02/",
        ),
    ] {
        let visit = Visit::new([
            leading_to(200, ""),
            sharing(resolved),
            answer("silent.json"),
        ]);

        let fetched = visit.fetch(SHARE).unwrap();

        assert_eq!(fetched.text.as_str(), CAPTION);
        assert_eq!(fetched.link.address(), read);
        assert_eq!(
            fetched.hosts,
            [instagram(), Host::parse("static.cdninstagram.com").unwrap()]
        );
        let stages = visit.stages();
        assert_eq!(programs(&stages), ["curl", "google-chrome", "yt-dlp"]);
        assert_eq!(arguments(&stages[2]).last(), Some(&read));
    }
}

#[test]
fn chrome_resolves_a_share_link_with_a_fresh_profile_the_sites_only_and_no_login() {
    let visit = Visit::new([
        leading_to(200, ""),
        sharing("https://www.instagram.com/someone/reel/Cinvented01/"),
        answer("silent.json"),
    ]);

    visit.fetch(SHARE).unwrap();

    let stages = visit.stages();
    let args = arguments(&stages[1]);
    assert_eq!(args.last(), Some(&SHARE));
    for flag in [
        "--headless",
        "--no-sandbox",
        "--dump-dom",
        "--proxy-server=http://127.0.0.1:3128",
        "--user-agent=Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/156.0.0.0 Safari/537.36",
    ] {
        assert!(args.contains(&flag), "{flag} in {args:?}");
    }
    for own in [
        "--user-data-dir",
        "--cookie",
        "--password",
        "--remote-debugging",
    ] {
        assert!(!args.iter().any(|arg| arg.starts_with(own)), "{own}");
    }
    assert_eq!(
        stages[1].network,
        Some(Reach::of(Kind::Reel)),
        "Chrome reaches Instagram's sites and no others"
    );
    assert_eq!(*visit.asked.lock().unwrap(), [0, 7, 14]);
}

#[test]
fn the_canonical_link_stands_in_when_the_page_has_no_og_url() {
    let visit = Visit::new([
        leading_to(200, ""),
        browsed(r#"<link rel="canonical" href="https://www.instagram.com/reel/Cinvented01/">"#),
        answer("silent.json"),
    ]);

    let fetched = visit.fetch(SHARE).unwrap();

    assert_eq!(
        fetched.link.address(),
        "https://www.instagram.com/reel/Cinvented01/"
    );
}

#[test]
fn a_redirect_that_leads_nowhere_usable_is_resolved_in_chrome_too() {
    for first in [
        leading_to(302, SHARE),
        leading_to(302, "https://example.org/a-page"),
        leading_to(200, ""),
        Recorded::printing("nonsense"),
    ] {
        let visit = Visit::new([
            first,
            sharing("https://www.instagram.com/p/Cinvented02/"),
            answer("silent.json"),
        ]);

        let fetched = visit.fetch(SHARE).unwrap();

        assert_eq!(
            fetched.link.address(),
            "https://www.instagram.com/p/Cinvented02/"
        );
    }
}

#[test]
fn a_share_link_whose_redirect_works_never_starts_chrome() {
    let visit = Visit::new([
        leading_to(
            302,
            "https://www.instagram.com/reel/Cinvented01/?igsh=abc%3D",
        ),
        answer("silent.json"),
    ]);

    visit.fetch(SHARE).unwrap();

    assert_eq!(programs(&visit.stages()), ["curl", "yt-dlp"]);
}

#[test]
fn a_walls_or_failures_redirect_never_starts_chrome() {
    for first in [
        leading_to(
            302,
            "https://www.instagram.com/accounts/login/?next=/reel/a/",
        ),
        leading_to(401, ""),
        leading_to(404, ""),
        leading_to(429, ""),
        leading_to(0, "").exiting(7),
        Recorded::printing("").ending(Ending::OverTime),
    ] {
        let visit = Visit::new([first]);

        visit.fetch(SHARE).unwrap_err();

        assert_eq!(programs(&visit.stages()), ["curl"]);
    }
}

#[test]
fn a_chrome_that_resolves_nothing_ends_with_the_same_exit_and_says_so() {
    let elsewhere = sharing("https://example.org/someone/reel/Cinvented01/");
    let a_share = sharing(SHARE);
    let no_meta = browsed("");
    let chromes = [
        elsewhere,
        a_share,
        no_meta,
        Recorded::printing(""),
        browsed("").exiting(133),
        browsed("").ending(Ending::OverTime),
        browsed("").ending(Ending::OverBytes),
        sharing("https://www.instagram.com/reel/Cinvented01/").exiting(1),
    ];
    for chrome in chromes {
        let visit = Visit::new([leading_to(200, ""), chrome]);

        assert_eq!(
            visit.fetch(SHARE).unwrap_err(),
            not_resolved(ChromeWas::NoReel)
        );
        assert_eq!(programs(&visit.stages()), ["curl", "google-chrome"]);
    }
    let without = Visit::on(
        Machine::without(&["bin/google-chrome"]),
        [leading_to(200, "")],
    );

    assert_eq!(
        without.fetch(SHARE).unwrap_err(),
        not_resolved(ChromeWas::Missing)
    );
    assert_eq!(programs(&without.stages()), ["curl"]);
}

#[test]
fn a_share_link_chrome_lands_on_a_login_page_is_a_login_wall() {
    let visit = Visit::new([
        leading_to(200, ""),
        sharing("https://www.instagram.com/accounts/login/?next=/reel/a/"),
    ]);

    assert_eq!(
        visit.fetch(SHARE).unwrap_err(),
        Failure::LoginWall { host: instagram() }
    );
}

#[test]
fn a_chrome_that_reaches_a_private_address_ends_the_fetch() {
    let private = leading_to(200, "");
    let visit = Visit::new([private, browsed("").refusing("10.0.0.1")]);

    assert!(matches!(
        visit.fetch(SHARE).unwrap_err(),
        Failure::PrivateAddress { .. }
    ));
}

struct Reels;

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

impl Subject for Reels {
    type Fetcher = Visit;

    fn link() -> Link {
        Link::parse(REEL).unwrap()
    }

    fn fetcher(scene: Scene) -> Visit {
        let said = |words: &str| {
            [
                answer("reel.json"),
                audio(1),
                probed(),
                converted(1, 12),
                spoken(words),
            ]
        };
        match scene {
            Scene::Readable => Visit::new(said(SPOKEN)),
            Scene::Looked => Visit::new([
                answer("reel.json"),
                Recorded::printing("").leaving("video", "moving pictures"),
                still(2, 1, [1, 2, 3]),
                still(1, 2, [4, 5, 6]),
            ]),
            Scene::Changed => Visit::new([
                answer("reel.json"),
                Recorded::printing("").leaving("video", "moving pictures"),
                readings(10, "0", &[]),
            ]),
            Scene::Empty => Visit::new([wordless("silent.json")]),
            Scene::LoginWall => Visit::new([failing(LOGIN_WALLS[0])]),
            Scene::PrivateAddress => Visit::new([answer("reel.json").refusing("10.0.0.1")]),
            Scene::MissingTool => Visit::on(Machine::without_pin(&YT_DLP), []),
            Scene::Hostile => {
                let mut answers = said(HOSTILE_TEXT);
                answers[0] = altered("reel.json", |answer| {
                    for name in ["title", "channel", "uploader", "id"] {
                        answer[name] = HOSTILE_TITLE.into();
                    }
                    answer["description"] = HOSTILE_TEXT.into();
                    answer["formats"][0]["format_id"] = HOSTILE_TITLE.into();
                });
                Visit::new(answers)
            }
        }
    }

    fn arguments(visit: &Visit) -> Vec<String> {
        let stages = visit.stages();
        assert_eq!(stages.len(), 5);
        stages
            .iter()
            .flat_map(arguments)
            .map(str::to_owned)
            .collect()
    }
}

team_fetch::contract_suite!(Reels);
