#![cfg(test)]

mod home;

use std::fs;
use std::io::Write;
use std::os::unix::fs::symlink;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::thread;
use std::time::Duration;

use home::{Engine, Home};
use jiff::ToSpan;
use serde_json::{Value, json};
use team_api::client::{Client, ClientError, Events};
use team_api::wire::{
    DayAddRequest, DayAnswer, DayDateRequest, DayNumberRequest, DoorJob, DoorJobResult, StreamFrame,
};
use team_clock::Timestamp;
use team_core::sessions::Listed;
use team_harness::listing::SessionListing;
use team_model::error::Class;
use team_model::ids::DoorKind;
use team_platform::Platform;
use teamd::doors;

const NOW: &str = "2026-12-09T03:20:00Z";
const DOOR_WAIT: Duration = Duration::from_secs(10);
const FRAME_WAIT: Duration = Duration::from_secs(20);
const SESSION_ID: &str = "aaaa1111-0000-4000-8000-000000000000";
const RECORDED_WORKTREE: &str = "/home/someone/work/T1";
const DENTIST: &str = "Call the dentist";
const PASSPORT: &str = "Renew the passport";
const LISTED: &str = "listed-session";

fn message() -> String {
    format!("15{}1", "0".repeat(16))
}

fn head_message() -> String {
    format!("16{}1", "0".repeat(16))
}

fn now() -> Timestamp {
    NOW.parse().expect("a time")
}

fn today() -> String {
    NOW.chars().take(10).collect()
}

fn in_days(days: i64) -> String {
    let today: jiff::civil::Date = today().parse().expect("today");
    today
        .checked_add(days.days())
        .expect("a later date")
        .to_string()
}

fn listing(name: &str) -> Listed {
    Listed {
        listing: SessionListing::from_value(&json!({
            "id": "aaaa1111",
            "name": name,
            "state": "working",
            "sessionId": SESSION_ID,
            "pid": std::process::id(),
        }))
        .expect("a listing"),
        transcript: None,
    }
}

