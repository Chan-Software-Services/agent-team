#![cfg(test)]
#![cfg(target_os = "linux")]

use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::net::UnixListener;
use std::path::PathBuf;
use std::process::{Command, Output};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

use team_api::wire::{
    API_VERSION, ErrorEnvelope, Hello, LeaseAnchor, LeaseAnswer, LeaseCheckAnswer, LeaseOutcome,
    LeaseState, LeaseStatus, LeaseStatusAnswer, LeaseTakeRequest, http_status, socket_path,
};
use team_model::error::{Error, Reason};

struct Fixture {
    _root: tempfile::TempDir,
    user: PathBuf,
    xdg_runtime: PathBuf,
    runtime: PathBuf,
    home: PathBuf,
    tty: PathBuf,
}

fn fixture() -> Fixture {
    let root = tempfile::tempdir().expect("tempdir");
    let user = root.path().join("user");
    let xdg_runtime = root.path().join("run");
    let runtime = xdg_runtime.join("agent-team");
    let home = root.path().join("records");
    let config = user.join(".config/agent-team");
    for dir in [&user, &runtime, &home, &config] {
        std::fs::create_dir_all(dir).expect("dir");
    }
    std::fs::write(config.join("machine"), "box\n").expect("machine");
    Fixture {
        tty: root.path().join("tty"),
        _root: root,
        user,
        xdg_runtime,
        runtime,
        home,
    }
}

fn team_as(fixture: &Fixture, words: &[&str], role: Option<&str>) -> Output {
    let mut command = Command::new(env!("CARGO_BIN_EXE_team"));
    command
        .arg("lease")
        .args(words)
        .env_clear()
        .env("HOME", &fixture.user)
        .env("TEAM_HOME", &fixture.home)
        .env("XDG_RUNTIME_DIR", &fixture.xdg_runtime)
        .env("TEAM_LEASE_TTY", &fixture.tty);
    if let Some(role) = role {
        command.env("AGENT_TEAM_ROLE", role);
    }
    command.output().expect("team runs")
}

fn team(fixture: &Fixture, words: &[&str]) -> Output {
    team_as(fixture, words, None)
}

fn text(bytes: &[u8]) -> String {
    String::from_utf8(bytes.to_vec()).expect("utf-8")
}

fn json(value: &impl serde::Serialize) -> String {
    serde_json::to_string(value).expect("serializes")
}

fn failed(error: &Error) -> (u16, String) {
    (http_status(error.class), json(&ErrorEnvelope::from(error)))
}

fn lease() -> LeaseStatus {
    LeaseStatus {
        holder: Some("mac".to_owned()),
        epoch: 5,
        state: LeaseState::Held,
        taken_at: Some("2026-12-04T10:00:00Z".to_owned()),
        renewed_at: Some("2026-12-04T11:00:00Z".to_owned()),
        ttl_minutes: 60,
        stolen_from: None,
        anchor: Some(LeaseAnchor {
            lines: 3,
            head: "ab12".to_owned(),
        }),
        stale: false,
        age_minutes: Some(5),
        unchanged_minutes: Some(4),
        mine: false,
        lost: false,
        fenced: None,
        offline_since: None,
        confirmed: true,
        fenced_now: None,
    }
}

