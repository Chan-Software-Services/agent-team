#![cfg(test)]
#![cfg(unix)]

use std::path::{Path, PathBuf};
use std::process::Command;

use png::{BitDepth, ColorType, Compression, Decoder, Encoder};

const KEPT: &str = "looks";
const RED: [u8; 3] = [255, 0, 0];
const BLUE: [u8; 3] = [0, 0, 255];
const GREY: [u8; 3] = [128, 128, 128];

type Run = (Option<i32>, String, String);

struct Fixture {
    root: tempfile::TempDir,
}

fn picture(width: u32, rows: &[[u8; 3]], compression: Compression) -> Vec<u8> {
    let data: Vec<u8> = rows
        .iter()
        .flat_map(|row| row.repeat(width as usize))
        .collect();
    encoded(width, &data, compression)
}

fn encoded(width: u32, data: &[u8], compression: Compression) -> Vec<u8> {
    let height = u32::try_from(data.len()).expect("size") / (width * 3);
    let mut bytes = Vec::new();
    let mut encoder = Encoder::new(&mut bytes, width, height);
    encoder.set_color(ColorType::Rgb);
    encoder.set_depth(BitDepth::Eight);
    encoder.set_compression(compression);
    let mut writer = encoder.write_header().expect("header");
    writer.write_image_data(data).expect("data");
    writer.finish().expect("end");
    bytes
}

fn plain(width: u32, rows: &[[u8; 3]]) -> Vec<u8> {
    picture(width, rows, Compression::Balanced)
}

fn read(path: &Path) -> (u32, u32, Vec<u8>) {
    let file = std::io::BufReader::new(std::fs::File::open(path).expect("image"));
    let mut reader = Decoder::new(file).read_info().expect("header");
    let mut data = vec![0; reader.output_buffer_size().expect("size")];
    let frame = reader.next_frame(&mut data).expect("data");
    (frame.width, frame.height, data)
}

impl Fixture {
    fn new(keys: &str) -> Self {
        let root = tempfile::tempdir().expect("tempdir");
        for directory in ["records", "user/shop"] {
            std::fs::create_dir_all(root.path().join(directory)).expect("dir");
        }
        std::fs::write(
            root.path().join("records/projects.toml"),
            format!(
                r#"[shop]
repo = "owner/shop"
path = "shop"
base = "dev"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []
{keys}
[shop.pool]
provider = "git"
slots = ["shop/.claude/worktrees/1"]
"#
            ),
        )
        .expect("registry");
        let fixture = Self { root };
        fixture.git(&["init", "-q", "-b", "dev"]);
        fixture
    }

    fn keeping_pictures() -> Self {
        Self::new(&format!("kept_pictures = \"{KEPT}\"\n"))
    }

    fn path(&self, name: &str) -> PathBuf {
        self.root.path().join(name)
    }

    fn git(&self, words: &[&str]) -> String {
        let output = Command::new("git")
            .arg("-C")
            .arg(self.path("user/shop"))
            .args(["-c", "user.name=T", "-c", "user.email=t@example.invalid"])
            .args(["-c", "commit.gpgsign=false"])
            .args(words)
            .env("HOME", self.path("user"))
            .env("GIT_CONFIG_NOSYSTEM", "1")
            .output()
            .expect("git runs");
        assert!(output.status.success(), "{output:?}");
        String::from_utf8_lossy(&output.stdout).trim().to_owned()
    }

    fn commit(&self, files: &[(&str, Option<Vec<u8>>)]) -> String {
        for (name, bytes) in files {
            let path = self.path("user/shop").join(KEPT).join(name);
            match bytes {
                Some(bytes) => {
                    std::fs::create_dir_all(path.parent().expect("parent")).expect("dir");
                    std::fs::write(path, bytes).expect("file");
                }
                None => std::fs::remove_file(path).expect("removed"),
            }
        }
        self.git(&["add", "-A"]);
        self.git(&["commit", "-q", "--allow-empty", "-m", "change"]);
        self.git(&["rev-parse", "HEAD"])
    }

    fn team(&self, words: &[&str]) -> Run {
        let output = Command::new(env!("CARGO_BIN_EXE_team"))
            .arg("screens")
            .args(words)
            .env("HOME", self.path("user"))
            .env("TEAM_HOME", self.path("records"))
            .env_remove("XDG_RUNTIME_DIR")
            .output()
            .expect("team runs");
        (
            output.status.code(),
            String::from_utf8_lossy(&output.stdout).into_owned(),
            String::from_utf8_lossy(&output.stderr).into_owned(),
        )
    }

    fn compare(&self, before: &str, after: &str) -> Run {
        let out = self.path("out");
        let out = out.to_str().expect("path");
        self.team(&["shop", "--before", before, "--after", after, "--out", out])
    }

    fn written(&self) -> Vec<String> {
        let Ok(entries) = std::fs::read_dir(self.path("out")) else {
            return Vec::new();
        };
        let mut names: Vec<String> = entries
            .map(|entry| {
                let name = entry.expect("entry").file_name();
                name.to_string_lossy().into_owned()
            })
            .collect();
        names.sort();
        names
    }