enum Session<'name> {
    CommandLine,
    Named(&'name str),
    Worker(&'name str),
}

fn day_home(session: &Session) -> Home {
    let home = Home::new();
    symlink(
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../../bin/lib"),
        home.code().join("bin/lib"),
    )
    .expect("the scanner");
    home.released();
    home.registered();
    home.launches(session);
    home.lists(session);
    home.clock_at(NOW);
    home
}

impl Home {
    fn registered(&self) {
        fs::write(
            self.config().join("home"),
            format!("{}\n", self.records().display()),
        )
        .expect("the team home's name");
        self.write(
            "projects.toml",
            concat!(
                "[proj]\n",
                "repo = \"owner/proj\"\n",
                "path = \"projects/proj\"\n",
                "base = \"dev\"\n",
                "delivery = \"direct-pr\"\n",
                "merge_method = \"merge\"\n",
                "required_checks = []\n",
                "task_dir = \".scratch/task\"\n",
                "docs = []\n",
                "toolkits = []\n",
                "pool = { provider = \"git\", slots = [\"slots/proj/1\"] }\n",
            ),
        );
        self.write(
            "projects/proj/real-data-markers.json",
            r#"{"schema": "team-real-data-markers/1", "markers": []}"#,
        );
    }

    fn launches(&self, session: &Session) {
        let Session::Worker(role) = session else {
            return;
        };
        self.append(&[
            json!({"ts": "2026-12-07T10:00:00Z", "task": "T1", "event": "opened", "project": "proj",
                "path": "feature", "type": "feat", "title": "X", "branch": "feat/T1-x", "base": "dev",
                "base_sha": "0123456", "worktree": RECORDED_WORKTREE}),
            json!({"ts": "2026-12-07T10:00:04Z", "task": "T1", "event": "launch", "role": role,
                "session": "aaaa1111", "toolkits": [], "worktree": RECORDED_WORKTREE}),
        ]);
    }

    fn append(&self, lines: &[Value]) {
        let mut file = fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(self.ledger())
            .expect("the ledger");
        for line in lines {
            writeln!(file, "{line}").expect("a ledger line");
        }
    }

    fn list_of_today(&self) {
        let date = today();
        let ts = hours_ago(3);
        let key = format!("day-post/{date}");
        let thread = format!("day-thread/{date}");
        let mut lines = vec![
            json!({"ts": ts, "task": "team", "event": "effect-claimed", "effect": "door-post",
                "target": "assistant", "key": key}),
            json!({"ts": ts, "task": "team", "event": "effect-settled", "effect": "door-post",
                "target": "assistant", "key": key, "outcome": "done", "messages": [head_message()]}),
            json!({"ts": ts, "task": "team", "event": "effect-claimed",
                "effect": "conversation-open", "target": "assistant", "key": thread}),
            json!({"ts": ts, "task": "team", "event": "effect-settled",
                "effect": "conversation-open", "target": "assistant", "key": thread,
                "outcome": "done"}),
        ];
        for (n, (stem, text)) in [("a1b2c3", DENTIST), ("d4e5f6", PASSPORT)]
            .into_iter()
            .enumerate()
        {
            let item = format!("todo/{}T000000Z-{stem}", date.replace('-', ""));
            lines.push(
                json!({"ts": ts, "task": "team", "event": "item-opened", "item": item,
                "kind": "todo", "owes": "daniel", "waits": "daniel", "text": text, "since": date}),
            );
            lines.push(
                json!({"ts": ts, "task": "team", "event": "item-surfaced", "item": item,
                "place": "assistant", "messages": [{"door": "discord", "id": head_message()}],
                "number": n + 1}),
            );
        }
        self.append(&lines);
    }

    fn lists(&self, session: &Session) {
        let name = match session {
            Session::CommandLine => "",
            Session::Named(name) => name,
            Session::Worker(_) => "T1-worker",
        };
        fs::write(self.root().join(LISTED), name).expect("the listed session");
    }

    fn agent_runtime(&self) -> PathBuf {
        self.platform().runtime_dir()
    }

    fn write(&self, name: &str, text: &str) {
        let path = self.records().join(name);
        fs::create_dir_all(path.parent().expect("a parent")).expect("its directory");
        fs::write(path, text).expect("the file");
    }

    fn logged_since(&self, before: usize) -> Vec<Value> {
        self.lines().split_off(before)
    }

    fn token(&self) -> String {
        fs::read_to_string(doors::token_path(
            self.platform().as_ref(),
            DoorKind::Discord,
        ))
        .expect("the token file")
        .trim()
        .to_owned()
    }

    fn serve_day(&self) -> Engine {
        let listed = self.root().join(LISTED);
        self.serve_with(&[], |parts| {
            parts.wait_cap = Some(DOOR_WAIT);
            parts.observe = Arc::new(move || {
                let name = fs::read_to_string(&listed).expect("the listed session");
                Ok(Some(name.as_str())
                    .filter(|name| !name.is_empty())
                    .map(listing)
                    .into_iter()
                    .collect())
            });
        })
    }

    fn client(&self) -> Client {
        Client::connect(&self.agent_runtime(), &self.records()).expect("the client")
    }
}

#[derive(Clone)]
enum Call {
    Add(&'static str, Option<u64>),
    Done(u64),
    Keep(u64),
    Drop(u64),
    Date(u64, String),
}

impl Call {
    fn run(&self, client: &Client, from: Option<&str>) -> Result<DayAnswer, ClientError> {
        let from = from.map(str::to_owned);
        let number = |n: &u64| DayNumberRequest {
            n: *n,
            from: from.clone(),
        };
        match self {
            Call::Add(text, item) => client.day_add(&DayAddRequest {
                text: (*text).to_owned(),
                item: *item,
                from,
            }),
            Call::Done(n) => client.day_done(&number(n)),
            Call::Keep(n) => client.day_keep(&number(n)),
            Call::Drop(n) => client.day_drop(&number(n)),
            Call::Date(n, date) => client.day_date(&DayDateRequest {
                n: *n,
                date: date.clone(),
                from,
            }),
        }
    }
}

fn assert_refused(error: &ClientError, words: &str) {
    assert_eq!(
        (error.class(), error.to_string()),
        (Class::Refused, words.to_owned())
    );
}

fn assert_refused_with(error: &ClientError, words: &str) {
    assert_eq!(error.class(), Class::Refused, "{error}");
    assert!(
        error.to_string().contains(words),
        "{error} does not hold {words}"
    );
}

fn door_job(door: &Client, events: &mut Events) -> DoorJob {
    loop {
        match door.next_frame(events, FRAME_WAIT).expect("a frame") {
            Some(StreamFrame::Job { data }) => return data,
            Some(StreamFrame::Ledger { .. }) => {}
            None => panic!("the door's stream ended"),
        }
    }
}

fn hours_ago(hours: i64) -> String {
    let at = Timestamp::from_second(now().as_second() - hours * 3600).expect("a time");
    format!("{at:.0}")
}

fn found(from_owner: bool, edited: bool, created: &str) -> Value {
    json!({
        "read": "found",
        "from_owner": from_owner,
        "author": if from_owner { "daniel (111)" } else { "bot (7)" },
        "place": {"conversation": {"door": "discord", "id": "900"}, "role": "assistant"},
        "created": created,
        "edited": edited,
        "content": "Add a to-do: call the dentist.",
    })
}

fn on_message(
    home: &Home,
    token: &str,
    call: &Call,
    read: &Value,
) -> Result<DayAnswer, ClientError> {
    let door =
        Client::connect_as_door(&home.agent_runtime(), &home.records(), token).expect("the door");
    let mut jobs = door.events(None).expect("the door's stream");
    let runtime = home.agent_runtime();
    let records = home.records();
    let call = call.clone();
    let caller =
        thread::spawn(move || call.run(&Client::connect(&runtime, &records)?, Some(&message())));
    let job = door_job(&door, &mut jobs);
    assert_eq!(
        job.work.fields().expect("its fields")["message"],
        json!({"door": "discord", "id": message()})
    );
    door.door_result(
        &job.id,
        &DoorJobResult(read.as_object().expect("an object").clone()),
    )
    .expect("the result is taken");
    caller.join().expect("the caller ends")
}

fn by_daniel(home: &Home, token: &str, call: &Call) -> Result<DayAnswer, ClientError> {
    on_message(home, token, call, &found(true, false, &hours_ago(0)))
}

fn command_line(home: &Home, call: &Call) -> Result<DayAnswer, ClientError> {
    call.run(&home.client(), None)
}

fn events_of<'a>(lines: &'a [Value], kind: &str) -> Vec<&'a Value> {
    lines.iter().filter(|line| line["event"] == kind).collect()
}