const LINES: &str = "\
holder: mac
epoch: 5
state: held
taken_at: 2026-12-04T10:00:00Z
renewed_at: 2026-12-04T11:00:00Z
ttl_minutes: 60
stolen_from: none
anchor: {\"lines\":3,\"head\":\"ab12\"}
stale: false
age_minutes: 5
unchanged_minutes: 4
mine: false
lost: false
fenced: none
offline_since: none
confirmed: true
fenced_now: none
";

fn answer(outcome: LeaseOutcome, text: &str, holder: Option<&str>) -> (u16, String) {
    (
        200,
        json(&LeaseAnswer {
            outcome,
            text: text.to_owned(),
            holder: holder.map(str::to_owned),
            lines: None,
            warnings: Vec::new(),
        }),
    )
}

fn asks_for_count(text: &str, lines: u64) -> (u16, String) {
    (
        200,
        json(&LeaseAnswer {
            outcome: LeaseOutcome::Ask,
            text: text.to_owned(),
            holder: None,
            lines: Some(lines),
            warnings: Vec::new(),
        }),
    )
}

type Route = dyn Fn(&str, &str) -> (u16, String) + Send + Sync;

#[derive(Clone, Default)]
struct Requests(Arc<Mutex<Vec<(String, String)>>>);

impl Requests {
    fn seen(&self) -> Vec<(String, String)> {
        self.0.lock().expect("requests").clone()
    }

    fn lease(&self) -> Vec<(String, String)> {
        self.seen()
            .into_iter()
            .filter(|(path, _)| path != "/v1/hello")
            .collect()
    }
}

fn serve(fixture: &Fixture, route: Box<Route>) -> Requests {
    let socket = socket_path(&fixture.runtime, &fixture.home).expect("socket");
    let hello = json(&Hello {
        api: API_VERSION,
        team_home: fixture.home.canonicalize().expect("canonical"),
        machine: "box".to_owned(),
        pid: 7,
        started_at: "2026-12-02T10:00:00Z".to_owned(),
        version: "0.1.0".to_owned(),
    });
    let listener = UnixListener::bind(&socket).expect("bind");
    let requests = Requests::default();
    let seen = requests.clone();
    std::thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(mut stream) = stream else { return };
            let mut reader = BufReader::new(stream.try_clone().expect("clone"));
            let mut request = String::new();
            reader.read_line(&mut request).expect("request line");
            let mut length = 0_usize;
            loop {
                let mut header = String::new();
                if reader.read_line(&mut header).expect("header") <= 2 {
                    break;
                }
                if let Some((name, value)) = header.split_once(':')
                    && name.eq_ignore_ascii_case("content-length")
                {
                    length = value.trim().parse().expect("a length");
                }
            }
            let mut body = vec![0; length];
            reader.read_exact(&mut body).expect("body");
            let body = String::from_utf8(body).expect("utf-8");
            let path = request.split(' ').nth(1).unwrap_or_default().to_owned();
            seen.0
                .lock()
                .expect("requests")
                .push((path.clone(), body.clone()));
            let (code, answer) = if path == "/v1/hello" {
                (200, hello.clone())
            } else {
                route(&path, &body)
            };
            let _ = write!(
                stream,
                "HTTP/1.1 {code} X\r\ncontent-type: application/json\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{answer}",
                answer.len()
            );
        }
    });
    requests
}

fn not_running(fixture: &Fixture) -> String {
    format!(
        "teamd is not running for {}: teamd service start, or team-timers enable to install it",
        fixture.home.display()
    )
}

#[test]
fn status_prints_the_lease_as_lines_and_as_one_pretty_object() {
    let fixture = fixture();
    serve(
        &fixture,
        Box::new(|path, _| match path {
            "/v1/lease/status" => (
                200,
                json(&LeaseStatusAnswer {
                    lease: lease(),
                    unconfirmed: None,
                }),
            ),
            _ => (404, String::new()),
        }),
    );

    let output = team(&fixture, &["status"]);
    assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
    assert_eq!(
        (text(&output.stdout), text(&output.stderr)),
        (LINES.to_owned(), String::new())
    );

    let output = team(&fixture, &["status", "--json"]);
    assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
    let stdout = text(&output.stdout);
    assert!(
        stdout.starts_with("{\n  \"holder\": \"mac\",\n"),
        "{stdout}"
    );
    assert_eq!(
        serde_json::from_str::<LeaseStatus>(&stdout).expect("a lease"),
        lease()
    );
}

#[test]
fn status_with_github_unreachable_prints_the_last_known_lease_marked_and_exits_75() {
    let fixture = fixture();
    let unreachable = Error::unavailable(Reason::GithubUnreachable {
        reason: "timed out".to_owned(),
        what: "showing the last known lease, unconfirmed".to_owned(),
    });
    let body = ErrorEnvelope::from(&unreachable).error;
    serve(
        &fixture,
        Box::new(move |_, _| {
            (
                200,
                json(&LeaseStatusAnswer {
                    lease: LeaseStatus {
                        confirmed: false,
                        ..lease()
                    },
                    unconfirmed: Some(body.clone()),
                }),
            )
        }),
    );

    let output = team(&fixture, &["status"]);
    assert_eq!(output.status.code(), Some(75));
    assert_eq!(
        text(&output.stdout),
        format!(
            "UNCONFIRMED: GitHub is unreachable; this is the last known lease\n{}",
            LINES.replace("confirmed: true", "confirmed: false")
        )
    );
    assert_eq!(text(&output.stderr), format!("{unreachable}\n"));

    let output = team(&fixture, &["status", "--json"]);
    assert_eq!(output.status.code(), Some(75));
    let shown: LeaseStatus = serde_json::from_str(&text(&output.stdout)).expect("only the lease");
    assert!(!shown.confirmed);
}