    fn post(&self) -> String {
        std::fs::read_to_string(self.path("out/post.md")).expect("post.md")
    }
}

fn done() -> Run {
    (Some(0), String::new(), String::new())
}

#[test]
fn a_changed_an_added_and_a_removed_picture_give_the_text_and_one_image() {
    let fixture = Fixture::keeping_pictures();
    let rows = [RED, BLUE, RED, BLUE];
    let before = fixture.commit(&[
        ("gift-card-390.png", Some(plain(2, &[RED, RED]))),
        ("basket-390.png", Some(plain(2, &[RED]))),
        ("offers-390.png", Some(picture(2, &rows, Compression::Fast))),
        ("notes.txt", Some(b"one".to_vec())),
    ]);
    let after = fixture.commit(&[
        ("gift-card-390.png", Some(plain(2, &[RED, BLUE]))),
        ("basket-390.png", None),
        ("sign-in-390.png", Some(plain(2, &[RED]))),
        (
            "offers-390.png",
            Some(picture(2, &rows, Compression::NoCompression)),
        ),
        ("notes.txt", Some(b"two".to_vec())),
    ]);
    assert_eq!(fixture.compare(&before, &after), done());
    assert_eq!(fixture.written(), ["1-gift-card-390.png", "post.md"]);
    assert_eq!(
        fixture.post(),
        "This merge changed how 1 screen looks, in 1 of the pictures the project keeps of its screens.\n\
         Before and after:\n\
         1. Gift card on a phone: before on the left, after on the right\n\
         Also, 1 picture is new and 1 is gone, so they have no before and after.\n"
    );
    let (width, height, data) = read(&fixture.path("out/1-gift-card-390.png"));
    assert_eq!((width, height), (28, 2));
    let row = |right: [u8; 3]| [RED.repeat(2), GREY.repeat(24), right.repeat(2)].concat();
    assert_eq!(data, [row(RED), row(BLUE)].concat());
}

#[test]
fn over_three_changed_pictures_give_three_images_each_screen_once_first() {
    let fixture = Fixture::keeping_pictures();
    let names = [
        "gift-card-390.png",
        "gift-card-1280.png",
        "basket-390.png",
        "opening-hours-1280.png",
    ];
    let before = fixture.commit(&names.map(|name| (name, Some(plain(1, &[RED; 8])))));
    let changed = |rows: usize| {
        let mut picture = [RED; 8];
        picture[..rows].fill(BLUE);
        Some(plain(1, &picture))
    };
    let after = fixture.commit(&[
        (names[0], changed(8)),
        (names[1], changed(7)),
        (names[2], changed(1)),
        (names[3], changed(2)),
    ]);
    assert_eq!(fixture.compare(&before, &after), done());
    assert_eq!(
        fixture.written(),
        [
            "1-gift-card-390.png",
            "2-opening-hours-1280.png",
            "3-basket-390.png",
            "post.md"
        ]
    );
    let post = fixture.post();
    let numbered: Vec<&str> = post
        .lines()
        .filter(|line| line.contains(". ") && line.contains(':'))
        .filter_map(|line| line.split(':').next())
        .collect();
    assert_eq!(
        numbered,
        [
            "1. Gift card on a phone",
            "2. Opening hours on a computer",
            "3. Basket on a phone"
        ]
    );
}

#[test]
fn a_picture_wider_than_640_is_stacked() {
    let fixture = Fixture::keeping_pictures();
    let before = fixture.commit(&[("basket-641.png", Some(plain(641, &[RED])))]);
    let after = fixture.commit(&[("basket-641.png", Some(plain(641, &[BLUE])))]);
    assert_eq!(fixture.compare(&before, &after), done());
    let (width, height, _) = read(&fixture.path("out/1-basket-641.png"));
    assert_eq!((width, height), (641, 26));
    assert!(fixture.post().contains("before above, after below"));
}

#[test]
fn a_change_too_small_for_one_part_in_a_million_is_shown() {
    let fixture = Fixture::keeping_pictures();
    let mut data = vec![0; 1001 * 1000 * 3];
    let before = encoded(1001, &data, Compression::Fast);
    data[0] = 255;
    let after = encoded(1001, &data, Compression::Fast);
    let before = fixture.commit(&[("basket-390.png", Some(before))]);
    let after = fixture.commit(&[("basket-390.png", Some(after))]);
    assert_eq!(fixture.compare(&before, &after), done());
    assert_eq!(fixture.written(), ["1-basket-390.png", "post.md"]);
}

#[test]
fn the_same_pixels_in_other_bytes_write_nothing() {
    let fixture = Fixture::keeping_pictures();
    let rows = [RED, BLUE, RED, BLUE];
    let bytes = [Compression::Fast, Compression::NoCompression]
        .map(|compression| picture(9, &rows, compression));
    assert_ne!(bytes[0], bytes[1]);
    let [first, second] = bytes;
    let before = fixture.commit(&[("basket-390.png", Some(first))]);
    let after = fixture.commit(&[("basket-390.png", Some(second))]);
    assert_eq!(fixture.compare(&before, &after), done());
    assert!(!fixture.path("out").exists());
}