fn texts(answer: &DayAnswer) -> Vec<(u64, &str)> {
    answer
        .todos
        .iter()
        .map(|todo| (todo.number, todo.text.as_str()))
        .collect()
}

#[test]
fn a_mid_day_add_from_the_command_line_logs_the_to_do_and_its_next_number_and_no_key() {
    let home = day_home(&Session::CommandLine);
    home.list_of_today();
    let _service = home.serve_day();
    let before = home.lines().len();
    let answer = command_line(&home, &Call::Add("Buy stamps", None)).expect("the add");
    let logged = home.logged_since(before);
    assert_eq!(logged.len(), 2, "{logged:?}");
    let opened = &logged[0];
    assert_eq!(opened["event"], "item-opened");
    assert_eq!(opened["task"], "team");
    assert_eq!(opened["kind"], "todo");
    assert_eq!(opened["owes"], "daniel");
    assert_eq!(opened["waits"], "daniel");
    assert_eq!(opened["text"], "Buy stamps");
    assert_eq!(opened["since"], today());
    assert!(opened.get("act_key").is_none() && opened.get("where").is_none());
    let item = opened["item"].as_str().expect("an item id");
    assert!(item.starts_with("todo/") && item.len() == "todo/20261221T000000Z-abcdef".len());
    assert_eq!(logged[1]["event"], "item-surfaced");
    assert_eq!(logged[1]["item"], item);
    assert_eq!(logged[1]["place"], "assistant");
    assert_eq!(logged[1]["number"], 3);
    assert_eq!(
        logged[1]["messages"],
        json!([{"door": "discord", "id": head_message()}])
    );
    assert!(logged[1].get("conversation").is_none());
    assert_eq!(answer.did.as_deref(), Some("added 3. Buy stamps"));
    assert_eq!(
        texts(&answer),
        [(1, DENTIST), (2, PASSPORT), (3, "Buy stamps")]
    );
    assert_eq!(answer.day, today());
    assert_eq!(answer.zone, "UTC");
    assert!(!answer.fallback);
}

