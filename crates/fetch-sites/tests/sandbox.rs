#![cfg(test)]
#![cfg(target_os = "linux")]

use std::cell::{Cell, RefCell};
use std::collections::BTreeSet;
use std::env;
use std::fs::{self, Permissions};
use std::io::{self, Read, Write};
use std::net::{Ipv4Addr, Shutdown, SocketAddrV4, TcpListener, TcpStream};
use std::num::NonZeroUsize;
use std::os::unix::fs::PermissionsExt;
use std::os::unix::net::UnixListener;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use fetch_sites::capability::Capabilities;
use fetch_sites::fake::{FakeRunner, Recorded};
use fetch_sites::hosts::Reach;
use fetch_sites::install;
use fetch_sites::pins::{Pin, YT_DLP};
use fetch_sites::proxy::{Dialer, Limits, Resolver, Traffic, WayOut};
use fetch_sites::reel::Reel;
use fetch_sites::repository::Repository;
use fetch_sites::sandbox::{Inside, MOST_OUTPUT, Sandbox};
use fetch_sites::stage::{Ending, Ran, ReadOnly, Runner, Stage};
use fetch_sites::video::Video;
use fetch_sites::web::Web;
use fetch_sites::work;
use serde_json::Value;
use team_clock::{Clock, FakeClock, Timestamp};
use team_fetch::failure::Failure;
use team_fetch::fetcher::{Extent, Fetcher};
use team_fetch::link::{Host, Kind, Link};
use team_fetch::moment::{Look, Moments};
use team_fetch::record::Fetched;
use team_model::chain::sha256_hex;
use team_platform::{Environment, Platform};
use team_platform_linux::LinuxPlatform;
use tempfile::TempDir;

const PUBLIC: Ipv4Addr = Ipv4Addr::new(93, 184, 215, 14);
const PATIENCE: Duration = Duration::from_secs(20);
const THROUGH_THE_PROXY: &str = "exec 3<>/dev/tcp/127.0.0.1/3128
    printf 'CONNECT example.org:443 HTTP/1.1\\r\\n\\r\\n' >&3";

struct Answers(Ipv4Addr);

impl Resolver for Answers {
    fn resolve(&self, _host: &Host) -> io::Result<Vec<Ipv4Addr>> {
        Ok(vec![self.0])
    }
}

struct ToServer(SocketAddrV4);

impl Dialer for ToServer {
    fn dial(&self, _address: SocketAddrV4) -> io::Result<TcpStream> {
        TcpStream::connect(self.0)
    }
}

struct Desk {
    root: TempDir,
    platform: LinuxPlatform,
    server: SocketAddrV4,
    way_out: WayOut,
}

impl Desk {
    fn open() -> Option<Self> {
        let root = tempfile::tempdir().unwrap();
        for directory in ["home", "run", "tmp", "work"] {
            fs::create_dir(root.path().join(directory)).unwrap();
        }
        let platform = LinuxPlatform::new(Environment {
            search_path: env::var_os("PATH"),
            ..Environment::inside(root.path())
        });
        let server = echo_server();
        let desk = Self {
            root,
            platform,
            server,
            way_out: WayOut {
                resolver: Arc::new(Answers(PUBLIC)),
                dialer: Arc::new(ToServer(server)),
                limits: Limits::STAGE,
            },
        };
        let ready = desk.sandbox().ready();
        match ready {
            Ok(()) => Some(desk),
            Err(failure) if env::var_os("CI").is_some() => panic!("{failure}"),
            Err(failure) => {
                println!("skipped: bubblewrap does not start here ({failure})");
                None
            }
        }
    }

    fn sandbox(&self) -> Sandbox<'_> {
        Sandbox::new(
            &self.platform,
            Inside::program(env!("CARGO_BIN_EXE_fetch-inside")),
        )
        .through(self.way_out.clone())
    }

    fn work(&self) -> PathBuf {
        self.root.path().join("work")
    }

    fn run(&self, stage: &Stage) -> Result<Ran, Failure> {
        self.sandbox().run(stage, &self.work())
    }

    fn says(&self, stage: &Stage) -> String {
        let ran = self.run(stage).unwrap();
        let errors = String::from_utf8_lossy(&ran.errors).into_owned();
        assert_eq!(ran.ending, Ending::Exited(0), "{errors}");
        String::from_utf8(ran.output).unwrap()
    }
}