#[test]
fn a_project_that_keeps_no_pictures_writes_nothing() {
    let fixture = Fixture::new("");
    let before = fixture.commit(&[("basket-390.png", Some(plain(2, &[RED])))]);
    let after = fixture.commit(&[("basket-390.png", Some(plain(2, &[BLUE])))]);
    assert_eq!(fixture.compare(&before, &after), done());
    assert!(!fixture.path("out").exists());
}

#[test]
fn a_picture_that_cannot_be_used_fails_the_run_naming_its_path() {
    let good = plain(40, &[RED; 40]);
    let mut large = Vec::new();
    drop(
        Encoder::new(&mut large, 8000, 5001)
            .write_header()
            .expect("header"),
    );
    let cases = [
        (b"no picture".to_vec(), "cannot be read as a PNG image: "),
        (
            good[..good.len() - 20].to_vec(),
            "cannot be read as a PNG image: ",
        ),
        (
            large,
            "is 8000 by 5001 pixels, and a picture may have at most 40000000\n",
        ),
    ];
    for (bytes, reason) in cases {
        let fixture = Fixture::keeping_pictures();
        let before = fixture.commit(&[
            ("basket-390.png", Some(plain(2, &[RED]))),
            ("sub/sign-in-390.png", Some(good.clone())),
        ]);
        let after = fixture.commit(&[
            ("basket-390.png", Some(plain(2, &[BLUE]))),
            ("sub/sign-in-390.png", Some(bytes)),
        ]);
        let (code, stdout, stderr) = fixture.compare(&before, &after);
        assert_eq!((code, stdout.as_str()), (Some(1), ""), "{stderr}");
        let start = format!("team screens: {KEPT}/sub/sign-in-390.png {reason}");
        assert!(stderr.starts_with(&start), "{stderr}");
        assert_eq!(stderr.lines().count(), 1, "{stderr}");
        assert_eq!(fixture.written(), [""; 0]);
    }
}

#[test]
fn a_directory_that_holds_anything_is_refused_and_an_empty_one_is_used() {
    let fixture = Fixture::keeping_pictures();
    let before = fixture.commit(&[("basket-390.png", Some(plain(2, &[RED])))]);
    let after = fixture.commit(&[("basket-390.png", Some(plain(2, &[BLUE])))]);
    std::fs::create_dir(fixture.path("out")).expect("dir");
    assert_eq!(fixture.compare(&before, &after), done());
    let post = fixture.post();
    assert_eq!(
        fixture.compare(&before, &after),
        (
            Some(1),
            String::new(),
            format!(
                "team screens: {} already holds something: name a new or empty directory\n",
                fixture.path("out").display()
            )
        )
    );
    assert_eq!(fixture.post(), post);
}

#[test]
fn a_file_in_place_of_the_directory_an_unknown_project_and_an_unknown_commit_are_refused() {
    let fixture = Fixture::keeping_pictures();
    let head = fixture.commit(&[("basket-390.png", Some(plain(2, &[RED])))]);
    let refused = |run: Run, part: &str| {
        let (code, stdout, stderr) = run;
        assert!(code.is_some_and(|code| code != 0), "{stderr}");
        assert_eq!(stdout, "");
        assert!(stderr.starts_with("team screens: "), "{stderr}");
        assert!(stderr.contains(part), "{stderr}");
        assert_eq!(stderr.lines().count(), 1, "{stderr}");
    };
    let out = fixture.path("other");
    let out = out.to_str().expect("path");
    refused(
        fixture.team(&["toys", "--before", &head, "--after", &head, "--out", out]),
        "toys",
    );
    refused(fixture.compare("nosuchcommit", &head), "nosuchcommit");
    std::fs::write(fixture.path("out"), "a file").expect("file");
    refused(fixture.compare(&head, &head), "out");
}

#[test]
fn a_malformed_line_exits_2_with_the_usage() {
    let fixture = Fixture::keeping_pictures();
    let cases: [(&[&str], &str); 7] = [
        (&[], "the project is missing"),
        (&["shop"], "--before is missing"),
        (&["shop", "--before"], "--before takes a value"),
        (&["shop", "--before", "--after"], "--before takes a value"),
        (
            &["shop", "--before", "a", "--before", "b"],
            "--before is given once",
        ),
        (&["shop", "--since", "a"], "unknown option '--since'"),
        (&["shop", "shop"], "unexpected word 'shop'"),
    ];
    for (words, message) in cases {
        let (code, stdout, stderr) = fixture.team(words);
        assert_eq!((code, stdout.as_str()), (Some(2), ""), "{words:?}");
        assert!(
            stderr.starts_with(&format!("team screens: {message}\nusage: team screens ")),
            "{stderr}"
        );
    }
}