#[test]
fn an_add_on_a_day_with_no_head_logs_the_to_do_and_posts_the_days_list() {
    let home = day_home(&Session::CommandLine);
    let token = home.token();
    let _service = home.serve_day();
    let door =
        Client::connect_as_door(&home.agent_runtime(), &home.records(), &token).expect("the door");
    let mut jobs = door.events(None).expect("the door's stream");
    let (runtime, records) = (home.agent_runtime(), home.records());
    let caller = thread::spawn(move || {
        Call::Add("  Buy stamps  ", None).run(&Client::connect(&runtime, &records)?, None)
    });
    let head = json!({"door": "discord", "id": head_message()});
    for (field, starts, answered) in [
        (
            "text",
            "**Day: ",
            json!({"messages": [head], "attachments": []}),
        ),
        ("name", "Day: ", json!({"conversation": head})),
    ] {
        let job = door_job(&door, &mut jobs);
        let said = job.work.fields().expect("its fields")[field].clone();
        assert!(
            said.as_str().is_some_and(|said| said.starts_with(starts)),
            "{said}"
        );
        door.door_result(
            &job.id,
            &DoorJobResult(answered.as_object().expect("an object").clone()),
        )
        .expect("the result is taken");
    }
    let answer = caller.join().expect("the caller ends").expect("the add");

    assert_eq!(answer.did.as_deref(), Some("added 1. Buy stamps"));
    assert_eq!(texts(&answer), [(1, "Buy stamps")]);
    let logged = home.lines();
    assert_eq!(logged[0]["event"], "item-opened");
    assert_eq!(logged[0]["text"], "Buy stamps");
    assert_eq!(events_of(&logged, "item-opened").len(), 1);
    assert_eq!(events_of(&logged, "item-surfaced").len(), 1);
    assert_eq!(events_of(&logged, "effect-claimed").len(), 2);
}

#[test]
fn done_drop_keep_and_date_from_the_command_line_log_the_specs_lines() {
    let home = day_home(&Session::CommandLine);
    home.list_of_today();
    let _service = home.serve_day();

    let before = home.lines().len();
    let done = command_line(&home, &Call::Done(1)).expect("done");
    let logged = home.logged_since(before);
    assert_eq!(logged.len(), 1, "{logged:?}");
    assert_eq!(logged[0]["event"], "item-closed");
    assert_eq!(logged[0]["reason"], "done");
    assert!(logged[0].get("act_key").is_none());
    assert_eq!(done.did.as_deref(), Some(&*format!("done 1. {DENTIST}")));
    assert_eq!(texts(&done), [(2, PASSPORT)]);
    assert_eq!(done.done, [DENTIST]);

    let before = home.lines().len();
    let kept = command_line(&home, &Call::Keep(2)).expect("keep");
    let logged = home.logged_since(before);
    assert_eq!(
        logged
            .iter()
            .map(|line| line["event"].clone())
            .collect::<Vec<_>>(),
        ["item-closed", "item-opened", "item-surfaced"]
    );
    assert_eq!(logged[0]["reason"], "superseded");
    assert_eq!(logged[1]["text"], PASSPORT);
    assert_eq!(logged[1]["since"], today());
    assert_eq!(logged[2]["number"], 2);
    assert_eq!(logged[2]["item"], logged[1]["item"]);
    assert_eq!(kept.did.as_deref(), Some(&*format!("kept 2. {PASSPORT}")));
    assert_eq!(texts(&kept), [(2, PASSPORT)]);

    let later = in_days(10);
    let before = home.lines().len();
    let put_off = command_line(&home, &Call::Date(2, later.clone())).expect("date");
    let logged = home.logged_since(before);
    assert_eq!(
        logged
            .iter()
            .map(|line| line["event"].clone())
            .collect::<Vec<_>>(),
        ["item-closed", "item-opened"]
    );
    assert_eq!(logged[0]["reason"], "superseded");
    assert_eq!(logged[1]["text"], PASSPORT);
    assert_eq!(logged[1]["since"], later);
    assert!(texts(&put_off).is_empty(), "{:?}", put_off.todos);
    assert_eq!(
        put_off.did.as_deref(),
        Some(&*format!("put off 2. {PASSPORT} to {later}"))
    );

    let answer = command_line(&home, &Call::Add("Buy stamps", None)).expect("an add");
    assert_eq!(answer.did.as_deref(), Some("added 3. Buy stamps"));
    let before = home.lines().len();
    let dropped = command_line(&home, &Call::Drop(3)).expect("drop");
    let logged = home.logged_since(before);
    assert_eq!(logged.len(), 1, "{logged:?}");
    assert_eq!(logged[0]["reason"], "dropped");
    assert_eq!(dropped.did.as_deref(), Some("dropped 3. Buy stamps"));
    assert!(texts(&dropped).is_empty());
}