fn echo_server() -> SocketAddrV4 {
    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).unwrap();
    let port = listener.local_addr().unwrap().port();
    thread::spawn(move || {
        for stream in listener.incoming() {
            let mut stream = stream.unwrap();
            thread::spawn(move || {
                let mut copy = stream.try_clone().unwrap();
                let _ = io::copy(&mut copy, &mut stream);
                let _ = stream.shutdown(Shutdown::Write);
            });
        }
    });
    SocketAddrV4::new(Ipv4Addr::LOCALHOST, port)
}

fn bash(script: &str) -> Stage {
    Stage {
        args: vec!["-c".into(), script.into()],
        ..Stage::new("/usr/bin/bash", PATIENCE)
    }
}

fn networked(script: &str) -> Stage {
    Stage {
        network: Some(Reach::AnyPublicHost),
        ..bash(script)
    }
}

#[test]
fn a_program_finds_its_own_small_tree_and_nothing_of_the_machine() {
    let Some(desk) = Desk::open() else { return };
    let home_file = desk.root.path().join("home/planted");
    let team_home = desk.root.path().join("home/team-home");
    let socket = desk.root.path().join("run/planted.sock");
    fs::write(&home_file, "a secret").unwrap();
    fs::create_dir(&team_home).unwrap();
    let _listener = UnixListener::bind(&socket).unwrap();

    let mut expected = BTreeSet::from(
        [
            "bin", "dev", "etc", "inside", "lib", "lib64", "proc", "sbin", "tmp", "usr", "work",
        ]
        .map(str::to_owned),
    );
    for optional in ["lib32", "libx32"] {
        if Path::new("/").join(optional).exists() {
            expected.insert(optional.to_owned());
        }
    }
    let listed = |directory: &str| {
        desk.says(&networked(&format!("ls -A {directory}")))
            .lines()
            .map(str::to_owned)
            .collect::<BTreeSet<_>>()
    };
    assert_eq!(listed("/"), expected);
    let settings = ["ssl", "ca-certificates", "fonts"]
        .into_iter()
        .filter(|name| Path::new("/etc").join(name).exists())
        .map(str::to_owned)
        .collect::<BTreeSet<_>>();
    assert_eq!(listed("/etc"), settings);
    assert_eq!(listed("/tmp"), BTreeSet::new());
    assert_eq!(listed("/work"), BTreeSet::new());

    for planted in [&home_file, &team_home, &socket] {
        let found = desk.run(&networked(&format!("test -e '{}'", planted.display())));
        assert_eq!(found.unwrap().ending, Ending::Exited(1), "{planted:?}");
    }
    assert_eq!(desk.says(&bash("cat /proc/sys/kernel/hostname")), "fetch\n");
}

#[test]
fn a_program_can_read_where_its_work_directory_stands_on_the_machine() {
    let Some(desk) = Desk::open() else { return };
    let mounts = desk.says(&bash("cat /proc/self/mountinfo"));
    let source = mounts
        .lines()
        .map(|line| line.split(' ').collect::<Vec<_>>())
        .find(|fields| fields.get(4) == Some(&"/work"))
        .and_then(|fields| fields.get(3).map(|root| (*root).to_owned()))
        .expect("the work directory is a mount");
    let name = desk.root.path().file_name().unwrap().to_str().unwrap();
    assert!(source.ends_with(&format!("/{name}/work")), "{source}");
}

#[test]
fn a_program_has_three_variables_and_none_of_its_callers() {
    let Some(desk) = Desk::open() else { return };
    assert!(env::var_os("CARGO_MANIFEST_DIR").is_some());
    let says = desk.says(&Stage::new("/usr/bin/env", PATIENCE));
    assert_eq!(
        says.lines().collect::<BTreeSet<_>>(),
        BTreeSet::from(["HOME=/tmp", "PATH=/usr/bin", "LC_ALL=C.UTF-8", "PWD=/work"])
    );
}

