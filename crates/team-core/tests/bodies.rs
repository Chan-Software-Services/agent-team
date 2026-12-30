#![cfg(test)]

use std::collections::HashSet;
use std::fs::{self, File};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::PathBuf;
use std::time::{Duration, SystemTime};

use serde_json::{Value, json};
use team_core::bodies::{self, Changed, Store};
use team_core::ledger;
use team_core::writer::{Batch, Batched, Writer};
use team_model::error::{Class, Error, ItemReason};
use team_model::ids::{BodyHash, ProposalId};
use team_model::lease::{LocalLease, RECORD, State};
use team_model::lifecycle::TABLE;
use team_platform::Platform;
use team_platform::fake::{FakePlatform, Operation};
use tempfile::TempDir;

const BODY: &[u8] = b"# Cache the plans\n\nThe list reads each plan twice.\n";
const DAY: Duration = Duration::from_secs(24 * 60 * 60);

struct Home {
    _root: TempDir,
    platform: FakePlatform,
    home: PathBuf,
}

impl Home {
    fn new() -> Home {
        let root = TempDir::new().expect("a temporary directory");
        let platform = FakePlatform::new(root.path()).expect("the fake platform");
        let home = root.path().join("records");
        fs::create_dir(&home).expect("the team home");
        Home {
            _root: root,
            platform,
            home,
        }
    }

    fn open(&self) -> Writer {
        Writer::open(
            &self.platform,
            &self.home,
            TABLE.lifecycle_from.map(str::to_owned),
        )
        .expect("the writer")
    }

    fn file(&self, hash: &BodyHash) -> PathBuf {
        self.home.join("proposals").join(format!("{hash}.md"))
    }

    fn ledger(&self) -> String {
        fs::read_to_string(ledger::ledger_path(&self.home)).unwrap_or_default()
    }

    fn propose(
        &self,
        writer: &mut Writer,
        body: &[u8],
        gone: &dyn Fn() -> bool,
    ) -> Result<Batched, Error> {
        bodies::append(&self.platform, writer, &[body], &proposing(body), gone)
    }

    fn replaced(&self) -> usize {
        self.platform
            .operations()
            .iter()
            .filter(|done| matches!(done, Operation::ReplaceAtomically { .. }))
            .count()
    }

    fn age(&self, hash: &BodyHash, age: Duration) {
        aged(&self.file(hash), age);
    }
}

fn aged(file: &PathBuf, age: Duration) {
    File::options()
        .write(true)
        .open(file)
        .and_then(|file| file.set_modified(SystemTime::now() - age))
        .expect("the file's time");
}

fn proposing(body: &[u8]) -> Batch {
    let event = json!({
        "ts": "2026-12-12T09:00:00Z", "task": "team", "event": "proposal-proposed",
        "proposal": "cache-plans", "kind": "work", "project": "proj", "summary": "cache the plans",
        "priority": 2, "size": "S", "body": BodyHash::of(body),
    });
    batch(&event, "propose/cache-plans")
}

fn batch(event: &Value, key: &str) -> Batch {
    Batch {
        writer: "teamd".to_owned(),
        events: vec![ledger::read(&event.to_string(), "teamd").expect("an event")],
        wait: Some(Duration::ZERO),
        key: Some(key.to_owned()),
    }
}

fn staying() -> bool {
    false
}

#[test]
fn a_body_is_written_once_under_its_bytes_hash_and_read_back() {
    let home = Home::new();
    let hash = bodies::write(&home.platform, &home.home, BODY).expect("the body");
    assert_eq!(hash, BodyHash::of(BODY));
    assert_eq!(fs::read(home.file(&hash)).expect("the file"), BODY);
    assert_eq!(home.replaced(), 1);

    let again = bodies::write(&home.platform, &home.home, BODY).expect("the same body");
    assert_eq!(again, hash);
    assert_eq!(home.replaced(), 1, "the same bytes write nothing");
    assert_eq!(
        bodies::read(&home.platform, &home.home, &hash).expect("the read"),
        Some(BODY.to_vec())
    );
    assert_eq!(
        bodies::read(&home.platform, &home.home, &BodyHash::of(b"absent")).expect("the read"),
        None
    );
}