#[test]
fn a_bare_list_answers_the_day_the_zone_and_the_not_done_steps() {
    let home = day_home(&Session::CommandLine);
    home.list_of_today();
    home.write(
        "zone.json",
        "{\"zone\": \"Asia/Taipei\", \"machines\": {}}\n",
    );
    let _service = home.serve_day();
    let answer = home.client().day_list().expect("the list");
    assert_eq!(answer.did, None);
    assert_eq!(answer.zone, "Asia/Taipei");
    assert!(!answer.fallback);
    assert_eq!(texts(&answer).len(), 2);
}

#[test]
fn a_broken_zone_json_makes_the_list_read_in_utc_marked_as_the_fallback() {
    let home = day_home(&Session::CommandLine);
    home.list_of_today();
    home.write(
        "zone.json",
        "{\"zone\": \"Mars/Olympus\", \"machines\": {}}\n",
    );
    let _service = home.serve_day();
    let answer = home.client().day_list().expect("the list");
    assert_eq!(answer.zone, "UTC");
    assert!(answer.fallback);
    assert_eq!(answer.day, today());
}

#[test]
fn the_assistant_adds_on_daniels_own_message_with_a_key_a_link_and_that_message() {
    let home = day_home(&Session::Named("assistant"));
    home.list_of_today();
    let token = home.token();
    let _service = home.serve_day();
    let before = home.lines().len();
    let answer = by_daniel(&home, &token, &Call::Add("Buy stamps", Some(2))).expect("the add");
    let logged = home.logged_since(before);
    assert_eq!(logged.len(), 2, "{logged:?}");
    let key = logged[0]["act_key"].as_str().expect("a key");
    assert!(
        key.starts_with(&format!("day/{}/add/", message()))
            && key.len() == key.rfind('/').unwrap() + 13,
        "{key}"
    );
    assert_eq!(
        logged[0]["where"],
        format!("message {} in #assistant", message())
    );
    assert_eq!(logged[1]["number"], 3);
    assert_eq!(
        logged[1]["messages"],
        json!([{"door": "discord", "id": message()}])
    );
    assert_eq!(answer.did.as_deref(), Some("added 3. Buy stamps"));
}

#[test]
fn a_keep_of_a_mid_day_add_gives_the_kept_to_do_the_adds_message() {
    let home = day_home(&Session::Named("assistant"));
    home.list_of_today();
    let token = home.token();
    let _service = home.serve_day();
    by_daniel(&home, &token, &Call::Add("Buy stamps", Some(1))).expect("the add");
    let before = home.lines().len();

    command_line_as_daniel(&home, &Call::Keep(3)).expect("the keep");

    let logged = home.logged_since(before);
    let surfaced = events_of(&logged, "item-surfaced");
    assert_eq!(surfaced.len(), 1, "{logged:?}");
    assert_eq!(
        surfaced[0]["messages"],
        json!([{"door": "discord", "id": message()}])
    );
}

#[test]
fn a_retry_with_the_same_message_and_item_logs_nothing_and_answers_with_the_first_text() {
    let home = day_home(&Session::Named("assistant"));
    home.list_of_today();
    let token = home.token();
    let _service = home.serve_day();
    let first = by_daniel(&home, &token, &Call::Add("Buy stamps", Some(1))).expect("the add");
    let after_first = home.lines().len();
    let retried =
        by_daniel(&home, &token, &Call::Add("Buy stamps again", Some(1))).expect("the retry");
    assert_eq!(home.lines().len(), after_first);
    assert_eq!(retried.did, first.did);
    assert_eq!(retried.did.as_deref(), Some("added 3. Buy stamps"));
    by_daniel(&home, &token, &Call::Add("Buy stamps", Some(2))).expect("the second item");
    assert_eq!(
        events_of(&home.lines(), "item-opened")
            .iter()
            .filter(|line| line["text"] == "Buy stamps")
            .count(),
        2
    );
}