#[test]
fn a_program_writes_in_work_and_a_bounded_tmp_alone() {
    let Some(desk) = Desk::open() else { return };
    let tool = desk.root.path().join("tool");
    fs::write(&tool, "a tool").unwrap();
    let stage = Stage {
        read_only: vec![ReadOnly {
            from: tool.clone(),
            to: "/tool/it".into(),
        }],
        ..bash(
            "cat /tool/it; echo
            for to in /tool/it /new /etc/new /usr/new /dev/new /inside/new /tmp/new /work/new; do
                { echo new > $to; } 2>/dev/null && echo $to
            done
            stat -f -c '%b %S' /tmp | { read blocks size; echo $((blocks * size)); }",
        )
    };
    assert_eq!(
        desk.says(&stage),
        "a tool\n/tmp/new\n/work/new\n1073741824\n"
    );
    assert_eq!(fs::read_to_string(tool).unwrap(), "a tool");
    assert_eq!(
        work::read(&desk.work(), Path::new("new"), MOST_OUTPUT).unwrap(),
        b"new\n"
    );
}

#[test]
fn the_proxy_is_the_one_way_out() {
    let Some(desk) = Desk::open() else { return };
    let port = desk.server.port();
    let ran = desk
        .run(&networked(&format!(
            "for to in tcp/127.0.0.1/3128 tcp/127.0.0.1/{port} tcp/{PUBLIC}/443 udp/{PUBLIC}/53; do
                {{ exec 4<>/dev/$to; }} 2>/dev/null && echo reached $to
            done
            {THROUGH_THE_PROXY}
            printf hello >&3
            head -c 44 <&3"
        )))
        .unwrap();
    assert_eq!(
        String::from_utf8(ran.output).unwrap(),
        "reached tcp/127.0.0.1/3128\nHTTP/1.1 200 Connection established\r\n\r\nhello"
    );
    assert_eq!(ran.traffic.hosts, [Host::parse("example.org").unwrap()]);
}

#[test]
fn a_stage_with_no_network_reaches_nothing() {
    let Some(desk) = Desk::open() else { return };
    let port = desk.server.port();
    let says = desk.says(&bash(&format!(
        "for to in tcp/127.0.0.1/3128 tcp/127.0.0.1/{port} tcp/{PUBLIC}/443 udp/{PUBLIC}/53; do
            {{ exec 4<>/dev/$to; }} 2>/dev/null && echo reached $to
        done
        ls /inside"
    )));
    assert_eq!(says, "fetch\n");
}

#[test]
fn a_private_address_decides_the_failure_whatever_the_tool_said() {
    let Some(mut desk) = Desk::open() else { return };
    desk.way_out.resolver = Arc::new(Answers(Ipv4Addr::new(192, 168, 1, 1)));
    let failure = desk
        .run(&networked(&format!(
            "{THROUGH_THE_PROXY}
            head -c 12 <&3; exit 0"
        )))
        .unwrap_err();
    assert_eq!(
        failure,
        Failure::PrivateAddress {
            host: Host::parse("example.org").unwrap()
        }
    );
}

#[test]
fn a_stage_ends_at_its_byte_limit() {
    let Some(mut desk) = Desk::open() else { return };
    desk.way_out.limits.bytes = 1000;
    let start = Instant::now();
    let ran = desk
        .run(&networked(&format!(
            "{THROUGH_THE_PROXY}
            head -c 5000 /dev/zero >&3; sleep 60"
        )))
        .unwrap();
    assert_eq!(ran.ending, Ending::OverBytes);
    assert!(start.elapsed() < PATIENCE);
}

#[test]
fn a_program_that_ignores_its_end_is_gone_with_its_child_within_two_seconds() {
    let Some(desk) = Desk::open() else { return };
    let limit = Duration::from_secs(1);
    let stage = Stage {
        limit,
        ..bash(
            "trap '' TERM
            (while :; do echo beat >> /work/beats; sleep 0.02; done) &
            while :; do sleep 0.1; done",
        )
    };
    let sandbox = desk.sandbox();
    sandbox.ready().unwrap();
    let start = Instant::now();
    let ran = sandbox.run(&stage, &desk.work()).unwrap();
    assert_eq!(ran.ending, Ending::OverTime);
    let gone_by = limit + Duration::from_secs(2);
    assert!(start.elapsed() < gone_by, "{:?}", start.elapsed());

    thread::sleep(gone_by.saturating_sub(start.elapsed()));
    let beats = || fs::metadata(desk.work().join("beats")).unwrap().len();
    let before = beats();
    assert!(before > 0);
    thread::sleep(Duration::from_millis(300));
    assert_eq!(beats(), before);
}