#[test]
fn status_with_no_teamd_prints_the_local_lease_marked_unconfirmed_and_exits_75() {
    let fixture = fixture();
    let state = fixture.user.join(".local/state/agent-team");
    std::fs::create_dir_all(&state).expect("state");
    std::fs::write(
        state.join("probe.json"),
        r#"{"checked_at":"2026-12-04T11:00:00Z","reachable":true,"tip":"c0ffee","lease":{"holder":"mac","epoch":5,"state":"held","taken_at":"2026-12-04T10:00:00Z","renewed_at":"2026-12-04T11:00:00Z","ttl_minutes":60,"stolen_from":null}}"#,
    )
    .expect("probe");

    let output = team(&fixture, &["status"]);
    assert_eq!(output.status.code(), Some(75));
    let stdout = text(&output.stdout);
    assert!(
        stdout.starts_with(
            "UNCONFIRMED: teamd does not answer; this is the last known lease\nholder: mac\nepoch: 5\nstate: held\n"
        ),
        "{stdout}"
    );
    assert!(
        stdout.contains("\nmine: false\n")
            && stdout.ends_with("\nconfirmed: false\nfenced_now: none\n"),
        "{stdout}"
    );
    assert_eq!(
        text(&output.stderr),
        format!(
            "{}; showing the last known lease, unconfirmed\n",
            not_running(&fixture)
        )
    );

    let output = team(&fixture, &["status", "--json"]);
    assert_eq!(output.status.code(), Some(75));
    let shown: LeaseStatus = serde_json::from_str(&text(&output.stdout)).expect("only the lease");
    assert_eq!(
        (shown.holder.as_deref(), shown.epoch, shown.confirmed),
        (Some("mac"), 5, false)
    );

    std::fs::remove_file(state.join("probe.json")).expect("no probe");
    let output = team(&fixture, &["status", "--json"]);
    let shown: LeaseStatus = serde_json::from_str(&text(&output.stdout)).expect("only the lease");
    assert_eq!(
        (shown.holder, shown.state, output.status.code()),
        (None, LeaseState::Released, Some(75))
    );
}

#[test]
fn every_other_subcommand_with_no_teamd_exits_75_saying_so() {
    let fixture = fixture();
    for words in [
        &["check"][..],
        &["take"],
        &["take", "--steal"],
        &["take", "--accept-ledger"],
        &["renew"],
        &["release"],
        &["release", "--commit", "c0ffee"],
        &["anchor", "--commit", "c0ffee"],
    ] {
        let output = team(&fixture, words);
        assert_eq!(output.status.code(), Some(75), "{words:?}");
        assert_eq!(
            (text(&output.stdout), text(&output.stderr)),
            (String::new(), format!("{}\n", not_running(&fixture))),
            "{words:?}"
        );
    }
}

#[test]
fn check_prints_its_line_or_exits_1_saying_why_not() {
    let fixture = fixture();
    serve(
        &fixture,
        Box::new(|_, _| {
            (
                200,
                json(&LeaseCheckAnswer {
                    line: "box holds the lease, epoch 5".to_owned(),
                }),
            )
        }),
    );
    let output = team(&fixture, &["check"]);
    assert_eq!(output.status.code(), Some(0));
    assert_eq!(text(&output.stdout), "box holds the lease, epoch 5\n");

    let fixture = self::fixture();
    let refused = Error::refused(Reason::LeaseReleased {
        holder: Some("mac".to_owned()),
        epoch: 5,
    });
    let answer = failed(&refused);
    serve(&fixture, Box::new(move |_, _| answer.clone()));
    let output = team(&fixture, &["check"]);
    assert_eq!(output.status.code(), Some(1));
    assert_eq!(
        (text(&output.stdout), text(&output.stderr)),
        (String::new(), format!("{refused}\n"))
    );
}

