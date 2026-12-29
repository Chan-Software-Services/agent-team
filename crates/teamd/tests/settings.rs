#![cfg(test)]

mod support;

use std::cell::RefCell;
use std::env;
use std::fs::{self, File};
use std::os::unix::fs::{PermissionsExt, symlink};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant, SystemTime};

use serde_json::{Value, json};
use support::{Layout, Served, UID};
use team_api::client::{Client, Next};
use team_api::door::{DoorFailure, DoorFailureClass, DoorWork, PostAnswer, result};
use team_api::wire::{DoorJob, DoorJobResult, StreamFrame};
use team_clock::{Clock, FakeClock, SystemClock, Timestamp};
use team_core::settings::question_id;
use team_model::chain::sha256_hex;
use team_model::ids::{DoorKind, DoorRef, Ts};
use team_model::setting::MachineSetting;
use team_platform::fake::FakePlatform;
use team_platform::socket::Peer;
use team_platform::{Environment, Platform};
use teamd::{doors, settings};

const HERE: &str = "box-1";
const GOOD: &str = "{\"reserve_cores\":2.25}\n";
const BROKEN: &str = "{\"spare_cores\": 2}\n";
const WITHHELD: &str = "(withheld: it looks like a secret)";

thread_local! {
    static LOGGING: RefCell<Option<tracing::subscriber::DefaultGuard>> = const { RefCell::new(None) };
}

#[derive(Default)]
struct Posts {
    texts: Vec<String>,
    down: bool,
}

impl Posts {
    fn answer(&mut self, work: &DoorWork) -> DoorJobResult {
        let DoorWork::Post(job) = work else {
            panic!("not a job a repair sends: {work:?}");
        };
        let mut answer = PostAnswer {
            messages: Vec::new(),
            attachments: Vec::new(),
            failure: None,
        };
        if self.down {
            self.down = false;
            answer.failure = Some(DoorFailure::new(DoorFailureClass::Unavailable, "down"));
        } else {
            self.texts.push(job.text.clone());
            let id = format!("{}", 800 + self.texts.len());
            answer.messages = vec![DoorRef::discord(&id).expect("an id")];
        }
        result(&answer)
    }
}

fn locked(posts: &Mutex<Posts>) -> MutexGuard<'_, Posts> {
    posts.lock().expect("the posts")
}

fn time(text: &str) -> Timestamp {
    text.parse().expect("a time")
}

fn wait_for(what: &str, done: impl Fn() -> bool) {
    let limit = Instant::now() + Duration::from_secs(30);
    while !done() {
        assert!(Instant::now() < limit, "{what} never came");
        thread::sleep(Duration::from_millis(5));
    }
}

fn program(name: &str) -> PathBuf {
    env::split_paths(&env::var_os("PATH").expect("a PATH"))
        .map(|directory| directory.join(name))
        .find(|candidate| candidate.is_file())
        .expect("the program is installed")
}

fn script(path: &Path, body: &str) {
    fs::write(path, format!("#!/bin/sh\n{body}\n")).expect("a script");
    fs::set_permissions(path, fs::Permissions::from_mode(0o755)).expect("it can be run");
}

fn jq(root: &Path, first: &str) {
    script(
        &root.join("programs/jq"),
        &format!("{first}\nexec '{}' \"$@\"", program("jq").display()),
    );
}

fn hold(platform: &dyn Platform, holder: &str) {
    let state = platform.state_dir();
    fs::create_dir_all(&state).expect("the state directory");
    let since = format!("{:.0}", SystemClock.now());
    fs::write(
        state.join("probe.json"),
        json!({"checked_at": since, "reachable": true, "tip": null, "lease": null}).to_string(),
    )
    .expect("the lease watch's probe");
    fs::write(
        state.join("lease.json"),
        json!({"commit": "c0ffee", "holder": holder, "epoch": 1, "state": "held",
            "taken_at": since, "written_at": since})
        .to_string(),
    )
    .expect("the lease record");
}

