#![cfg(test)]

mod support;

use std::cell::RefCell;
use std::env;
use std::fs::{self, File};
use std::os::unix::fs::{PermissionsExt, symlink};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant, SystemTime};

use serde_json::{Value, json};
use support::{Layout, Served, UID, only};
use team_api::client::{Client, Next};
use team_api::door::{DoorFailure, DoorFailureClass, DoorWork, PostAnswer, result};
use team_api::wire::{AnswerAskRequest, DoorJob, DoorJobResult, StreamFrame};
use team_clock::{Clock, FakeClock, SystemClock, Timestamp};
use team_core::settings::question_id;
use team_model::chain::sha256_hex;
use team_model::ids::{DoorKind, DoorRef, Ts};
use team_model::setting::MachineSetting;
use team_platform::fake::FakePlatform;
use team_platform::socket::Peer;
use team_platform::{Environment, Platform};
use teamd::background::Background;
use teamd::{doors, settings};

const HERE: &str = "box-1";
const GOOD: &str = "{\"reserve_cores\":2.25}\n";
const BROKEN: &str = "{\"spare_cores\": 2}\n";
const WITHHELD: &str = "(withheld: it looks like a secret)";
const CAPACITY_RULE_BEFORE: &str = r#"include "capacity"; include "stack"; capacity_problems"#;

thread_local! {
    static LOGGING: RefCell<Option<tracing::subscriber::DefaultGuard>> = const { RefCell::new(None) };
}

#[derive(Default)]
struct Posts {
    texts: Vec<String>,
    pinged: Vec<String>,
    down: bool,
    reply: Option<Value>,
}

impl Posts {
    fn answer(&mut self, work: &DoorWork) -> DoorJobResult {
        let job = match work {
            DoorWork::Post(job) => job,
            DoorWork::ReadSource(job) => {
                let mut found = self.reply.take().expect("a reply of Daniel's");
                if job.since.is_none() {
                    found.as_object_mut().expect("an object").remove("since");
                }
                return result(&found);
            }
            DoorWork::ConversationOpen(_)
            | DoorWork::ConversationArchive(_)
            | DoorWork::Edit(_)
            | DoorWork::Retract(_) => panic!("not a job this sends: {work:?}"),
        };
        let mut answer = PostAnswer {
            messages: Vec::new(),
            attachments: Vec::new(),
            failure: None,
            sectioned: false,
        };
        if self.down {
            self.down = false;
            answer.failure = Some(DoorFailure::new(DoorFailureClass::Unavailable, "down"));
        } else {
            self.texts.push(job.text.clone());
            if job.mention_owner {
                self.pinged.push(job.text.clone());
            }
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
    script(&root.join("programs/nproc"), "[ \"$1\" = --all ] && echo 8");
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
        parts.asked = only([Background::Settings]);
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
fn a_heartbeat_mark_looks_after_the_settings() {
    let town = Town::new("2026-12-25T09:00:00Z");
    town.write("capacity.json", GOOD);

    town.served.beat();

    wait_for("the first good copy", || town.count("setting") == 1);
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
    let posts = town.posts();
    let [put_back, asked] = posts.as_slice() else {
        panic!("not the put back and the question: {posts:?}");
    };
    assert!(
        put_back.contains("so I put it back at 14:05."),
        "{put_back}"
    );
    assert!(
        asked.contains("I began to put it back twice in the last 24 hours"),
        "{asked}"
    );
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
                "key": "setting/capacity/repaired/2026-12-25T14:00:01Z"}),
        )
    );
    let town = Town::serve(layout.ledger(&ledger), "2026-12-25T14:01:00Z");
    town.write("capacity.json", GOOD);
    town.beat_at("2026-12-25T14:05:00Z");
    town.beat_at("2026-12-25T14:10:00Z");

    let posts = town.posts();
    let put_back = posts
        .iter()
        .filter(|post| post.starts_with("`capacity.json` on box-1 was broken"));
    assert_eq!(put_back.count(), 1, "{posts:?}");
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
fn a_file_corrected_while_its_problem_is_scanned_is_left_alone() {
    let town = Town::new("2026-12-25T09:09:00Z");
    town.good_at_nine_then_broken_at_two();
    let corrected = "{\"reserve_cores\":3.25}";
    script(
        &town.served.layout.code.join("bin/lib/content-scan"),
        &format!(
            "for given in \"$@\"; do last=$given; done\n\
             case \"$(/bin/cat \"$last\")\" in *spare_cores*)\n\
             [ -e '{marker}' ] || {{ : >'{marker}'; printf '%s\\n' '{corrected}' >'{setting}'; }} ;;\n\
             esac\n\
             exit 0",
            marker = town.root().join("corrected").display(),
            setting = town.setting("capacity.json").display(),
        ),
    );
    town.beat_at("2026-12-25T14:05:00Z");

    assert_eq!(town.read("capacity.json"), format!("{corrected}\n"));
    let repaired = |(said, _): &(String, String)| said == "repaired";
    assert!(!town.lines_of("capacity").iter().any(repaired));
}