#[test]
fn take_renew_release_and_anchor_print_teamds_words_and_send_their_options() {
    let fixture = fixture();
    let requests = serve(
        &fixture,
        Box::new(|path, _| match path {
            "/v1/lease/take" => (
                200,
                json(&LeaseAnswer {
                    outcome: LeaseOutcome::Written,
                    text: "box holds the lease, epoch 6".to_owned(),
                    holder: None,
                    lines: None,
                    warnings: vec!["the heartbeat is off".to_owned()],
                }),
            ),
            "/v1/lease/renew" => answer(LeaseOutcome::Written, "box renewed the lease", None),
            "/v1/lease/release" => answer(
                LeaseOutcome::Nothing,
                "the lease is already released (never taken)",
                None,
            ),
            "/v1/lease/anchor" => answer(LeaseOutcome::Written, "anchored", None),
            _ => (404, String::new()),
        }),
    );
    for (words, stdout, stderr) in [
        (
            &["take"][..],
            "box holds the lease, epoch 6\n",
            "the heartbeat is off\n",
        ),
        (&["renew"], "box renewed the lease\n", ""),
        (
            &["release", "--commit", "c0ffee"],
            "the lease is already released (never taken)\n",
            "",
        ),
        (
            &["release"],
            "the lease is already released (never taken)\n",
            "",
        ),
        (&["anchor", "--commit", "beef"], "anchored\n", ""),
    ] {
        let output = team(&fixture, words);
        assert_eq!(output.status.code(), Some(0), "{words:?}");
        assert_eq!(
            (text(&output.stdout).as_str(), text(&output.stderr).as_str()),
            (stdout, stderr),
            "{words:?}"
        );
    }
    let bodies: Vec<(String, serde_json::Value)> = requests
        .lease()
        .into_iter()
        .map(|(path, body)| {
            let value = if body.is_empty() {
                serde_json::Value::Null
            } else {
                serde_json::from_str(&body).expect("a JSON body")
            };
            (path, value)
        })
        .collect();
    assert_eq!(
        bodies,
        [
            (
                "/v1/lease/take",
                serde_json::json!({"steal": null, "accept_ledger": null})
            ),
            ("/v1/lease/renew", serde_json::Value::Null),
            ("/v1/lease/release", serde_json::json!({"commit": "c0ffee"})),
            ("/v1/lease/release", serde_json::json!({"commit": null})),
            ("/v1/lease/anchor", serde_json::json!({"commit": "beef"})),
        ]
        .map(|(path, value)| (path.to_owned(), value))
    );
}

#[test]
fn a_refused_or_moving_take_exits_by_its_class() {
    for (error, code) in [
        (
            Error::refused(Reason::LeaseHeld {
                holder: "mac".to_owned(),
                epoch: 5,
                stale: false,
                age_minutes: Some(5),
                unchanged_minutes: 4,
                accepting: false,
            }),
            1,
        ),
        (
            Error::unavailable(Reason::LeaseMoved {
                attempts: 10,
                last: "rejected".to_owned(),
            }),
            75,
        ),
    ] {
        let fixture = fixture();
        let answer = failed(&error);
        serve(&fixture, Box::new(move |_, _| answer.clone()));
        let output = team(&fixture, &["take"]);
        assert_eq!(output.status.code(), Some(code));
        assert_eq!(text(&output.stderr), format!("{error}\n"));
    }
}

const STEAL_PROMPT: &str = "The lease: holder: mac, epoch 5, renewed 2026-12-04T11:00:00Z (5 minutes ago, seen unchanged here for 4 minutes, fresh).\nType the holder's name to steal the lease: ";