#[test]
fn a_retried_close_keep_and_date_log_nothing_more() {
    let home = day_home(&Session::Named("assistant"));
    home.list_of_today();
    let token = home.token();
    let _service = home.serve_day();
    let later = in_days(3);
    for call in [Call::Done(1), Call::Keep(2), Call::Date(2, later)] {
        let first = by_daniel(&home, &token, &call);
        let after = home.lines().len();
        let again = by_daniel(&home, &token, &call);
        assert_eq!(home.lines().len(), after);
        match (first, again) {
            (Ok(first), Ok(again)) => assert_eq!(first.did, again.did),
            (first, again) => panic!("{first:?} then {again:?}"),
        }
    }
}

#[test]
fn an_item_out_of_one_to_ten_is_refused_naming_the_range() {
    let home = day_home(&Session::CommandLine);
    let _service = home.serve_day();
    for item in [0, 11] {
        let refused = command_line(&home, &Call::Add("Buy stamps", Some(item)))
            .expect_err("an item out of range");
        assert_refused_with(&refused, "1 to 10");
    }
    assert!(home.lines().is_empty());
}

#[test]
fn a_text_that_is_empty_too_long_or_two_lines_is_refused_naming_its_rule() {
    let home = day_home(&Session::CommandLine);
    let _service = home.serve_day();
    let client = home.client();
    let long = "x".repeat(201);
    for (text, words) in [
        ("   ", "the text is empty"),
        ("one\ntwo", "the text is more than one line"),
        (long.as_str(), "the text is 201 characters"),
    ] {
        let refused = client
            .day_add(&DayAddRequest {
                text: text.to_owned(),
                item: None,
                from: None,
            })
            .expect_err("a text that is no to-do");
        assert_refused_with(&refused, words);
    }
    assert!(home.lines().is_empty());
}

#[test]
fn a_number_that_is_not_on_the_list_and_a_date_that_is_not_after_today_are_refused() {
    let home = day_home(&Session::CommandLine);
    home.list_of_today();
    let _service = home.serve_day();
    let before = home.lines().len();
    let refused = command_line(&home, &Call::Done(9)).expect_err("a number not on the list");
    assert_refused_with(&refused, "has no 9");
    for (date, words) in [
        (today(), "is not after today"),
        (in_days(-1), "is not after today"),
        (in_days(400), "more than a year away"),
        ("soon".to_owned(), "is not a date"),
        ("2026-13-40".to_owned(), "is not a date"),
    ] {
        let refused = command_line(&home, &Call::Date(1, date)).expect_err("a date out of range");
        assert_refused_with(&refused, words);
    }
    assert_eq!(home.lines().len(), before);
}

#[test]
fn a_date_written_without_dashes_is_logged_in_the_dashed_form() {
    let home = day_home(&Session::CommandLine);
    home.list_of_today();
    let _service = home.serve_day();
    let later = in_days(3);

    command_line(&home, &Call::Date(1, later.replace('-', ""))).expect("the date");

    let ledger = home.lines();
    let put_off = events_of(&ledger, "item-opened");
    assert_eq!(put_off.last().expect("the later to-do")["since"], later);
}

#[test]
fn a_done_on_a_number_after_a_keep_closes_the_kept_to_do_for_a_message_sent_before_it() {
    let home = day_home(&Session::Named("assistant"));
    home.list_of_today();
    let token = home.token();
    let _service = home.serve_day();
    let sent_before = found(true, false, &hours_ago(0));
    let kept = command_line_as_daniel(&home, &Call::Keep(2));
    kept.expect("the keep");
    let before = home.lines().len();
    let answer = on_message(&home, &token, &Call::Done(2), &sent_before).expect("the done");
    let logged = home.logged_since(before);
    assert_eq!(logged.len(), 1, "{logged:?}");
    assert_eq!(logged[0]["reason"], "done");
    let kept_item = events_of(&home.lines(), "item-opened")
        .into_iter()
        .rfind(|line| line["text"] == PASSPORT)
        .expect("the kept to-do")["item"]
        .clone();
    assert_eq!(logged[0]["item"], kept_item);
    assert_eq!(answer.did.as_deref(), Some(&*format!("done 2. {PASSPORT}")));
}

fn command_line_as_daniel(home: &Home, call: &Call) -> Result<DayAnswer, ClientError> {
    home.lists(&Session::CommandLine);
    let answer = command_line(home, call);
    home.lists(&Session::Named("assistant"));
    answer
}