fn layout() -> Layout {
    let mut layout = Layout::new(Some(std::process::id())).ledger("");
    let root = layout.root.path().to_path_buf();
    fs::create_dir_all(root.join("programs")).expect("the programs");
    jq(&root, "");
    let environment = Environment {
        search_path: Some(root.join("programs").into_os_string()),
        ..Environment::inside(&root)
    };
    let platform = FakePlatform::with_environment(&root, environment).expect("the fake platform");
    platform.set_peer(Some(Peer {
        uid: UID,
        gid: UID,
        pid: Some(std::process::id()),
    }));
    fs::create_dir_all(platform.runtime_dir()).expect("the runtime directory");
    layout.platform = Arc::new(platform);
    let libraries = layout.code.join("bin/lib");
    fs::create_dir_all(&libraries).expect("the code's libraries");
    for library in ["capacity.jq", "stack.jq"] {
        let checkout = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../bin/lib");
        fs::copy(checkout.join(library), libraries.join(library)).expect("a library");
    }
    script(&libraries.join("content-scan"), "exit 0");
    let config = layout.platform.config_dir();
    fs::create_dir_all(&config).expect("the config directory");
    fs::write(config.join("machine"), format!("{HERE}\n")).expect("the machine is named");
    fs::write(config.join("home"), format!("{}\n", layout.home.display()))
        .expect("the team home is named");
    fs::write(
        layout.home.join("zone.json"),
        json!({"zone": "UTC", "machines": {}}).to_string(),
    )
    .expect("Daniel's zone");
    layout
}

fn sha(text: &str) -> String {
    sha256_hex(text.as_bytes())
}

fn said(state: &str, text: &str) -> (String, String) {
    (state.to_owned(), sha(text))
}

fn line(ts: &str, event: &str, fields: Value) -> String {
    let mut line = fields;
    line["ts"] = json!(ts);
    line["task"] = json!("team");
    line["event"] = json!(event);
    format!("{line}\n")
}

fn first_good(ts: &str) -> String {
    line(
        ts,
        "setting",
        json!({"name": "capacity", "machine": HERE, "state": "good", "sha": sha(GOOD),
            "settled": "first"}),
    )
}

fn cut_short_at(ts: &str) -> String {
    line(
        ts,
        "setting",
        json!({"name": "capacity", "machine": HERE, "state": "broken", "sha": sha(BROKEN),
            "was": sha(GOOD), "problem": "capacity.json: spare_cores is not a setting"}),
    )
}

fn repaired_at(ts: &str) -> String {
    line(
        ts,
        "setting",
        json!({"name": "capacity", "machine": HERE, "state": "repaired", "sha": sha(GOOD),
            "was": sha(BROKEN)}),
    )
}

fn keep_beforehand(layout: &Layout, text: &str) {
    let copies = layout.platform.state_dir().join("settings");
    fs::create_dir_all(&copies).expect("the kept copies");
    fs::write(copies.join(sha(text)), text).expect("a kept copy");
}

struct Town {
    served: Served,
    clock: Arc<FakeClock>,
    posts: Arc<Mutex<Posts>>,
    logging: tracing::Dispatch,
    runtime: tokio::runtime::Runtime,
    stop: Arc<AtomicBool>,
    door: Option<JoinHandle<()>>,
}

impl Drop for Town {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::SeqCst);
        if let Some(door) = self.door.take() {
            let _ignored = door.join();
        }
    }
}

impl Town {
    fn new(now: &str) -> Town {
        Town::serve(layout(), now)
    }