fn stealing(holders: &'static [&'static str]) -> Box<Route> {
    Box::new(move |_, body| {
        let request: LeaseTakeRequest = serde_json::from_str(body).expect("a take");
        let steal = request.steal.expect("a steal");
        let asked = |holder: &str| {
            answer(
                LeaseOutcome::Ask,
                &STEAL_PROMPT.replace("mac", holder),
                Some(holder),
            )
        };
        match (steal.shown.as_deref(), steal.holder.as_deref()) {
            (None, None) => asked(holders[0]),
            (Some(shown), Some(typed)) => {
                let now = holders
                    .iter()
                    .position(|holder| *holder == shown)
                    .and_then(|at| holders.get(at + 1))
                    .copied()
                    .unwrap_or(shown);
                if now != shown {
                    asked(now)
                } else if typed == now {
                    answer(
                        LeaseOutcome::Written,
                        &format!("box holds the lease, epoch 6, stolen from {now}"),
                        None,
                    )
                } else {
                    failed(&Error::refused(Reason::StealMistyped {
                        typed: typed.to_owned(),
                        holder: now.to_owned(),
                    }))
                }
            }
            _ => (400, String::new()),
        }
    })
}

#[test]
fn a_steal_takes_on_the_holders_name_typed_on_the_terminal() {
    let fixture = fixture();
    std::fs::write(&fixture.tty, "mac\n").expect("tty");
    let requests = serve(&fixture, stealing(&["mac"]));

    let output = team(&fixture, &["take", "--steal"]);

    assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
    assert_eq!(
        text(&output.stdout),
        "box holds the lease, epoch 6, stolen from mac\n"
    );
    assert_eq!(
        std::fs::read_to_string(&fixture.tty).expect("tty"),
        format!("mac\n{STEAL_PROMPT}")
    );
    let bodies: Vec<String> = requests.lease().into_iter().map(|(_, body)| body).collect();
    assert_eq!(
        bodies,
        [
            json(
                &serde_json::json!({"steal": {"shown": null, "holder": null}, "accept_ledger": null})
            ),
            json(
                &serde_json::json!({"steal": {"shown": "mac", "holder": "mac"}, "accept_ledger": null})
            ),
        ]
    );
}

#[test]
fn a_mistyped_name_refuses_and_no_terminal_steals_nothing() {
    let fixture = fixture();
    std::fs::write(&fixture.tty, "macc\n").expect("tty");
    serve(&fixture, stealing(&["mac"]));
    let output = team(&fixture, &["take", "--steal"]);
    assert_eq!(output.status.code(), Some(1));
    assert_eq!(
        text(&output.stderr),
        format!(
            "{}\n",
            Error::refused(Reason::StealMistyped {
                typed: "macc".to_owned(),
                holder: "mac".to_owned()
            })
        )
    );

    let fixture = self::fixture();
    let requests = serve(&fixture, stealing(&["mac"]));
    let output = team(&fixture, &["take", "--steal"]);
    assert_eq!(output.status.code(), Some(1));
    assert_eq!(
        text(&output.stderr),
        format!(
            "no terminal to confirm the steal on ({}); steal only from your own terminal\n",
            fixture.tty.display()
        )
    );
    assert_eq!(requests.lease().len(), 1);
}

#[test]
fn a_steal_is_asked_again_only_when_the_holder_changed() {
    let fixture = fixture();
    std::fs::write(&fixture.tty, "pc\n").expect("tty");
    let requests = serve(&fixture, stealing(&["mac", "pc"]));

    let output = team(&fixture, &["take", "--steal"]);

    assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
    assert_eq!(
        text(&output.stdout),
        "box holds the lease, epoch 6, stolen from pc\n"
    );
    assert_eq!(
        std::fs::read_to_string(&fixture.tty).expect("tty"),
        format!("pc\n{STEAL_PROMPT}{}", STEAL_PROMPT.replace("mac", "pc"))
    );
    assert_eq!(requests.lease().len(), 3);

    let fixture = self::fixture();
    std::fs::write(&fixture.tty, "mac\n").expect("tty");
    serve(
        &fixture,
        Box::new(|_, _| answer(LeaseOutcome::Ask, STEAL_PROMPT, Some("mac"))),
    );
    let output = team(&fixture, &["take", "--steal"]);
    assert_eq!(output.status.code(), Some(70), "{}", text(&output.stderr));
}

const ACCEPT_PROMPT: &str = "The ledger has 12 lines, head ab12, and does not extend the lease's anchor.\nType its line count to accept it as the team's record: ";