#[test]
fn output_is_cut_off_at_its_limit_and_input_is_given() {
    let Some(desk) = Desk::open() else { return };
    let ran = desk
        .run(&bash("head -c 40000000 /dev/zero; echo done >&2"))
        .unwrap();
    assert_eq!(ran.ending, Ending::Exited(0));
    assert_eq!(ran.output.len(), 32 * 1024 * 1024);
    assert_eq!(ran.errors, b"done\n");

    let stage = Stage {
        input: b"a page".to_vec(),
        ..Stage::new("/usr/bin/cat", PATIENCE)
    };
    assert_eq!(desk.says(&stage), "a page");
}

#[test]
fn a_link_a_program_left_in_work_is_refused() {
    let Some(desk) = Desk::open() else { return };
    let outside = desk.root.path().join("home/planted");
    fs::write(&outside, "a secret").unwrap();
    desk.says(&bash(&format!("ln -s '{}' /work/page", outside.display())));
    assert!(
        fs::symlink_metadata(desk.work().join("page"))
            .unwrap()
            .is_symlink()
    );
    assert!(work::read(&desk.work(), Path::new("page"), MOST_OUTPUT).is_err());
}

struct ChromeOn<'a> {
    sandbox: Sandbox<'a>,
    page: &'static str,
}

impl Runner for ChromeOn<'_> {
    fn ready(&self) -> Result<(), Failure> {
        self.sandbox.ready()
    }

    fn run(&self, stage: &Stage, work: &Path) -> Result<Ran, Failure> {
        let mut stage = stage.clone();
        if stage.args.iter().any(|arg| arg == "--dump-dom") {
            stage.args.pop();
            stage
                .args
                .push(format!("data:text/html,{}", self.page).into());
        }
        self.sandbox.run(&stage, work)
    }
}

fn site(kind: &'static str, body: &'static str) -> SocketAddrV4 {
    counted_site(kind, body).0
}

fn counted_site(kind: &'static str, body: &'static str) -> (SocketAddrV4, Arc<Mutex<Vec<String>>>) {
    let asked = Arc::new(Mutex::new(Vec::new()));
    let heard = Arc::clone(&asked);
    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).unwrap();
    let port = listener.local_addr().unwrap().port();
    thread::spawn(move || {
        for stream in listener.incoming() {
            let mut stream = stream.unwrap();
            let mut request = [0; 4096];
            let length = stream.read(&mut request).unwrap_or(0);
            let request = String::from_utf8_lossy(&request[..length]);
            let first = request.lines().next().unwrap_or_default().to_owned();
            heard.lock().unwrap().push(first);
            let _ = write!(
                stream,
                "HTTP/1.1 200 OK\r\nContent-Type: {kind}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                body.len()
            );
        }
    });
    (SocketAddrV4::new(Ipv4Addr::LOCALHOST, port), asked)
}

#[test]
fn a_page_that_needs_javascript_is_read_by_the_real_tools() {
    let Some(mut desk) = Desk::open() else { return };
    desk.way_out.dialer = Arc::new(ToServer(site(
        "text/html",
        "<title>Kettles</title><main><p>Turn JavaScript on.</p></main>",
    )));
    let sandbox = desk.sandbox();
    let servers = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../servers");
    let capabilities = Capabilities::new(&desk.platform, &sandbox, &servers);
    let web = capabilities.of(Kind::Web);
    if !web.missing.is_empty() {
        println!("skipped: a page needs {:?} here", web.missing);
        return;
    }
    let browser = ChromeOn {
        sandbox: desk.sandbox(),
        page: "<title>Kettles</title><main></main><script>document.querySelector('main').innerHTML = '<p>A kettle boils the water for a pot of tea.</p>'.repeat(20)</script>",
    };
    let link = Link::parse("http://example.org/kettles").unwrap();

    let fetched = Web::new(&browser, capabilities, &desk.work())
        .fetch(&link)
        .unwrap();

    assert_eq!(fetched.source, "Chrome");
    assert_eq!(fetched.title.unwrap().as_str(), "Kettles");
    let text = fetched.text.as_str();
    assert_eq!(text.matches("A kettle boils").count(), 20, "{text}");
    assert_eq!(fetched.hosts, [Host::parse("example.org").unwrap()]);
}