    fn serve(layout: Layout, now: &str) -> Town {
        hold(layout.platform.as_ref(), HERE);
        let clock = Arc::new(FakeClock::new(time(now)));
        let mut parts = layout.parts();
        parts.clock = Arc::clone(&clock) as _;
        let served = layout.serve(parts);
        let platform = Arc::clone(served.platform());
        doors::write_token(platform.as_ref(), DoorKind::Discord, false)
            .expect("the token is written");
        assert!(served.shared.doors.reload(platform.as_ref()).is_empty());
        let token = fs::read_to_string(doors::token_path(platform.as_ref(), DoorKind::Discord))
            .expect("the token reads");
        let door = Client::connect_as_door(&platform.runtime_dir(), served.home(), token.trim())
            .expect("the door connects");
        let posts = Arc::new(Mutex::new(Posts::default()));
        let stop = Arc::new(AtomicBool::new(false));
        let door = {
            let (posts, stop) = (Arc::clone(&posts), Arc::clone(&stop));
            thread::spawn(move || {
                let mut events = door.events(None).expect("the job stream");
                while !stop.load(Ordering::SeqCst) {
                    match door.next_within(&mut events, Duration::from_millis(20)) {
                        Ok(Next::Frame(StreamFrame::Job { data })) => {
                            let DoorJob { id, work, .. } = data;
                            let answer = locked(&posts).answer(&work);
                            door.door_result(&id, &answer).expect("teamd takes it");
                        }
                        Ok(Next::Ended) | Err(_) => break,
                        Ok(_) => {}
                    }
                }
            })
        };
        wait_for("the door's stream", || {
            served.shared.doors.connected(DoorKind::Discord)
        });
        let log = served.log.clone();
        let logging = tracing::Dispatch::new(
            tracing_subscriber::fmt()
                .with_ansi(false)
                .with_writer(move || log.clone())
                .finish(),
        );
        let for_threads = logging.clone();
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .on_thread_start(move || {
                let guard = tracing::dispatcher::set_default(&for_threads);
                LOGGING.with(|held| *held.borrow_mut() = Some(guard));
            })
            .build()
            .expect("a runtime");
        Town {
            served,
            clock,
            posts,
            logging,
            runtime,
            stop,
            door: Some(door),
        }
    }

    fn root(&self) -> &Path {
        self.served.layout.root.path()
    }

    fn setting(&self, name: &str) -> PathBuf {
        self.served.platform().config_dir().join(name)
    }

    fn copy_of(&self, text: &str) -> PathBuf {
        let state = self.served.platform().state_dir();
        state.join("settings").join(sha(text))
    }

    fn at(&self, now: &str) {
        self.clock.set(time(now));
    }

    fn write(&self, name: &str, text: &str) {
        let path = self.setting(name);
        fs::write(&path, text).expect("the setting is written");
        File::options()
            .write(true)
            .open(&path)
            .expect("the setting opens")
            .set_modified(
                SystemTime::UNIX_EPOCH
                    + Duration::from_secs(self.clock.now().as_second().unsigned_abs()),
            )
            .expect("the time it was written");
    }

    fn read(&self, name: &str) -> String {
        fs::read_to_string(self.setting(name)).expect("the setting reads")
    }

    fn good_at_nine_then_broken_at_two(&self) {
        self.write("capacity.json", GOOD);
        self.beat_at("2026-12-25T09:10:00Z");
        self.at("2026-12-25T14:03:59Z");
        self.write("capacity.json", BROKEN);
    }

    fn beat_at(&self, now: &str) {
        self.at(now);
        tracing::dispatcher::with_default(&self.logging, || {
            self.runtime
                .block_on(settings::beat(Arc::clone(&self.served.shared)));
        });
    }

    fn events(&self) -> Vec<Value> {
        fs::read_to_string(self.served.home().join("ledger.jsonl"))
            .expect("the ledger")
            .lines()
            .map(|line| serde_json::from_str(line).expect("a ledger line"))
            .collect()
    }

    fn count(&self, event: &str) -> usize {
        self.events()
            .iter()
            .filter(|line| line["event"] == event)
            .count()
    }

    fn lines_of(&self, name: &str) -> Vec<(String, String)> {
        self.events()
            .iter()
            .filter(|line| line["event"] == "setting" && line["name"] == name)
            .map(|line| {
                let mut said = line["state"].as_str().expect("a state").to_owned();
                for more in [&line["settled"], &line["why"]] {
                    if let Some(more) = more.as_str() {
                        said = format!("{said} {more}");
                    }
                }
                let sha = line["sha"].as_str().expect("a sha").to_owned();
                (said, sha)
            })
            .collect()
    }

    fn problems(&self) -> Vec<String> {
        self.events()
            .iter()
            .filter(|line| line["event"] == "setting")
            .filter_map(|line| line["problem"].as_str().map(str::to_owned))
            .collect()
    }

    fn posts(&self) -> Vec<String> {
        locked(&self.posts).texts.clone()
    }

    fn one_post(&self) -> String {
        let posts = self.posts();
        let [post] = posts.as_slice() else {
            panic!("not one post: {posts:?}");
        };
        post.clone()
    }
}