#[test]
fn a_broken_file_is_put_back_where_the_good_one_sets_the_base_and_ceiling() {
    let town = Town::new("2026-12-25T09:09:00Z");
    let good = "{\"base_cores\":4,\"ceiling_cores\":8}\n";
    town.write("capacity.json", good);
    town.beat_at("2026-12-25T09:10:00Z");
    town.write("capacity.json", BROKEN);
    town.beat_at("2026-12-25T14:05:00Z");

    assert_eq!(town.read("capacity.json"), good);
    assert_eq!(
        town.lines_of("capacity"),
        [
            said("good first", good),
            said("broken", BROKEN),
            said("repaired", good),
        ]
    );
}

#[test]
fn a_ceiling_over_the_machines_cores_is_broken() {
    let town = Town::new("2026-12-25T09:09:00Z");
    let programs = town.root().join("programs");
    fs::rename(programs.join("nproc"), programs.join("gnproc")).expect("Homebrew's name for it");
    town.write("capacity.json", GOOD);
    town.beat_at("2026-12-25T09:10:00Z");
    town.write("capacity.json", "{\"ceiling_cores\":16}\n");
    town.beat_at("2026-12-25T14:05:00Z");

    assert_eq!(town.read("capacity.json"), GOOD);
    assert_eq!(
        town.problems(),
        ["capacity.json: ceiling_cores is 16, over this machine's 8 cores"]
    );
}

#[test]
fn while_the_cores_cannot_be_counted_a_capacity_file_is_not_judged() {
    let town = Town::new("2026-12-25T09:09:00Z");
    town.good_at_nine_then_broken_at_two();
    script(&town.root().join("programs/nproc"), "exit 1");
    town.beat_at("2026-12-25T14:05:00Z");

    assert_eq!(town.read("capacity.json"), BROKEN);
    assert_eq!(town.lines_of("capacity"), [said("good first", GOOD)]);
    let log = town.served.log.text();
    assert!(log.contains("a setting could not be judged"), "{log}");
}