#[test]
fn accept_ledger_takes_only_on_the_line_count_typed() {
    for (typed, code) in [("12", 0), ("11", 1)] {
        let fixture = fixture();
        std::fs::write(&fixture.tty, format!("{typed}\n")).expect("tty");
        let requests = serve(
            &fixture,
            Box::new(|_, body| {
                let request: LeaseTakeRequest = serde_json::from_str(body).expect("a take");
                assert_eq!(request.steal, None);
                match request.accept_ledger.expect("an accept").lines.as_deref() {
                    None => asks_for_count(ACCEPT_PROMPT, 12),
                    Some("12") => {
                        answer(LeaseOutcome::Written, "box holds the lease, epoch 6", None)
                    }
                    Some(typed) => failed(&Error::refused(Reason::AcceptLedgerMiscount {
                        typed: typed.to_owned(),
                        lines: 12,
                    })),
                }
            }),
        );

        let output = team(&fixture, &["take", "--accept-ledger"]);

        assert_eq!(output.status.code(), Some(code), "{}", text(&output.stderr));
        assert_eq!(
            std::fs::read_to_string(&fixture.tty).expect("tty"),
            format!("{typed}\n{ACCEPT_PROMPT}")
        );
        let last = requests.lease().pop().expect("a take").1;
        assert_eq!(
            last,
            json(&serde_json::json!({"steal": null, "accept_ledger": {"lines": typed}}))
        );
    }

    let fixture = fixture();
    serve(&fixture, Box::new(|_, _| asks_for_count(ACCEPT_PROMPT, 12)));
    let output = team(&fixture, &["take", "--accept-ledger"]);
    assert_eq!(output.status.code(), Some(1));
    assert_eq!(
        text(&output.stderr),
        format!(
            "no terminal to confirm the ledger on ({}); accept it only from your own terminal\n",
            fixture.tty.display()
        )
    );
}

#[test]
fn accept_ledger_asks_again_for_a_count_that_changed_and_never_twice_for_one_whatever_the_words() {
    let fixture = fixture();
    std::fs::write(&fixture.tty, "12\n").expect("tty");
    let requests = serve(
        &fixture,
        Box::new(|_, body| {
            let request: LeaseTakeRequest = serde_json::from_str(body).expect("a take");
            match request.accept_ledger.expect("an accept").lines {
                None => asks_for_count("12 lines? ", 12),
                Some(_) => asks_for_count("the ledger has 12 lines: how many? ", 12),
            }
        }),
    );
    let output = team(&fixture, &["take", "--accept-ledger"]);
    assert_eq!(output.status.code(), Some(70), "{}", text(&output.stderr));
    assert_eq!(requests.lease().len(), 2);

    let fixture = self::fixture();
    std::fs::write(&fixture.tty, "13\n").expect("tty");
    let asked = AtomicU64::new(12);
    let requests = serve(
        &fixture,
        Box::new(move |_, _| match asked.fetch_add(1, Ordering::SeqCst) {
            lines @ (12 | 13) => asks_for_count("How many lines? ", lines),
            _ => answer(LeaseOutcome::Written, "box holds the lease, epoch 6", None),
        }),
    );
    let output = team(&fixture, &["take", "--accept-ledger"]);
    assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
    assert_eq!(requests.lease().len(), 3);
}