fn is_put_back(name: &str, good: Option<&str>, broken: &str, problem: &str, put: &str) {
    let town = Town::new("2026-12-25T09:09:00Z");
    if let Some(good) = good {
        town.write(name, good);
    }
    town.beat_at("2026-12-25T09:10:00Z");
    town.at("2026-12-25T14:03:59Z");
    town.write(name, broken);
    town.beat_at("2026-12-25T14:05:00Z");

    match good {
        Some(good) => assert_eq!(town.read(name), good),
        None => assert!(!town.setting(name).exists()),
    }
    assert_eq!(town.count("item-opened"), 0);
    let post = town.one_post();
    let words = format!(
        "`{name}` on {HERE} was broken, so I put it back at 14:05.\n\
         What broke: {problem}\nPut back: {put}\n"
    );
    assert!(post.starts_with(&words), "{post}");
}

#[test]
fn a_setting_broken_by_a_key_nothing_knows_is_put_back_and_said_in_one_post() {
    let town = Town::new("2026-12-25T09:09:00Z");
    town.good_at_nine_then_broken_at_two();
    town.beat_at("2026-12-25T14:05:00Z");

    assert_eq!(town.read("capacity.json"), GOOD);
    assert_eq!(town.count("item-opened"), 0);
    assert_eq!(
        town.lines_of("capacity"),
        [
            said("good first", GOOD),
            said("broken", BROKEN),
            said("repaired", GOOD),
        ]
    );
    let problem = "capacity.json: spare_cores is not a setting (they are: full_share, \
        minor_share, reserve_gib, reserve_cores, auto_full_free, auto_none_below, rise_minutes, \
        session_gib, heavy_gib, test_gib, gate_gib, m";
    let post = format!(
        "`capacity.json` on box-1 was broken, so I put it back at 14:05.\n\
        What broke: {problem}\n\
        Put back: the settings in force since Fri 2026-12-25 09:10: {{\"reserve_cores\":2.25}}\n\
        To undo: take the text kept in `~/.local/state/agent-team/settings/{broken}`, correct \
        it, and save it as `~/.config/agent-team/capacity.json`. A text that is still broken is \
        not kept: I put the file back at most twice in 24 hours, and then ask.",
        broken = sha(BROKEN)
    );
    assert_eq!(town.posts(), [post]);
    town.beat_at("2026-12-25T14:10:00Z");
    assert_eq!(town.posts().len(), 1);
    assert_eq!(town.lines_of("capacity").len(), 3);
}

#[test]
fn a_broken_stack_json_is_put_back() {
    is_put_back(
        "stack.json",
        Some("{\"stack_cap\":2}\n"),
        "{\"stack_cap\":0}\n",
        "stack.json: stack_cap must be a whole number of 1 or more, not 0",
        "the settings in force since Fri 2026-12-25 09:10: {\"stack_cap\":2}",
    );
}

#[test]
fn a_setting_that_is_not_json_is_put_back() {
    is_put_back(
        "capacity.json",
        Some(GOOD),
        "{\"reserve_cores\": ",
        "capacity.json is not JSON",
        "the settings in force since Fri 2026-12-25 09:10: {\"reserve_cores\":2.25}",
    );
}

#[test]
fn an_empty_setting_file_is_broken_and_put_back() {
    is_put_back(
        "capacity.json",
        Some(GOOD),
        "",
        "capacity.json is not one JSON object",
        "the settings in force since Fri 2026-12-25 09:10: {\"reserve_cores\":2.25}",
    );
}

#[test]
fn a_file_broken_after_a_good_state_with_none_is_removed() {
    is_put_back(
        "capacity.json",
        None,
        "{\"reserve_cores\": ",
        "capacity.json is not JSON",
        "no file, so every setting is at its default again, as since Fri 2026-12-25 09:10",
    );
}

#[test]
fn a_setting_reached_through_a_link_is_put_back_and_stays_a_link() {
    let town = Town::new("2026-12-25T09:09:00Z");
    let elsewhere = town.root().join("elsewhere.json");
    fs::write(&elsewhere, "").expect("the file linked to");
    symlink(&elsewhere, town.setting("capacity.json")).expect("a link");
    town.good_at_nine_then_broken_at_two();
    town.beat_at("2026-12-25T14:05:00Z");

    let link = fs::symlink_metadata(town.setting("capacity.json")).expect("the link");
    assert!(link.file_type().is_symlink());
    assert_eq!(fs::read_to_string(&elsewhere).expect("it reads"), GOOD);
    assert_eq!(town.posts().len(), 1);
}