#[test]
fn the_assistant_is_refused_with_no_from_or_on_a_message_that_is_no_word() {
    let home = day_home(&Session::Named("assistant"));
    home.list_of_today();
    let token = home.token();
    let _service = home.serve_day();
    let before = home.lines().len();
    let refused = command_line(&home, &Call::Done(1)).expect_err("no --from");
    assert_refused(
        &refused,
        "the assistant changes Daniel's day list only on Daniel's own message: pass --from <the message's id>",
    );
    for (read, words) in [
        (
            found(false, false, &hours_ago(1)),
            format!(
                "message {} is not Daniel's: its author is bot (7)",
                message()
            ),
        ),
        (
            found(true, true, &hours_ago(1)),
            format!(
                "message {} was edited, so it is not the text Daniel sent; ask for the word again in a new message",
                message()
            ),
        ),
        (
            found(true, false, &hours_ago(30)),
            "was sent before".to_owned(),
        ),
    ] {
        let refused = on_message(&home, &token, &Call::Done(1), &read)
            .expect_err("a message that is no word");
        assert_refused_with(&refused, &words);
    }
    assert_eq!(home.lines().len(), before);
}

#[test]
fn the_coordinator_may_read_the_list_but_not_change_it() {
    let home = day_home(&Session::Named("coordinator"));
    home.list_of_today();
    let _service = home.serve_day();
    let before = home.lines().len();
    let answer = home.client().day_list().expect("the list");
    assert_eq!(texts(&answer).len(), 2);
    for call in [
        Call::Add("Buy stamps", None),
        Call::Done(1),
        Call::Keep(1),
        Call::Drop(1),
        Call::Date(1, in_days(2)),
    ] {
        let refused = command_line(&home, &call).expect_err("a coordinator's change");
        assert_refused_with(
            &refused,
            "a coordinator session keeps no change of Daniel's day list",
        );
    }
    assert_eq!(home.lines().len(), before);
}

#[test]
fn the_assistant_reads_the_list() {
    let home = day_home(&Session::Named("assistant"));
    home.list_of_today();
    let _service = home.serve_day();
    let answer = home.client().day_list().expect("the list");
    assert_eq!(texts(&answer), [(1, DENTIST), (2, PASSPORT)]);
}

#[test]
fn a_work_session_is_refused_the_list_and_every_change_in_the_coordinators_words() {
    let home = day_home(&Session::Worker("builder"));
    home.list_of_today();
    let _service = home.serve_day();
    let before = home.lines().len();
    let words =
        "a builder session keeps no day list: that is the coordinator's; send it your message";
    assert_refused(
        &home.client().day_list().expect_err("a builder's list"),
        words,
    );
    for call in [
        Call::Add("Buy stamps", None),
        Call::Done(1),
        Call::Keep(1),
        Call::Drop(1),
        Call::Date(1, in_days(2)),
    ] {
        let refused = command_line(&home, &call).expect_err("a builder's change");
        assert_refused(&refused, words);
    }
    assert_eq!(home.lines().len(), before);
}

#[test]
fn a_machine_not_holding_the_lease_is_refused_the_list_and_each_change() {
    let home = day_home(&Session::CommandLine);
    home.list_of_today();
    home.held_by("box-2");
    let _service = home.serve_day();
    let before = home.lines().len();
    let refused = home.client().day_list().expect_err("a list off the lease");
    assert_refused_with(
        &refused,
        "box-1 no longer holds the lease: origin names box-2",
    );
    assert!(
        refused
            .to_string()
            .ends_with("a machine that lost the lease keeps no day list")
    );
    for call in [Call::Add("Buy stamps", None), Call::Done(1)] {
        let refused = command_line(&home, &call).expect_err("a change off the lease");
        assert_refused_with(&refused, "box-1 no longer holds the lease");
    }
    assert_eq!(home.lines().len(), before);
}

#[test]
fn a_fenced_machine_is_refused_with_the_fences_words_and_nothing_is_logged() {
    let home = day_home(&Session::CommandLine);
    home.list_of_today();
    home.fence("2026-12-01T09:00:00Z");
    let _service = home.serve_day();
    let before = home.lines().len();
    let words = "box-1 is fenced since 2026-12-01T09:00:00Z (holder seen box-2, epoch 4): a fenced machine keeps no day list";
    assert_refused(&home.client().day_list().expect_err("a fenced list"), words);
    assert_refused(
        &command_line(&home, &Call::Done(1)).expect_err("a fenced change"),
        words,
    );
    assert_eq!(home.lines().len(), before);
}