#[test]
fn the_body_is_on_disk_before_the_event_that_names_it() {
    let home = Home::new();
    let mut writer = home.open();
    let written = home
        .propose(&mut writer, BODY, &staying)
        .expect("the proposal");
    assert!(!written.already);
    let operations = home.platform.operations();
    let place = |wanted: &dyn Fn(&Operation) -> bool| {
        operations
            .iter()
            .position(wanted)
            .expect("the operation ran")
    };
    let file = home.file(&BodyHash::of(BODY));
    let body =
        place(&|done| matches!(done, Operation::ReplaceAtomically { path, .. } if *path == file));
    let event = place(&|done| matches!(done, Operation::AppendLines { .. }));
    assert!(body < event, "the body first: {operations:?}");
}

#[test]
fn a_writer_killed_between_the_file_and_the_event_leaves_an_orphan_and_a_rerun_logs_once() {
    let home = Home::new();
    let mut writer = home.open();
    let hash = BodyHash::of(BODY);
    let file = home.file(&hash);
    let killed = catch_unwind(AssertUnwindSafe(|| {
        home.propose(&mut writer, BODY, &|| {
            assert!(!file.exists(), "killed here");
            false
        })
    }));
    assert!(killed.is_err(), "the writer dies once the file is there");
    drop(writer);
    assert_eq!(fs::read(&file).expect("the orphan"), BODY);
    assert_eq!(home.ledger(), "", "no event names it");

    let mut writer = home.open();
    assert!(!writer.replay().queue.named().contains(&hash));
    let written = home.replaced();
    home.propose(&mut writer, BODY, &staying)
        .expect("the same command again");
    assert_eq!(home.replaced(), written, "the file was there");
    let again = home
        .propose(&mut writer, BODY, &staying)
        .expect("a third time");
    assert!(again.already);
    assert_eq!(home.ledger().lines().count(), 1);
    assert!(writer.replay().queue.named().contains(&hash));
}

#[test]
fn a_machine_without_the_lease_writes_no_body() {
    let home = Home::new();
    let mut writer = home.open();
    let config = home.platform.config_dir();
    fs::create_dir_all(&config).expect("the config directory");
    fs::write(config.join("machine"), "m1\n").expect("the machine");
    let state = home.platform.state_dir();
    fs::create_dir_all(&state).expect("the state directory");
    let elsewhere = LocalLease {
        commit: "c1".to_owned(),
        holder: Some("m2".to_owned()),
        epoch: 3,
        state: State::Held,
        taken_at: Some("2026-12-01T09:00:00Z".to_owned()),
        written_at: "2026-12-01T09:00:00Z".to_owned(),
    };
    fs::write(
        state.join(RECORD),
        serde_json::to_vec(&elsewhere).expect("the record's bytes"),
    )
    .expect("the record");
    let refused = home
        .propose(&mut writer, BODY, &staying)
        .expect_err("another machine holds the lease");
    assert_eq!(refused.class, Class::Refused);
    assert!(!home.home.join("proposals").exists());
}

#[test]
fn a_hand_edited_body_is_named_reads_as_missing_and_is_never_repaired() {
    let home = Home::new();
    let hash = bodies::write(&home.platform, &home.home, BODY).expect("the body");
    let kept = bodies::write(&home.platform, &home.home, b"another\n").expect("another body");
    let by_hand = b"# Cache the plans, and the costs\n";
    fs::write(home.file(&hash), by_hand).expect("the hand edit");
    fs::write(home.home.join("proposals/notes.md"), "no body").expect("a file of no hash's name");

    let store = bodies::check(&home.platform, &home.home).expect("the store's check");
    let holds = BodyHash::of(by_hand);
    assert_eq!(
        store,
        Store {
            whole: HashSet::from([kept.clone()]),
            changed: vec![Changed {
                named: hash.clone(),
                holds: holds.clone(),
            }],
        }
    );
    let words = format!("proposals/{hash}.md was changed by hand: its bytes hash to {holds}");
    assert_eq!(store.changed[0].to_string(), words);
    assert_eq!(
        bodies::read(&home.platform, &home.home, &hash).expect("the read"),
        None
    );
    assert!(
        bodies::read(&home.platform, &home.home, &kept)
            .expect("the read")
            .is_some()
    );

    let refused = bodies::write(&home.platform, &home.home, BODY).expect_err("the file is changed");
    assert_eq!(
        refused,
        Error::from(ItemReason::BodyChanged {
            named: hash.clone(),
            holds
        })
    );
    assert_eq!(refused.to_string(), words);
    assert_eq!(fs::read(home.file(&hash)).expect("the file"), by_hand);
}