#[test]
fn a_good_copy_with_a_key_only_the_library_names_comes_back_byte_for_byte() {
    let layout = layout();
    let library = layout.code.join("bin/lib/capacity.jq");
    let rules = fs::read_to_string(&library).expect("the library");
    let known = "reserve_cores: \"amount\",";
    assert!(rules.contains(known));
    fs::write(
        &library,
        rules.replace(known, &format!("{known} added_later: \"amount\",")),
    )
    .expect("a library with one more key");
    let town = Town::serve(layout, "2026-12-25T09:09:00Z");
    let good = "{ \"added_later\": 3,\n  \"reserve_cores\": 2.250 }\n\n";
    town.write("capacity.json", good);
    town.beat_at("2026-12-25T09:10:00Z");
    town.at("2026-12-25T14:03:59Z");
    town.write("capacity.json", BROKEN);
    town.beat_at("2026-12-25T14:05:00Z");

    assert_eq!(town.read("capacity.json"), good);
}

#[test]
fn a_repair_stopped_before_its_write_is_made_by_the_next_beat_as_the_second_of_two() {
    let layout = layout();
    keep_beforehand(&layout, GOOD);
    let ledger = format!(
        "{}{}",
        first_good("2026-12-25T09:10:00Z"),
        cut_short_at("2026-12-25T14:00:00Z")
    );
    let town = Town::serve(layout.ledger(&ledger), "2026-12-25T14:00:00Z");
    town.write("capacity.json", BROKEN);
    town.beat_at("2026-12-25T14:05:00Z");

    assert_eq!(town.read("capacity.json"), GOOD);
    town.at("2026-12-25T15:00:00Z");
    town.write("capacity.json", BROKEN);
    town.beat_at("2026-12-25T15:05:00Z");

    assert_eq!(town.read("capacity.json"), BROKEN);
    assert_eq!(
        town.lines_of("capacity"),
        [
            said("good first", GOOD),
            said("broken", BROKEN),
            said("broken", BROKEN),
            said("repaired", GOOD),
            said("broken twice", BROKEN),
        ]
    );
    assert_eq!(town.posts().len(), 1);
}

#[test]
fn a_repair_stopped_after_its_write_is_logged_and_said_by_the_next_beat() {
    let layout = layout();
    keep_beforehand(&layout, GOOD);
    let ledger = format!(
        "{}{}",
        first_good("2026-12-25T09:10:00Z"),
        cut_short_at("2026-12-25T14:00:00Z")
    );
    let town = Town::serve(layout.ledger(&ledger), "2026-12-25T14:00:00Z");
    town.write("capacity.json", GOOD);
    town.beat_at("2026-12-25T14:05:00Z");

    assert_eq!(
        town.lines_of("capacity"),
        [
            said("good first", GOOD),
            said("broken", BROKEN),
            said("repaired", GOOD),
        ]
    );
    let post = town.one_post();
    assert!(
        post.contains("since Fri 2026-12-25 09:10: {\"reserve_cores\":2.25}"),
        "{post}"
    );
}

#[test]
fn a_post_stopped_before_its_settle_is_posted_again_by_the_next_beat() {
    let layout = layout();
    keep_beforehand(&layout, GOOD);
    let ledger = format!(
        "{}{}{}{}",
        first_good("2026-12-25T09:10:00Z"),
        cut_short_at("2026-12-25T14:00:00Z"),
        repaired_at("2026-12-25T14:00:01Z"),
        line(
            "2026-12-25T14:00:02Z",
            "effect-claimed",
            json!({"effect": "door-post", "target": "coordinator",
                "key": "setting/capacity/2026-12-25T14:00:01Z"}),
        )
    );
    let town = Town::serve(layout.ledger(&ledger), "2026-12-25T14:01:00Z");
    town.write("capacity.json", GOOD);
    town.beat_at("2026-12-25T14:05:00Z");
    town.beat_at("2026-12-25T14:10:00Z");

    assert_eq!(town.posts().len(), 1);
    assert_eq!(town.lines_of("capacity").len(), 3);
}