#[test]
fn an_address_with_brackets_is_asked_for_once_as_it_is() {
    for query in ["part=[1-3]", "filter[name]=x", "part={a,b}"] {
        let Some(mut desk) = Desk::open() else { return };
        let (address, asked) = counted_site("text/plain", "A kettle boils the water.");
        desk.way_out.dialer = Arc::new(ToServer(address));
        let sandbox = desk.sandbox();
        let servers = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../servers");
        let capabilities = Capabilities::new(&desk.platform, &sandbox, &servers);
        let web = capabilities.of(Kind::Web);
        if web.extent == Extent::None {
            println!("skipped: a page needs {:?} here", web.missing);
            return;
        }
        let link = Link::parse(&format!("http://example.org/kettles?{query}")).unwrap();

        let fetched = Web::new(&sandbox, capabilities, &desk.work()).fetch(&link);

        assert_eq!(
            *asked.lock().unwrap(),
            [format!("GET /kettles?{query} HTTP/1.1")]
        );
        assert_eq!(fetched.unwrap().text.as_str(), "A kettle boils the water.");
    }
}

#[test]
fn a_link_to_a_pdf_is_read_by_the_real_tools() {
    let Some(mut desk) = Desk::open() else { return };
    desk.way_out.dialer = Arc::new(ToServer(site(
        "application/pdf",
        "%PDF-1.4
1 0 obj <</Type /Catalog /Pages 2 0 R>> endobj
2 0 obj <</Type /Pages /Kids [3 0 R] /Count 1>> endobj
3 0 obj <</Type /Page /Parent 2 0 R /MediaBox [0 0 300 100] /Contents 4 0 R /Resources <</Font <</F1 5 0 R>>>>>> endobj
4 0 obj <</Length 58>> stream
BT /F1 12 Tf 20 50 Td (Walls are rebuilt in winter.) Tj ET
endstream endobj
5 0 obj <</Type /Font /Subtype /Type1 /BaseFont /Helvetica>> endobj
trailer <</Root 1 0 R>>
",
    )));
    let sandbox = desk.sandbox();
    let servers = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../servers");
    let capabilities = Capabilities::new(&desk.platform, &sandbox, &servers);
    let paper = capabilities.of(Kind::Paper);
    if !paper.missing.is_empty() {
        println!("skipped: a paper needs {:?} here", paper.missing);
        return;
    }
    let link = Link::parse("http://example.org/walls.pdf").unwrap();

    let fetched = Web::new(&sandbox, capabilities, &desk.work())
        .fetch(&link)
        .unwrap();

    assert_eq!(fetched.kind, Kind::Paper);
    assert_eq!(fetched.text.as_str().trim(), "Walls are rebuilt in winter.");
    assert_eq!(fetched.missing, []);
}

struct Answered<'a> {
    sandbox: Sandbox<'a>,
    answer: String,
}

impl Runner for Answered<'_> {
    fn ready(&self) -> Result<(), Failure> {
        self.sandbox.ready()
    }

    fn run(&self, stage: &Stage, work: &Path) -> Result<Ran, Failure> {
        if stage.args.iter().any(|arg| arg == "-J") {
            return Ok(Ran {
                ending: Ending::Exited(0),
                output: self.answer.clone().into_bytes(),
                errors: Vec::new(),
                traffic: Traffic::default(),
            });
        }
        self.sandbox.run(stage, work)
    }
}