fn scripted(fixture: &Fixture, asks: Vec<(Option<&'static str>, (u16, String))>) -> Requests {
    let tty = fixture.tty.clone();
    let asks = Mutex::new(asks.into_iter());
    serve(
        fixture,
        Box::new(move |_, _| {
            let (typed, answer) = asks
                .lock()
                .expect("asks")
                .next()
                .expect("an answer for the call");
            if let Some(typed) = typed {
                std::fs::write(&tty, format!("{typed}\n")).expect("tty");
            }
            answer
        }),
    )
}

fn bodies(requests: &Requests) -> Vec<serde_json::Value> {
    requests
        .lease()
        .iter()
        .map(|(_, body)| serde_json::from_str(body).expect("a body"))
        .collect()
}

fn both(holder: Option<&str>, lines: Option<&str>) -> serde_json::Value {
    serde_json::json!({
        "steal": {"shown": holder, "holder": holder},
        "accept_ledger": {"lines": lines},
    })
}

fn asks_for_holder(holder: &str) -> (u16, String) {
    answer(
        LeaseOutcome::Ask,
        &STEAL_PROMPT.replace("mac", holder),
        Some(holder),
    )
}

#[test]
fn a_take_with_both_asks_for_the_holder_then_the_count_and_sends_what_was_typed_together() {
    const TAKEN: &str =
        "box holds the lease, epoch 6, stolen from mac, accepting the ledger at line 12";
    let fixture = fixture();
    let requests = scripted(
        &fixture,
        vec![
            (Some("mac"), asks_for_holder("mac")),
            (Some("12"), asks_for_count(ACCEPT_PROMPT, 12)),
            (None, answer(LeaseOutcome::Written, TAKEN, None)),
        ],
    );

    let output = team(&fixture, &["take", "--steal", "--accept-ledger"]);

    assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
    assert_eq!(text(&output.stdout), format!("{TAKEN}\n"));
    assert_eq!(
        std::fs::read_to_string(&fixture.tty).expect("tty"),
        format!("12\n{ACCEPT_PROMPT}")
    );
    assert_eq!(
        bodies(&requests),
        [
            both(None, None),
            both(Some("mac"), None),
            both(Some("mac"), Some("12")),
        ]
    );
}

#[test]
fn a_take_with_both_asks_for_the_holder_again_when_it_changed_and_keeps_the_count_typed() {
    let fixture = fixture();
    let requests = scripted(
        &fixture,
        vec![
            (Some("mac"), asks_for_holder("mac")),
            (Some("12"), asks_for_count(ACCEPT_PROMPT, 12)),
            (Some("pc"), asks_for_holder("pc")),
            (
                None,
                answer(LeaseOutcome::Written, "box holds the lease, epoch 7", None),
            ),
        ],
    );

    let output = team(&fixture, &["take", "--steal", "--accept-ledger"]);

    assert_eq!(output.status.code(), Some(0), "{}", text(&output.stderr));
    assert_eq!(
        std::fs::read_to_string(&fixture.tty).expect("tty"),
        format!("pc\n{}", STEAL_PROMPT.replace("mac", "pc"))
    );
    assert_eq!(
        bodies(&requests),
        [
            both(None, None),
            both(Some("mac"), None),
            both(Some("mac"), Some("12")),
            both(Some("pc"), Some("12")),
        ]
    );
}

#[test]
fn a_take_with_both_calls_the_same_holder_or_the_same_count_asked_twice_an_error() {
    for again in [
        asks_for_holder("mac"),
        asks_for_count("the ledger has 12 lines: how many? ", 12),
    ] {
        let fixture = fixture();
        let requests = scripted(
            &fixture,
            vec![
                (Some("mac"), asks_for_holder("mac")),
                (Some("12"), asks_for_count(ACCEPT_PROMPT, 12)),
                (None, again),
            ],
        );
        let output = team(&fixture, &["take", "--steal", "--accept-ledger"]);
        assert_eq!(output.status.code(), Some(70), "{}", text(&output.stderr));
        assert!(
            text(&output.stderr).contains("teamd asked again: "),
            "{}",
            text(&output.stderr)
        );
        assert_eq!(requests.lease().len(), 3);
    }
}

#[test]
fn an_ask_for_a_part_whose_option_was_not_given_is_an_error_that_prompts_for_nothing() {
    for (option, names, ask) in [
        ("--accept-ledger", "no line count", asks_for_holder("mac")),
        ("--steal", "no holder", asks_for_count(ACCEPT_PROMPT, 12)),
    ] {
        let fixture = fixture();
        std::fs::write(&fixture.tty, "12\n").expect("tty");
        let requests = scripted(&fixture, vec![(None, ask)]);
        let output = team(&fixture, &["take", option]);
        assert_eq!(output.status.code(), Some(70), "{option}");
        assert!(text(&output.stderr).contains(names), "{option}");
        assert_eq!(requests.lease().len(), 1, "{option}");
        assert_eq!(
            std::fs::read_to_string(&fixture.tty).expect("tty"),
            "12\n",
            "{option}"
        );
    }
}

#[test]
fn an_ask_that_names_neither_a_holder_nor_a_count_is_not_called_a_second_ask() {
    for (options, names) in [
        (&["take", "--accept-ledger"][..], "no line count"),
        (&["take", "--steal"], "no holder"),
        (
            &["take", "--steal", "--accept-ledger"],
            "no holder or line count",
        ),
    ] {
        let fixture = fixture();
        std::fs::write(&fixture.tty, "12\n").expect("tty");
        let requests = serve(
            &fixture,
            Box::new(|_, _| answer(LeaseOutcome::Ask, "How many lines? ", None)),
        );
        let output = team(&fixture, options);
        assert_eq!(output.status.code(), Some(70), "{options:?}");
        let said = text(&output.stderr);
        assert!(!said.contains("asked again"), "{said}");
        assert!(said.contains(names), "{said}");
        assert!(said.contains("another build"), "{said}");
        assert_eq!(requests.lease().len(), 1, "{options:?}");
        assert_eq!(
            std::fs::read_to_string(&fixture.tty).expect("tty"),
            "12\n",
            "{options:?}"
        );
    }
}

#[test]
fn the_assistant_is_refused_take_renew_and_release_but_status_check_and_help_answer() {
    let fixture = fixture();
    for (words, verb) in [
        (&["take"][..], "take"),
        (&["take", "--steal"], "take"),
        (&["renew"], "renew"),
        (&["release"], "release"),
    ] {
        let output = team_as(&fixture, words, Some("assistant"));
        assert_eq!(output.status.code(), Some(1), "{words:?}");
        assert_eq!(
            text(&output.stderr),
            format!(
                "an assistant session runs no team lease {verb}: that is the coordinator's; send it your message\n"
            )
        );
    }
    let requests = serve(
        &fixture,
        Box::new(|path, _| match path {
            "/v1/lease/status" => (
                200,
                json(&LeaseStatusAnswer {
                    lease: lease(),
                    unconfirmed: None,
                }),
            ),
            _ => (
                200,
                json(&LeaseCheckAnswer {
                    line: "box holds the lease, epoch 5".to_owned(),
                }),
            ),
        }),
    );
    for words in [&["status"][..], &["check"]] {
        let output = team_as(&fixture, words, Some("assistant"));
        assert_eq!(output.status.code(), Some(0), "{words:?}");
    }
    assert_eq!(
        requests
            .lease()
            .into_iter()
            .map(|(path, _)| path)
            .collect::<Vec<_>>(),
        ["/v1/lease/status", "/v1/lease/check"]
    );
    for words in [&["--help"][..], &["take", "--help"], &["status", "--help"]] {
        let output = team_as(&fixture, words, Some("assistant"));
        assert_eq!(output.status.code(), Some(0), "{words:?}");
        assert!(text(&output.stdout).contains("Usage:"), "{words:?}");
    }
}

#[test]
fn a_malformed_line_exits_2() {
    let fixture = fixture();
    for words in [
        &[][..],
        &["anchor"],
        &["status", "--steal"],
        &["check", "--json"],
        &["steal"],
    ] {
        let output = team(&fixture, words);
        assert_eq!(output.status.code(), Some(2), "{words:?}");
        assert!(!output.stderr.is_empty(), "{words:?}");
    }
}

#[test]
fn the_terminal_defaults_to_dev_tty() {
    if std::fs::File::open("/dev/tty").is_ok() {
        return;
    }
    let fixture = fixture();
    serve(
        &fixture,
        Box::new(|_, _| answer(LeaseOutcome::Ask, STEAL_PROMPT, Some("mac"))),
    );
    let output = Command::new(env!("CARGO_BIN_EXE_team"))
        .args(["lease", "take", "--steal"])
        .env_clear()
        .env("HOME", &fixture.user)
        .env("TEAM_HOME", &fixture.home)
        .env("XDG_RUNTIME_DIR", &fixture.xdg_runtime)
        .stdin(std::process::Stdio::null())
        .output()
        .expect("team runs");
    assert_eq!(output.status.code(), Some(1));
    assert_eq!(
        text(&output.stderr),
        "no terminal to confirm the steal on (/dev/tty); steal only from your own terminal\n"
    );
}