#[test]
fn two_beats_at_once_make_one_repair_and_one_post() {
    let town = Town::new("2026-12-25T09:09:00Z");
    town.good_at_nine_then_broken_at_two();
    town.at("2026-12-25T14:05:00Z");
    town.runtime.block_on(async {
        tokio::join!(
            settings::beat(Arc::clone(&town.served.shared)),
            settings::beat(Arc::clone(&town.served.shared)),
        );
    });

    assert_eq!(town.read("capacity.json"), GOOD);
    assert_eq!(town.lines_of("capacity").len(), 3);
    assert_eq!(town.posts().len(), 1);
}

#[test]
fn a_file_written_between_its_judgment_and_its_repair_is_left_alone() {
    let town = Town::new("2026-12-25T09:09:00Z");
    town.good_at_nine_then_broken_at_two();
    let written = town.root().join("write-meanwhile");
    fs::write(&written, "").expect("the flag");
    let newer = "{\"reserve_cores\": 5}";
    jq(
        town.root(),
        &format!(
            "if [ -f '{flag}' ]; then /bin/rm '{flag}'; printf '%s\\n' '{newer}' > '{setting}'; \
             /usr/bin/touch -d '2026-12-25T14:05:00Z' '{setting}'; fi",
            flag = written.display(),
            setting = town.setting("capacity.json").display(),
        ),
    );
    town.beat_at("2026-12-25T14:05:00Z");

    assert_eq!(town.read("capacity.json"), format!("{newer}\n"));
    assert_eq!(town.lines_of("capacity"), [said("good first", GOOD)]);
    assert_eq!(town.posts(), Vec::<String>::new());
}

#[test]
fn a_machine_without_the_lease_leaves_a_broken_file() {
    let town = Town::new("2026-12-25T09:09:00Z");
    town.good_at_nine_then_broken_at_two();
    hold(town.served.platform().as_ref(), "box-2");
    town.beat_at("2026-12-25T14:05:00Z");

    assert_eq!(town.read("capacity.json"), BROKEN);
    assert_eq!(town.lines_of("capacity"), [said("good first", GOOD)]);
    assert_eq!(town.posts(), Vec::<String>::new());
}

#[test]
fn while_jq_fails_nothing_is_logged_and_the_file_is_put_back_once_it_runs() {
    let town = Town::new("2026-12-25T09:09:00Z");
    town.good_at_nine_then_broken_at_two();
    jq(town.root(), "exit 5");
    town.beat_at("2026-12-25T14:05:00Z");

    assert_eq!(town.read("capacity.json"), BROKEN);
    assert_eq!(town.lines_of("capacity"), [said("good first", GOOD)]);
    let log = town.served.log.text();
    assert!(log.contains("a setting could not be judged"), "{log}");

    jq(town.root(), "");
    town.beat_at("2026-12-25T14:10:00Z");
    assert_eq!(town.read("capacity.json"), GOOD);
    assert_eq!(town.posts().len(), 1);
}

#[test]
fn a_repair_made_while_discord_is_down_is_posted_at_the_next_beat() {
    let town = Town::new("2026-12-25T09:09:00Z");
    town.good_at_nine_then_broken_at_two();
    locked(&town.posts).down = true;
    town.beat_at("2026-12-25T14:05:00Z");

    assert_eq!(town.read("capacity.json"), GOOD);
    assert_eq!(town.posts(), Vec::<String>::new());

    town.beat_at("2026-12-25T14:10:00Z");
    let post = town.one_post();
    assert!(post.contains("so I put it back at 14:05."), "{post}");
    assert_eq!(town.lines_of("capacity").len(), 3);
}

#[test]
fn a_post_whose_kept_copy_is_gone_does_not_say_there_is_no_file() {
    let ledger = format!(
        "{}{}{}",
        first_good("2026-12-25T09:00:00Z"),
        cut_short_at("2026-12-25T14:00:00Z"),
        repaired_at("2026-12-25T14:00:01Z")
    );
    let town = Town::serve(layout().ledger(&ledger), "2026-12-25T14:01:00Z");
    town.write("capacity.json", "{\"reserve_cores\":3}\n");
    town.beat_at("2026-12-25T14:05:00Z");

    let post = town.one_post();
    assert!(
        post.contains(
            "Put back: the settings in force since Fri 2026-12-25 09:00: (its kept copy is gone)"
        ),
        "{post}"
    );
}