#[test]
fn a_videos_captions_are_read_by_the_real_yt_dlp() {
    let Some(desk) = Desk::open() else { return };
    let machine = LinuxPlatform::new(Environment {
        home: env::var_os("HOME").unwrap().into(),
        ..Environment::inside(desk.root.path())
    });
    if !YT_DLP.is_installed(&install::tools(&machine)) {
        println!("skipped: the pinned yt-dlp is not installed here");
        return;
    }
    let program = YT_DLP.installed(&install::tools(&desk.platform)).path;
    fs::create_dir_all(program.parent().unwrap()).unwrap();
    fs::copy(YT_DLP.installed(&install::tools(&machine)).path, program).unwrap();
    let sandbox = desk.sandbox();
    let capabilities = Capabilities::new(&desk.platform, &sandbox, Path::new("/"));
    if capabilities.of(Kind::Video).extent == Extent::None {
        println!("skipped: a video needs Node here");
        return;
    }
    let mut answer: Value =
        serde_json::from_str(include_str!("fixtures/video/video.json")).unwrap();
    answer["subtitles"]["en"][0]["data"] = include_str!("fixtures/video/by-hand.json3").into();
    let site = Answered {
        sandbox: desk.sandbox(),
        answer: answer.to_string(),
    };
    let link = Link::parse("https://youtu.be/-Paperboat1").unwrap();
    let clock = FakeClock::new(Timestamp::from_second(1_790_000_000).unwrap());
    let state = desk.platform.state_dir().join("fetch");
    fs::create_dir_all(&state).unwrap();
    fs::write(state.join("yt-dlp.last"), clock.now().to_string()).unwrap();

    let fetched = Video::new(&desk.platform, &site, &clock, capabilities, &desk.work())
        .fetch(&link)
        .unwrap();

    assert_eq!(fetched.source, "yt-dlp captions, made by a person");
    let text = fetched.text.as_str();
    assert!(
        text.contains("Transcript:\n0:00 Lay the sheet flat.\n0:02 Fold it in half,"),
        "{text}"
    );
}

struct Downloaded<'a> {
    sandbox: Sandbox<'a>,
    answer: String,
    video: PathBuf,
}

impl Runner for Downloaded<'_> {
    fn ready(&self) -> Result<(), Failure> {
        self.sandbox.ready()
    }

    fn run(&self, stage: &Stage, work: &Path) -> Result<Ran, Failure> {
        let ran = |output: &str| Ran {
            ending: Ending::Exited(0),
            output: output.as_bytes().to_vec(),
            errors: Vec::new(),
            traffic: Traffic::default(),
        };
        if stage.args.iter().any(|arg| arg == "-J") {
            return Ok(ran(&self.answer));
        }
        if stage.args.iter().any(|arg| arg == "--load-info-json") {
            fs::copy(&self.video, work.join("video")).unwrap();
            return Ok(ran(""));
        }
        self.sandbox.run(stage, work)
    }
}

fn pixel(png: &[u8], x: usize, y: usize) -> [u8; 3] {
    let mut reader = png::Decoder::new(io::Cursor::new(png)).read_info().unwrap();
    let mut pixels = vec![0; reader.output_buffer_size().unwrap()];
    let frame = reader.next_frame(&mut pixels).unwrap();
    assert_eq!((frame.width, frame.height), (64, 48));
    let at = (y * 64 + x) * 3;
    [pixels[at], pixels[at + 1], pixels[at + 2]]
}

fn looked_in_the_sandbox(desk: &Desk, video: PathBuf, look: &Look) -> Fetched {
    let pin = Pin {
        size: YT_DLP.name.len().try_into().unwrap(),
        sha256: sha256_hex(YT_DLP.name.as_bytes()).leak(),
        ..YT_DLP
    };
    let program = pin.installed(&install::tools(&desk.platform)).path;
    fs::create_dir_all(program.parent().unwrap()).unwrap();
    fs::write(&program, YT_DLP.name).unwrap();
    fs::set_permissions(&program, Permissions::from_mode(0o755)).unwrap();
    let clock = FakeClock::new(Timestamp::from_second(1_790_000_000).unwrap());
    let state = desk.platform.state_dir().join("fetch");
    fs::create_dir_all(&state).unwrap();
    fs::write(state.join("yt-dlp.last"), clock.now().to_string()).unwrap();
    let site = Downloaded {
        sandbox: desk.sandbox(),
        answer: serde_json::json!({
            "title": "Video by lantern.kitchen",
            "duration": 2.0,
            "formats": [{ "format_id": "1", "url": "https://scontent-a.cdninstagram.com/v" }],
        })
        .to_string(),
        video,
    };
    let pins = [pin];
    let capabilities = Capabilities::new(&desk.platform, &site, Path::new("/")).with_pins(&pins);
    let link = Link::parse("https://www.instagram.com/reel/Cinvented01/").unwrap();
    Reel::new(&desk.platform, &site, &clock, capabilities, &desk.work())
        .look(&link, NonZeroUsize::MIN, look)
        .unwrap()
}