#[test]
fn only_a_file_no_event_names_and_older_than_a_day_is_removed() {
    let home = Home::new();
    let mut writer = home.open();
    let late = Duration::from_secs(1);
    let named = BodyHash::of(BODY);
    home.propose(&mut writer, BODY, &staying)
        .expect("the proposal");
    let amended = b"# Cache the plans and the costs\n";
    let amending = json!({
        "ts": "2026-12-12T09:01:00Z", "task": "team", "event": "proposal-amended",
        "proposal": "cache-plans", "body": BodyHash::of(amended),
    });
    bodies::append(
        &home.platform,
        &mut writer,
        &[amended],
        &batch(&amending, "amend/1"),
        &staying,
    )
    .expect("the amendment");
    let refused = b"# A proposal nobody opened\n";
    let refused_event = json!({
        "ts": "2026-12-12T09:02:00Z", "task": "team", "event": "proposal-amended",
        "proposal": "never-proposed", "body": BodyHash::of(refused),
    });
    bodies::append(
        &home.platform,
        &mut writer,
        &[refused],
        &batch(&refused_event, "amend/2"),
        &staying,
    )
    .expect("a line the fold refuses");
    let orphan = bodies::write(&home.platform, &home.home, b"old orphan\n").expect("an orphan");
    let young = bodies::write(&home.platform, &home.home, b"young orphan\n").expect("an orphan");
    let by_hand = home.home.join("proposals/notes.md");
    fs::write(&by_hand, "put here by hand").expect("a file of no hash's name");
    for hash in [
        &named,
        &BodyHash::of(amended),
        &BodyHash::of(refused),
        &orphan,
    ] {
        home.age(hash, DAY + late);
    }
    home.age(&young, DAY - Duration::from_secs(60));
    aged(&by_hand, DAY + late);

    let mut removed = Vec::new();
    bodies::sweep(
        &home.platform,
        &home.home,
        writer.replay().queue.named(),
        SystemTime::now(),
        &mut |file| removed.push(file.to_owned()),
    )
    .expect("the sweep");
    assert_eq!(removed.len(), 2);
    assert!(removed.contains(&format!("proposals/{orphan}.md")));
    assert!(removed.contains(&"proposals/notes.md".to_owned()));
    assert!(!home.file(&orphan).exists());
    for hash in [
        &named,
        &BodyHash::of(amended),
        &BodyHash::of(refused),
        &young,
    ] {
        assert!(home.file(hash).exists(), "{hash} stays");
    }
    assert_eq!(
        writer
            .replay()
            .queue
            .proposals()
            .get(&ProposalId::new("cache-plans").expect("the id"))
            .map(|known| known.body.clone()),
        Some(BodyHash::of(amended))
    );
}

#[test]
fn a_body_goes_where_its_store_directory_says_and_proposals_stay_put() {
    let home = Home::new();
    let store = "tasks/T12/consults";
    let hash = bodies::write_in(&home.platform, &home.home, store, BODY).expect("the body");
    let file = home.home.join(store).join(format!("{hash}.md"));
    assert_eq!(fs::read(&file).expect("the file"), BODY);
    assert!(
        !home.file(&hash).exists(),
        "a consult's body is not a proposal's"
    );
    assert_eq!(bodies::name_in(store, &hash), format!("{store}/{hash}.md"));
    assert_eq!(
        bodies::read_in(&home.platform, &home.home, store, &hash).expect("the read"),
        Some(BODY.to_vec())
    );
    assert_eq!(
        bodies::read(&home.platform, &home.home, &hash).expect("the read"),
        None,
        "the proposals store does not hold it"
    );

    let again = bodies::write_in(&home.platform, &home.home, store, BODY).expect("the same");
    assert_eq!((again, home.replaced()), (hash.clone(), 1));

    fs::write(&file, b"by hand\n").expect("an edit");
    let refused =
        bodies::write_in(&home.platform, &home.home, store, BODY).expect_err("the file is changed");
    assert_eq!(
        refused,
        Error::from(ItemReason::BodyChanged {
            named: hash.clone(),
            holds: BodyHash::of(b"by hand\n"),
        })
    );
}

#[test]
fn an_append_in_a_store_writes_the_body_there_before_its_event() {
    let home = Home::new();
    let mut writer = home.open();
    let hash = BodyHash::of(BODY);
    bodies::append_in(
        &home.platform,
        &mut writer,
        "consults",
        &[BODY],
        &proposing(BODY),
        &staying,
    )
    .expect("the append");
    assert!(
        home.home
            .join("consults")
            .join(format!("{hash}.md"))
            .exists()
    );
    assert!(home.ledger().contains(&hash.to_string()));
    assert!(!home.file(&hash).exists());
}