#[test]
fn a_setting_directory_that_cannot_be_written_is_logged_and_nothing_is_said() {
    let town = Town::new("2026-12-25T09:09:00Z");
    town.good_at_nine_then_broken_at_two();
    let config = town.served.platform().config_dir();
    fs::set_permissions(&config, fs::Permissions::from_mode(0o500)).expect("it is closed");
    town.beat_at("2026-12-25T14:05:00Z");
    fs::set_permissions(&config, fs::Permissions::from_mode(0o700)).expect("it is opened");

    assert_eq!(town.read("capacity.json"), BROKEN);
    assert_eq!(
        town.lines_of("capacity"),
        [
            said("good first", GOOD),
            said("broken", BROKEN),
            said("broken failed", BROKEN),
        ]
    );
    let problems = town.problems();
    assert!(
        problems
            .last()
            .is_some_and(|last| last.contains("; putting it back failed: ")),
        "{problems:?}"
    );
    assert_eq!(town.posts(), Vec::<String>::new());
}

#[test]
fn a_file_whose_copy_cannot_be_kept_is_put_back_once_it_can() {
    let town = Town::new("2026-12-25T09:09:00Z");
    town.good_at_nine_then_broken_at_two();
    fs::create_dir_all(town.copy_of(BROKEN)).expect("something in the copy's place");
    town.beat_at("2026-12-25T14:05:00Z");

    assert_eq!(town.read("capacity.json"), BROKEN);
    assert_eq!(town.lines_of("capacity"), [said("good first", GOOD)]);

    fs::remove_dir(town.copy_of(BROKEN)).expect("it is gone");
    town.beat_at("2026-12-25T14:10:00Z");
    assert_eq!(town.read("capacity.json"), GOOD);
}

#[test]
fn a_kept_copy_that_was_altered_or_deleted_is_not_written_back() {
    for altered in [Some("{\"reserve_cores\":9}\n"), None] {
        let town = Town::new("2026-12-25T09:09:00Z");
        town.good_at_nine_then_broken_at_two();
        match altered {
            Some(text) => fs::write(town.copy_of(GOOD), text).expect("the copy is altered"),
            None => fs::remove_file(town.copy_of(GOOD)).expect("the copy is deleted"),
        }
        town.beat_at("2026-12-25T14:05:00Z");

        assert_eq!(town.read("capacity.json"), BROKEN);
        assert_eq!(
            town.lines_of("capacity"),
            [said("good first", GOOD), said("broken copy-lost", BROKEN)]
        );
        assert_eq!(town.posts(), Vec::<String>::new());
    }
}

#[test]
fn a_third_break_in_a_day_is_logged_and_left() {
    let town = Town::new("2026-12-25T09:09:00Z");
    town.write("capacity.json", GOOD);
    town.beat_at("2026-12-25T09:10:00Z");
    for (written, beaten) in [
        ("2026-12-25T10:00:00Z", "2026-12-25T10:05:00Z"),
        ("2026-12-25T11:00:00Z", "2026-12-25T11:05:00Z"),
        ("2026-12-25T12:00:00Z", "2026-12-25T12:05:00Z"),
    ] {
        town.at(written);
        town.write("capacity.json", BROKEN);
        town.beat_at(beaten);
    }

    assert_eq!(town.read("capacity.json"), BROKEN);
    assert_eq!(
        town.lines_of("capacity").last(),
        Some(&said("broken twice", BROKEN))
    );
    assert_eq!(town.lines_of("capacity").len(), 6);
    assert_eq!(town.posts().len(), 2);
}

#[test]
fn a_good_text_this_code_refuses_is_not_written_back() {
    let town = Town::new("2026-12-25T09:09:00Z");
    town.write("capacity.json", GOOD);
    town.beat_at("2026-12-25T09:10:00Z");
    let library = town.served.layout.code.join("bin/lib/capacity.jq");
    let rules = fs::read_to_string(&library).expect("the library");
    let known = "reserve_cores: \"amount\", ";
    assert!(rules.contains(known));
    fs::write(&library, rules.replace(known, "")).expect("a library with one key less");
    town.beat_at("2026-12-25T14:05:00Z");

    assert_eq!(town.read("capacity.json"), GOOD);
    assert_eq!(
        town.lines_of("capacity"),
        [said("good first", GOOD), said("broken refused", GOOD)]
    );
    assert_eq!(town.posts(), Vec::<String>::new());
}