#[test]
fn the_rule_a_teamd_from_before_the_core_count_runs_still_reads_the_library() {
    let libraries = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../bin/lib");
    let layout = layout();
    let copy = layout.root.path().join("capacity.json");
    let judged = |text: &str| {
        fs::write(&copy, text).expect("a kept copy");
        Command::new(program("jq"))
            .args(["-rs", "-L"])
            .arg(&libraries)
            .arg(CAPACITY_RULE_BEFORE)
            .arg(&copy)
            .output()
            .expect("jq runs")
    };

    for (text, starts) in [
        (GOOD, "\n"),
        (BROKEN, ": spare_cores is not a setting"),
        (
            r#"{"base_cores":8,"ceiling_cores":6}"#,
            ": base_cores is 8, over ceiling_cores, 6\n",
        ),
    ] {
        let found = judged(text);
        let said = String::from_utf8_lossy(&found.stdout);
        assert!(found.status.success(), "{text}: {found:?}");
        assert!(said.starts_with(starts), "{text}: {said}");
    }
    for text in [r#"{"base_cores":4}"#, r#"{"ceiling_cores":6}"#] {
        let found = judged(text);
        let said = String::from_utf8_lossy(&found.stderr);
        assert!(!found.status.success(), "{text}: {found:?}");
        assert!(said.starts_with("jq: error"), "{text}: {said}");
    }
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

    let posts = town.posts();
    let [post, asked] = posts.as_slice() else {
        panic!("not the put back and the question: {posts:?}");
    };
    assert!(
        post.contains(
            "Put back: the settings in force since Fri 2026-12-25 09:00: (its kept copy is gone)"
        ),
        "{post}"
    );
    assert!(asked.contains("reserve_cores: not known -> 3"), "{asked}");
}