fn made(desk: &Desk, inputs: &[&str]) -> PathBuf {
    let video = desk.root.path().join("made.mkv");
    let mut ffmpeg = Command::new("/usr/bin/ffmpeg");
    ffmpeg.args(["-nostdin", "-v", "error"]);
    for input in inputs {
        ffmpeg.args(["-f", "lavfi", "-i", input]);
    }
    let joined = (0..inputs.len()).map(|input| format!("[{input}:v]"));
    let concat = format!(
        "{}concat=n={}:v=1:a=0",
        joined.collect::<String>(),
        inputs.len()
    );
    let made = ffmpeg
        .args(["-filter_complex", &concat, "-c:v", "ffv1"])
        .arg(&video)
        .status()
        .unwrap();
    assert!(made.success());
    video
}

#[test]
fn a_reels_frames_are_cut_by_the_real_ffmpeg_at_the_times_asked_for() {
    let Some(desk) = Desk::open() else { return };
    if !Path::new("/usr/bin/ffmpeg").is_file() {
        println!("skipped: ffmpeg is not installed here");
        return;
    }
    let video = made(
        &desk,
        &[
            "color=c=red:s=64x48:r=10:d=1",
            "color=c=blue:s=64x48:r=10:d=1",
        ],
    );
    let look = Look::At(Moments::parse("0:00,0:01,0:05").unwrap());

    let fetched = looked_in_the_sandbox(&desk, video, &look);

    let shown = fetched.images.iter().map(|image| image.shows.to_string());
    assert_eq!(
        shown.collect::<Vec<_>>(),
        ["frame at 0:00", "frame at 0:01"]
    );
    let [red, green, blue] = pixel(&fetched.images[0].png, 32, 24);
    assert!(red > 200 && green < 40 && blue < 40, "{red} {green} {blue}");
    let [red, green, blue] = pixel(&fetched.images[1].png, 32, 24);
    assert!(red < 40 && green < 40 && blue > 200, "{red} {green} {blue}");
    let missing = fetched.missing.iter().map(ToString::to_string);
    assert_eq!(
        missing.collect::<Vec<_>>(),
        ["no frame at 0:05: the video ends before it"]
    );
}

#[test]
fn the_real_ffmpeg_finds_a_line_of_text_on_a_still_background_and_a_hard_cut() {
    let Some(desk) = Desk::open() else { return };
    if !Path::new("/usr/bin/ffmpeg").is_file() {
        println!("skipped: ffmpeg is not installed here");
        return;
    }
    let video = made(
        &desk,
        &[
            "color=c=gray:s=320x240:r=25:d=2.5",
            "color=c=gray:s=320x240:r=25:d=3,drawbox=x=20:y=20:w=80:h=12:color=white:t=fill",
            "color=c=navy:s=320x240:r=25:d=2.5",
        ],
    );

    let fetched = looked_in_the_sandbox(&desk, video, &Look::Changes);

    assert_eq!(
        fetched.text.as_str(),
        "The picture changes at:\n0:00\n0:03\n0:06"
    );
    assert_eq!(fetched.source, "yt-dlp changes");
    assert_eq!(fetched.images, []);
}

const SUMS: &[u8] = include_bytes!("fixtures/yt-dlp/SHA2-256SUMS");
const SIGNATURE: &[u8] = include_bytes!("fixtures/yt-dlp/SHA2-256SUMS.sig");

struct Signed<'a> {
    sandbox: Sandbox<'a>,
    sums: &'a [u8],
    signature: &'a [u8],
    asked_for_the_program: Cell<bool>,
}

impl Runner for Signed<'_> {
    fn ready(&self) -> Result<(), Failure> {
        self.sandbox.ready()
    }

    fn run(&self, stage: &Stage, work: &Path) -> Result<Ran, Failure> {
        if stage.program.ends_with("gpgv") {
            return self.sandbox.run(stage, work);
        }
        let asked = stage.args.last().unwrap().to_str().unwrap();
        let name = asked.rsplit('/').next().unwrap();
        let answer = match name {
            "latest" => Recorded::printing(r#"{"tag_name": "2026.12.06"}"#),
            "SHA2-256SUMS" => Recorded::printing("").leaving(name, self.sums),
            "SHA2-256SUMS.sig" => Recorded::printing("").leaving(name, self.signature),
            _ => Recorded::printing("").exiting(22),
        };
        if name == "yt-dlp_linux" {
            self.asked_for_the_program.set(true);
        }
        FakeRunner::new([answer]).run(stage, work)
    }
}