#[test]
fn a_file_broken_after_daniel_said_no_is_put_back_to_the_settings_before_the_change() {
    let changed = "{\"reserve_cores\":4}\n";
    let layout = layout();
    keep_beforehand(&layout, GOOD);
    keep_beforehand(&layout, changed);
    let asked: Ts = "2026-12-25T09:10:00Z".parse().expect("a time");
    let question = question_id(HERE, MachineSetting::Capacity, &asked);
    let ledger = [
        first_good("2026-12-25T09:00:00Z"),
        line(
            "2026-12-25T09:10:00Z",
            "setting",
            json!({"name": "capacity", "machine": HERE, "state": "good", "sha": sha(changed),
                "was": sha(GOOD)}),
        ),
        line(
            "2026-12-25T09:10:01Z",
            "item-opened",
            json!({"item": "request/team/0a1b2c", "kind": "request", "owes": "daniel",
                "waits": "coordinator", "text": "Did you change capacity.json?",
                "since": "2026-12-25T09:10:01Z", "key": format!("ask {question}")}),
        ),
        line(
            "2026-12-25T14:00:00Z",
            "item-closed",
            json!({"item": "request/team/0a1b2c", "reason": "answered", "answer": "no"}),
        ),
    ]
    .concat();
    let town = Town::serve(layout.ledger(&ledger), "2026-12-25T14:01:00Z");
    town.write("capacity.json", BROKEN);
    town.beat_at("2026-12-25T14:05:00Z");

    assert_eq!(town.read("capacity.json"), GOOD);
    let post = town.one_post();
    assert!(
        post.contains(
            "Put back: the settings from before the change you did not confirm: \
             {\"reserve_cores\":2.25}"
        ),
        "{post}"
    );
}

fn refuses(layout: &Layout, quoting: &str) {
    script(
        &layout.code.join("bin/lib/content-scan"),
        &format!(
            "for given in \"$@\"; do last=$given; done\n\
             case \"$(/bin/cat \"$last\")\" in *'{quoting}'*)\n\
             echo 'content-scan checks: arguments, input, secrets; refused at \
             secrets:github-token.' >&2\n\
             exit 2 ;;\n\
             esac\n\
             exit 0"
        ),
    );
}

#[test]
fn a_problem_the_scan_refuses_is_logged_withheld_and_the_file_is_still_put_back() {
    let layout = layout();
    refuses(&layout, "spare_cores");
    let town = Town::serve(layout, "2026-12-25T09:09:00Z");
    town.good_at_nine_then_broken_at_two();
    town.beat_at("2026-12-25T14:05:00Z");

    assert_eq!(town.read("capacity.json"), GOOD);
    assert_eq!(town.problems(), [WITHHELD]);
    let post = town.one_post();
    assert!(
        post.contains(&format!("What broke: {WITHHELD}\n")),
        "{post}"
    );
}

#[test]
fn settings_the_scan_refuses_are_left_out_of_the_post() {
    let layout = layout();
    refuses(&layout, "\"reserve_cores\":2.25");
    let town = Town::serve(layout, "2026-12-25T09:09:00Z");
    town.good_at_nine_then_broken_at_two();
    town.beat_at("2026-12-25T14:05:00Z");

    let post = town.one_post();
    assert!(
        post.contains(&format!(
            "Put back: the settings in force since Fri 2026-12-25 09:10: {WITHHELD}\n"
        )),
        "{post}"
    );
}

#[test]
fn a_scan_that_cannot_run_withholds_the_problem_and_holds_the_post() {
    let town = Town::new("2026-12-25T09:09:00Z");
    town.good_at_nine_then_broken_at_two();
    let scanner = town.served.layout.code.join("bin/lib/content-scan");
    script(&scanner, "exit 1");
    town.beat_at("2026-12-25T14:05:00Z");

    assert_eq!(town.read("capacity.json"), GOOD);
    assert_eq!(town.problems(), [WITHHELD]);
    assert_eq!(town.posts(), Vec::<String>::new());

    script(&scanner, "exit 0");
    town.beat_at("2026-12-25T14:10:00Z");
    assert_eq!(town.posts().len(), 1);
}