#[test]
fn a_setting_directory_that_cannot_be_written_is_logged_and_asked_about() {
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
    assert_eq!(
        town.one_post(),
        town.broken_question(
            "putting it back did not work",
            &format!("The write did not take. {}", worked_at_nine()),
        )
    );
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
        assert_eq!(
            town.one_post(),
            town.broken_question(
                "my copy of the last settings that worked is missing or changed",
                "Nothing was written.",
            )
        );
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
    let posts = town.posts();
    assert_eq!(posts.len(), 3);
    assert_eq!(
        posts[2],
        town.broken_question(
            "I began to put it back twice in the last 24 hours, and it is broken again",
            &format!("Nothing was written. {}", worked_at_nine()),
        )
    );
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
    assert_eq!(
        town.one_post(),
        town.broken_question(
            "the team's code no longer takes the last settings that worked",
            &format!("Nothing was written. {}", worked_at_nine()),
        )
    );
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

fn worked_at_nine() -> String {
    format!(
        "The last settings that worked, since Fri 2026-12-25 09:10: {{\"reserve_cores\":2.25}}, \
         kept in `~/.local/state/agent-team/settings/{}`",
        sha(GOOD)
    )
}

impl Town {
    fn broken_question(&self, why: &str, written: &str) -> String {
        let problem = self.problems().pop().expect("a problem");
        format!(
            "`capacity.json` on box-1 is broken, and I did not put it back: {why}.\n\
             What is wrong: {problem}\n\
             Until it is fixed no worker starts, since `team-capacity` refuses the file.\n\
             {written}\n\
             What should it hold?"
        )
    }

    fn asked(&self) -> Vec<Value> {
        self.events()
            .into_iter()
            .filter(|event| event["event"] == "item-opened")
            .collect()
    }

    fn question_of(&self, name: MachineSetting, nth: usize) -> String {
        let asking = self
            .events()
            .into_iter()
            .filter(|event| {
                event["event"] == "setting"
                    && event["name"] == name.as_str()
                    && (!event["why"].is_null()
                        || (event["state"] == "good" && event["settled"].is_null()))
            })
            .nth(nth)
            .expect("a line that asks");
        let ts: Ts = asking["ts"]
            .as_str()
            .expect("its time")
            .parse()
            .expect("a time");
        question_id(HERE, name, &ts)
    }

    fn replies(&self, message: &str, content: &str) {
        let asked = self.asked().pop().expect("a question");
        let id = asked["key"]
            .as_str()
            .and_then(|key| key.strip_prefix("ask "))
            .expect("an ask")
            .to_owned();
        locked(&self.posts).reply = Some(json!({
            "read": "found",
            "from_owner": true,
            "author": "daniel (111)",
            "place": {"conversation": {"door": "discord", "id": "900"}, "role": "coordinator"},
            "created": self.clock.now().to_string(),
            "since": self.clock.now().to_string(),
            "edited": false,
            "content": content,
        }));
        self.served
            .client()
            .answer_ask(&AnswerAskRequest {
                task: Some("team".to_owned()),
                id: Some(id),
                item: None,
                message: message.to_owned(),
                channel: None,
            })
            .expect("teamd takes the answer");
    }

    fn closed(&self) -> Vec<(String, String)> {
        self.events()
            .into_iter()
            .filter(|event| event["event"] == "item-closed")
            .map(|event| {
                let word = |key: &str| event[key].as_str().unwrap_or_default().to_owned();
                (word("reason"), word("note"))
            })
            .collect()
    }

    fn asked_about_a_change() -> Town {
        let town = Town::new(&from_now(-21));
        town.write("capacity.json", GOOD);
        town.beat_at(&from_now(-20));
        town.at(&from_now(-10));
        town.write("capacity.json", "{\"reserve_cores\":4.25}\n");
        town.beat_at(&from_now(-5));
        town.at(&from_now(0));
        town
    }
}

fn from_now(minutes: i64) -> String {
    let seconds = SystemClock.now().as_second() + 60 * minutes;
    let then = Timestamp::from_second(seconds).expect("a time");
    format!("{then:.0}")
}

fn since_your_answer(now: &str) -> String {
    format!(
        "Since your answer, `capacity.json` on box-1 is taken as you want it: {now}. \
         If it is not, say so here."
    )
}

#[test]
fn a_change_answered_with_a_plain_yes_is_posted_and_not_asked_about_again() {
    let town = Town::asked_about_a_change();

    town.replies("9001", "Yes");
    town.beat_at(&from_now(1));
    town.beat_at(&from_now(90));

    assert_eq!(town.closed(), [("answered".to_owned(), String::new())]);
    assert_eq!(town.asked().len(), 1);
    assert_eq!(
        town.posts()[1..],
        [since_your_answer("{\"reserve_cores\":4.25}")]
    );
}

#[test]
fn an_answer_and_a_repair_logged_in_one_second_are_both_posted() {
    let town = Town::asked_about_a_change();
    town.write("capacity.json", BROKEN);
    town.replies("9001", "yes");
    town.beat_at(&from_now(2));

    let posts = town.posts();
    assert_eq!(posts.len(), 3, "{posts:?}");
    assert_eq!(posts[1], since_your_answer("{\"reserve_cores\":4.25}"));
    assert!(
        posts[2].starts_with("`capacity.json` on box-1 was broken, so I put it back"),
        "{posts:?}"
    );
}

fn ended() -> (String, String) {
    ("done".to_owned(), "the setting changed since".to_owned())
}

fn answered() -> (String, String) {
    ("answered".to_owned(), String::new())
}

#[test]
fn no_question_for_a_first_copy_a_new_layout_or_going_back_to_the_settled_text() {
    let town = Town::new("2026-12-25T09:09:00Z");
    town.write("capacity.json", GOOD);
    town.beat_at("2026-12-25T09:10:00Z");
    town.at("2026-12-25T10:00:00Z");
    town.write("capacity.json", "{ \"reserve_cores\": 2.25 }\n");
    town.beat_at("2026-12-25T10:05:00Z");

    assert_eq!(town.posts(), Vec::<String>::new());
    assert_eq!(town.asked(), Vec::<Value>::new());

    town.at("2026-12-25T14:00:00Z");
    town.write("capacity.json", "{\"reserve_cores\":4.25}\n");
    town.beat_at("2026-12-25T14:05:00Z");
    town.at("2026-12-25T15:00:00Z");
    town.write("capacity.json", GOOD);
    town.beat_at("2026-12-25T15:05:00Z");

    assert_eq!(town.posts().len(), 1);
    assert_eq!(town.asked().len(), 1);
    assert_eq!(town.closed(), [ended()]);
}

#[test]
fn a_change_within_an_hour_of_another_answer_is_taken_and_posted() {
    let town = Town::asked_about_a_change();
    town.replies("9001", "make it 3");
    town.at(&from_now(10));
    town.write("capacity.json", "{\"reserve_cores\":3}\n");
    town.beat_at(&from_now(15));
    town.beat_at(&from_now(120));

    assert_eq!(town.asked().len(), 1);
    assert_eq!(town.closed(), [answered()]);
    assert_eq!(
        town.posts()[1..],
        [since_your_answer("{\"reserve_cores\":3}")]
    );
}

#[test]
fn a_second_unanswered_change_is_asked_about_against_the_settled_text_in_place_of_the_first() {
    let town = Town::asked_about_a_change();
    town.write(
        "capacity.json",
        "{\"reserve_cores\":4.25,\"session_gib\":1}\n",
    );
    town.beat_at(&from_now(5));
    town.beat_at(&from_now(6));

    assert_eq!(
        town.posts()[1..],
        [changed_question(
            "reserve_cores: 2.25 -> 4.25\nsession_gib: not set -> 1",
            &back_to(GOOD)
        )]
    );
    assert_eq!(town.asked().len(), 2);
    assert_eq!(town.closed(), [ended()]);
}

#[test]
fn a_change_has_one_question_until_an_hour_after_an_answer_that_was_no_plain_yes() {
    let town = Town::asked_about_a_change();
    town.beat_at(&from_now(0));
    town.replies("9001", "what is that?");
    town.beat_at(&from_now(1));
    town.beat_at(&from_now(59));

    assert_eq!(town.posts().len(), 1);

    town.beat_at(&from_now(61));
    town.beat_at(&from_now(150));

    let again = format!(
        "`capacity.json` on box-1 changed, and I cannot tell who changed it. Was it meant?\n\
         reserve_cores: 2.25 -> 4.25\n\
         You answered an hour ago or more, and the file is as it was.\n\
         The change is valid and in force, and nothing was written. If it was meant, answer `yes`.\n\
         {}",
        back_to(GOOD)
    );
    assert_eq!(town.posts()[1..], [again]);
    assert_eq!(town.asked().len(), 2);
    assert_eq!(town.closed(), [answered()]);
}

#[test]
fn a_broken_file_with_no_copy_that_worked_is_asked_about_and_left() {
    let town = Town::new("2026-12-25T09:09:00Z");
    town.write("capacity.json", BROKEN);
    town.beat_at("2026-12-25T09:10:00Z");

    assert_eq!(town.read("capacity.json"), BROKEN);
    let question = town.broken_question(
        "I have no copy of it that worked, or none that you confirmed",
        "Nothing was written.",
    );
    assert_eq!(town.one_post(), question);
    assert_eq!(locked(&town.posts).pinged, [question]);
    let asked = town.asked();
    assert_eq!(asked.len(), 1);
    assert_eq!(
        asked[0]["key"],
        format!("ask {}", town.question_of(MachineSetting::Capacity, 0))
    );
    assert_eq!(asked[0]["owes"], "daniel");
}

fn changed_question(keys: &str, back: &str) -> String {
    format!(
        "`capacity.json` on box-1 changed, and I cannot tell who changed it. Was it meant?\n\
         {keys}\n\
         The change is valid and in force, and nothing was written. If it was meant, answer `yes`.\n\
         {back}"
    )
}

fn back_to(text: &str) -> String {
    format!(
        "To go back: `cp ~/.local/state/agent-team/settings/{} ~/.config/agent-team/capacity.json`",
        sha(text)
    )
}

#[test]
fn a_valid_change_is_asked_about_with_each_changed_key_and_the_way_back() {
    let changed = "{\"session_gib\": 1, \"reserve_cores\": 4.25}\n";
    let town = Town::new("2026-12-25T09:09:00Z");
    town.write("capacity.json", GOOD);
    town.beat_at("2026-12-25T09:10:00Z");
    town.at("2026-12-25T14:03:59Z");
    town.write("capacity.json", changed);
    town.beat_at("2026-12-25T14:05:00Z");

    let question = changed_question(
        "reserve_cores: 2.25 -> 4.25\nsession_gib: not set -> 1",
        &back_to(GOOD),
    );
    assert_eq!(town.read("capacity.json"), changed);
    assert_eq!(town.one_post(), question);
    assert_eq!(locked(&town.posts).pinged, [question]);
    assert_eq!(
        town.asked()[0]["key"],
        format!("ask {}", town.question_of(MachineSetting::Capacity, 0))
    );
}

#[test]
fn a_broken_file_is_asked_about_again_at_once_broken_another_way_and_after_an_hour_as_it_was() {
    let town = Town::new(&from_now(-11));
    town.write("capacity.json", BROKEN);
    town.beat_at(&from_now(-10));
    town.at(&from_now(0));
    town.replies("9001", "leave it");
    town.write("capacity.json", "{\"odd_cores\": 2}\n");
    town.beat_at(&from_now(5));

    assert_eq!(town.posts().len(), 2);

    town.replies("9002", "leave it");
    town.beat_at(&from_now(59));

    assert_eq!(town.posts().len(), 2);

    town.beat_at(&from_now(61));
    town.beat_at(&from_now(150));

    let still = town.broken_question(
        "it is still broken after your last answer",
        "Nothing was written.",
    );
    assert_eq!(town.posts()[2..], [still]);
    assert_eq!(town.asked().len(), 3);
    assert_eq!(town.closed(), [answered(), answered()]);
}

#[test]
fn a_question_whose_post_failed_is_asked_at_the_next_beat() {
    let town = Town::new("2026-12-25T09:09:00Z");
    town.write("capacity.json", BROKEN);
    locked(&town.posts).down = true;
    town.beat_at("2026-12-25T09:10:00Z");

    assert_eq!(town.posts(), Vec::<String>::new());
    assert_eq!(town.asked(), Vec::<Value>::new());

    town.beat_at("2026-12-25T09:15:00Z");
    town.beat_at("2026-12-25T09:20:00Z");

    assert_eq!(town.posts().len(), 1);
    assert_eq!(town.asked().len(), 1);
}

#[test]
fn a_file_is_not_put_back_while_the_question_that_it_is_broken_waits_to_be_posted() {
    let town = Town::new("2026-12-25T09:09:00Z");
    town.good_at_nine_then_broken_at_two();
    locked(&town.posts).down = true;
    let config = town.served.platform().config_dir();
    fs::set_permissions(&config, fs::Permissions::from_mode(0o500)).expect("it is closed");
    town.beat_at("2026-12-25T14:05:00Z");
    fs::set_permissions(&config, fs::Permissions::from_mode(0o700)).expect("it is opened");
    let other = "{\"odd_cores\": 2}\n";
    town.write("capacity.json", other);
    town.beat_at("2026-12-25T14:10:00Z");
    locked(&town.posts).down = false;
    town.beat_at("2026-12-25T14:15:00Z");

    assert_eq!(town.read("capacity.json"), other);
    assert_eq!(town.lines_of("capacity").len(), 3);
    let question = town.one_post();
    assert!(question.contains("is broken"), "{question}");
}

#[test]
fn a_file_broken_over_an_unanswered_change_is_asked_about_saying_so_in_place_of_the_change() {
    let changed = "{\"reserve_cores\":4.25}\n";
    let town = Town::new("2026-12-25T09:09:00Z");
    town.write("capacity.json", GOOD);
    town.beat_at("2026-12-25T09:10:00Z");
    town.at("2026-12-25T14:00:00Z");
    town.write("capacity.json", changed);
    town.beat_at("2026-12-25T14:05:00Z");
    for minute in ["10", "20"] {
        town.write("capacity.json", BROKEN);
        town.beat_at(&format!("2026-12-25T14:{minute}:00Z"));
    }

    assert_eq!(town.closed(), []);

    town.write("capacity.json", BROKEN);
    town.beat_at("2026-12-25T14:30:00Z");

    let question = town.broken_question(
        "I began to put it back twice in the last 24 hours, and it is broken again",
        &format!(
            "Nothing was written. The last settings that worked, since Fri 2026-12-25 14:05: \
             {{\"reserve_cores\":4.25}}, kept in `~/.local/state/agent-team/settings/{}`\n\
             I had asked whether those were meant, and you have not said yet.",
            sha(changed)
        ),
    );
    assert_eq!(town.posts().last(), Some(&question));
    assert_eq!(town.closed(), [ended()]);
}

#[test]
fn a_file_that_cannot_be_read_is_asked_about_and_left() {
    let town = Town::new("2026-12-25T09:09:00Z");
    town.write("capacity.json", GOOD);
    town.beat_at("2026-12-25T09:10:00Z");
    let setting = town.setting("capacity.json");
    fs::remove_file(&setting).expect("the setting is removed");
    fs::create_dir(&setting).expect("a directory in its place");
    town.beat_at("2026-12-25T14:05:00Z");

    assert!(setting.is_dir());
    assert_eq!(
        town.one_post(),
        format!(
            "`capacity.json` on box-1 is broken, and I did not put it back: \
             it cannot be read, so I cannot keep its text.\n\
             Until it is fixed no worker starts, since `team-capacity` refuses the file.\n\
             Nothing was written. {}\n\
             What should it hold?",
            worked_at_nine()
        )
    );
}

#[test]
fn a_broken_stack_json_is_asked_about_with_what_its_refusal_stops() {
    let town = Town::new("2026-12-25T09:09:00Z");
    town.write("stack.json", "{\"stack_cap\":0}\n");
    town.beat_at("2026-12-25T09:10:00Z");

    assert_eq!(
        town.one_post(),
        "`stack.json` on box-1 is broken, and I did not put it back: \
         I have no copy of it that worked, or none that you confirmed.\n\
         What is wrong: stack.json: stack_cap must be a whole number of 1 or more, not 0\n\
         Until it is fixed the heartbeat's Docker steps fail, since they refuse the file.\n\
         Nothing was written.\n\
         What should it hold?"
    );
}

#[test]
fn a_removed_file_is_asked_about_with_each_key_it_held_as_not_set() {
    let town = Town::new("2026-12-25T09:09:00Z");
    town.write("capacity.json", GOOD);
    town.beat_at("2026-12-25T09:10:00Z");
    fs::remove_file(town.setting("capacity.json")).expect("the setting is removed");
    town.beat_at("2026-12-25T14:05:00Z");

    assert_eq!(
        town.one_post(),
        changed_question(
            "reserve_cores: 2.25 -> not set\n\
             The file is gone, so every setting is at its default.",
            &back_to(GOOD)
        )
    );
}

#[test]
fn a_file_written_where_the_settled_state_is_none_is_taken_back_by_removing_it() {
    let town = Town::new("2026-12-25T09:09:00Z");
    town.beat_at("2026-12-25T09:10:00Z");
    town.write("capacity.json", GOOD);
    town.beat_at("2026-12-25T14:05:00Z");

    assert_eq!(
        town.one_post(),
        changed_question(
            "reserve_cores: not set -> 2.25",
            "To go back: `rm ~/.config/agent-team/capacity.json`"
        )
    );
}

#[test]
fn a_change_whose_settled_copy_was_altered_is_asked_about_with_no_way_back() {
    let town = Town::new("2026-12-25T09:09:00Z");
    town.write("capacity.json", GOOD);
    town.beat_at("2026-12-25T09:10:00Z");
    fs::write(town.copy_of(GOOD), "{}\n").expect("the copy is altered");
    town.write("capacity.json", "{\"reserve_cores\":4.25}\n");
    town.beat_at("2026-12-25T14:05:00Z");

    assert_eq!(
        town.one_post(),
        changed_question(
            "reserve_cores: not known -> 4.25",
            "I cannot say how to go back: my copy of the settings before is missing or changed."
        )
    );
}

#[test]
fn a_file_mended_with_no_settled_text_is_asked_about_with_nothing_known_before() {
    let town = Town::new("2026-12-25T09:09:00Z");
    town.write("capacity.json", BROKEN);
    town.beat_at("2026-12-25T09:10:00Z");
    town.write("capacity.json", GOOD);
    town.beat_at("2026-12-25T14:05:00Z");

    assert_eq!(
        town.posts()[1..],
        [
            "`capacity.json` on box-1 changed, and I cannot tell who changed it. Was it meant?\n\
             reserve_cores: not known -> 2.25\n\
             The change is valid and in force, and nothing was written. \
             If it was meant, answer `yes`."
        ]
    );
}

#[test]
fn a_change_answered_the_last_time_it_was_asked_is_not_said_to_wait_for_an_answer() {
    let town = Town::asked_about_a_change();
    for (minutes, text) in [
        (2, "{\"reserve_cores\":5}\n"),
        (4, "{\"reserve_cores\":4.25}\n"),
    ] {
        town.write("capacity.json", text);
        town.beat_at(&from_now(minutes));
    }
    town.at(&from_now(5));
    town.replies("9001", "no");
    town.write("capacity.json", BROKEN);
    let config = town.served.platform().config_dir();
    fs::set_permissions(&config, fs::Permissions::from_mode(0o500)).expect("it is closed");
    town.beat_at(&from_now(7));
    fs::set_permissions(&config, fs::Permissions::from_mode(0o700)).expect("it is opened");

    assert_eq!(town.asked().len(), 4);
    let question = town.posts().pop().expect("a question");
    assert!(
        question.contains("putting it back did not work"),
        "{question}"
    );
    assert!(!question.contains("you have not said yet"), "{question}");
}

#[test]
fn settings_the_scan_refuses_are_left_out_of_the_question() {
    let layout = layout();
    refuses(&layout, "session_gib");
    let town = Town::serve(layout, "2026-12-25T09:09:00Z");
    town.write("capacity.json", GOOD);
    town.beat_at("2026-12-25T09:10:00Z");
    town.write(
        "capacity.json",
        "{\"reserve_cores\":4.25,\"session_gib\":1}\n",
    );
    town.beat_at("2026-12-25T14:05:00Z");

    assert_eq!(town.one_post(), changed_question(WITHHELD, &back_to(GOOD)));
    assert_eq!(town.asked().len(), 1);
}

#[test]
fn a_refused_value_is_left_out_of_the_question_and_the_other_changed_keys_are_shown() {
    let layout = layout();
    refuses(&layout, "31337");
    let town = Town::serve(layout, "2026-12-25T09:09:00Z");
    town.write("capacity.json", GOOD);
    town.beat_at("2026-12-25T09:10:00Z");
    town.write(
        "capacity.json",
        "{\"reserve_cores\":4.25,\"session_gib\":31337}\n",
    );
    town.beat_at("2026-12-25T14:05:00Z");

    let keys = format!("reserve_cores: 2.25 -> 4.25\nsession_gib: {WITHHELD}");
    assert_eq!(town.one_post(), changed_question(&keys, &back_to(GOOD)));
}

#[test]
fn a_change_whose_question_never_went_out_is_not_said_to_have_been_asked() {
    let town = Town::new("2026-12-25T09:09:00Z");
    town.write("capacity.json", GOOD);
    town.beat_at("2026-12-25T09:10:00Z");
    town.write("capacity.json", "{\"reserve_cores\":4.25}\n");
    locked(&town.posts).down = true;
    town.beat_at("2026-12-25T14:05:00Z");
    locked(&town.posts).down = false;
    town.write("capacity.json", BROKEN);
    let config = town.served.platform().config_dir();
    fs::set_permissions(&config, fs::Permissions::from_mode(0o500)).expect("it is closed");
    town.beat_at("2026-12-25T14:10:00Z");
    fs::set_permissions(&config, fs::Permissions::from_mode(0o700)).expect("it is opened");

    let question = town.one_post();
    assert!(question.contains("is broken"), "{question}");
    assert!(!question.contains("I had asked"), "{question}");
}