#[test]
fn only_yt_dlps_own_signature_of_its_checksum_list_is_accepted() {
    let altered = [SUMS, b"\n"].concat();
    for (why, sums, signature, accepted) in [
        ("the list of the release 2026.12.06", SUMS, SIGNATURE, true),
        ("an altered list", &altered, SIGNATURE, false),
        ("no signature in the file", SUMS, b"", false),
    ] {
        let Some(desk) = Desk::open() else { return };
        let older = Pin {
            version: "2026.11.01",
            size: 6,
            sha256: sha256_hex(b"yt-dlp").leak(),
            ..YT_DLP
        };
        let program = older.installed(&install::tools(&desk.platform)).path;
        fs::create_dir_all(program.parent().unwrap()).unwrap();
        fs::write(&program, "yt-dlp").unwrap();
        fs::set_permissions(&program, Permissions::from_mode(0o755)).unwrap();
        let runner = Signed {
            sandbox: desk.sandbox(),
            sums,
            signature,
            asked_for_the_program: Cell::new(false),
        };
        let pins = [older];
        let capabilities =
            Capabilities::new(&desk.platform, &runner, Path::new("/")).with_pins(&pins);
        let clock = FakeClock::new(Timestamp::from_second(1_790_000_000).unwrap());
        let link = Link::parse("https://www.instagram.com/reel/Cinvented01/").unwrap();

        let _ = Reel::new(&desk.platform, &runner, &clock, capabilities, &desk.work()).fetch(&link);

        assert_eq!(runner.asked_for_the_program.get(), accepted, "{why}");
    }
}

const PLANTED: &str = "planted-login";

struct TellsItsEnvironment<'a> {
    sandbox: Sandbox<'a>,
    asked: RefCell<Vec<(Stage, String)>>,
}

impl Runner for TellsItsEnvironment<'_> {
    fn ready(&self) -> Result<(), Failure> {
        self.sandbox.ready()
    }

    fn run(&self, stage: &Stage, work: &Path) -> Result<Ran, Failure> {
        let environment = Stage {
            program: "/usr/bin/env".into(),
            args: Vec::new(),
            ..stage.clone()
        };
        let ran = self.sandbox.run(&environment, work)?;
        let said = String::from_utf8(ran.output.clone()).unwrap();
        self.asked.borrow_mut().push((stage.clone(), said));
        Ok(Ran {
            output: br#"{"full_name": "some-owner/paper-boat"}
200 59"#
                .to_vec(),
            ..ran
        })
    }
}

#[test]
fn no_request_for_a_repository_carries_the_callers_github_token() {
    if env::var_os("GH_TOKEN").is_none_or(|token| token != PLANTED) {
        let again = Command::new(env::current_exe().unwrap())
            .args([
                "no_request_for_a_repository_carries_the_callers_github_token",
                "--exact",
                "--nocapture",
            ])
            .env("GH_TOKEN", PLANTED)
            .env("GITHUB_TOKEN", PLANTED)
            .output()
            .unwrap();
        let said = String::from_utf8_lossy(&again.stdout);
        let errors = String::from_utf8_lossy(&again.stderr);
        println!("{said}");
        assert!(again.status.success(), "{errors}");
        assert!(said.contains("test result: ok. 1 passed"));
        return;
    }
    let Some(desk) = Desk::open() else { return };
    let sandbox = desk.sandbox();
    let capabilities = Capabilities::new(&desk.platform, &sandbox, Path::new("/"));
    let github = TellsItsEnvironment {
        sandbox: desk.sandbox(),
        asked: RefCell::default(),
    };
    let link = Link::parse("https://github.com/some-owner/paper-boat").unwrap();

    Repository::new(&github, capabilities, &desk.work())
        .fetch(&link)
        .unwrap();

    let asked = github.asked.into_inner();
    assert_eq!(asked.len(), 5);
    for (stage, environment) in asked {
        assert_eq!(stage.program, Path::new("/usr/bin/curl"));
        let request = format!("{stage:?}");
        for login in [PLANTED, "Authorization", "--oauth2", "--netrc", "--user\""] {
            assert!(!request.contains(login), "{request}");
        }
        assert!(environment.contains("HOME=/tmp"), "{environment}");
        assert!(!environment.contains("TOKEN"), "{environment}");
        assert!(!environment.contains(PLANTED), "{environment}");
    }
}
