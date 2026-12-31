use std::collections::{BTreeMap, BTreeSet};
use std::ffi::OsString;
use std::iter;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use serde_json::Value;
use team_api::door::DoorChannel;
use team_clock::Timestamp;
use team_core::effects::Settle;
use team_core::fence::{self, Holds};
use team_core::items;
use team_core::items::owes::team_ask_key;
use team_core::settings::{
    self as rules, Act, Judged, Line, Question, Seen, Settings, Standing, Text, Told,
};
use team_model::chain::sha256_hex;
use team_model::effect::{EffectKey, EffectKind, EffectState};
use team_model::error::{Error, TeamdReason};
use team_model::event::{NewEvent, Setting as SettingLine, SettingState, SettingWhy};
use team_model::ids::Ts;
use team_model::setting::MachineSetting;
use team_model::time;
use team_model::zone::Shown;
use team_platform::{FileKind, Finished, Platform, ProcessSpec, Stdio};
use tokio::sync::{Mutex, oneshot};

use crate::api::{Job, Shared};
use crate::claimed::{self, Claimed};
use crate::posts::{self, Failure};
use crate::staged::Staged;
use crate::{day, notices, owes};

const LARGEST_SETTING: u64 = 1024 * 1024;
const JQ_LIMIT: Duration = Duration::from_secs(10);
const STEPS: usize = 4;
const PROBLEM_CHARS: usize = 200;
const SHOWN_CHARS: usize = 300;
const GONE: &str = "(its kept copy is gone)";
const WITHHELD: &str = "(withheld: it looks like a secret)";
const CAPACITY_RULE: &str = r#"include "capacity"; include "stack"; capacity_problems($cpus)"#;
const STACK_RULE: &str = r#"include "stack"; settings_problems(settings_kinds)"#;

static BEAT: Mutex<()> = Mutex::const_new(());

struct Looked {
    path: PathBuf,
    seen: Seen,
}

pub async fn beat(shared: Arc<Shared>) {
    if posts::on_lease(&shared, fence::holds_here).await != Holds::Here {
        return;
    }
    let _one = BEAT.lock().await;
    for name in MachineSetting::ALL {
        let kept = keep(&shared, name).await;
        let told = tell(&shared, name).await;
        let asked = ask(&shared, name).await;
        if let Err(error) = kept.and(told).and(asked) {
            tracing::warn!(
                setting = name.file(),
                "the setting was not looked after, so the next beat tries again: {error}"
            );
        }
    }
}

async fn keep(shared: &Arc<Shared>, name: MachineSetting) -> Result<(), Error> {
    let machine = shared.platform.machine()?;
    for _ in 0..STEPS {
        let settings = folded(shared).await?;
        let looked = look(shared, settings.clone(), machine.clone(), name).await?;
        let standing = settings.get(&machine, name);
        match rules::decide(standing, &looked.seen, shared.clock.now()) {
            Act::Nothing => return Ok(()),
            Act::Log(line) => append(shared, *line).await?,
            Act::Repair { starts, target } => repair(shared, &looked, *starts, &target).await?,
        }
    }
    Ok(())
}

async fn folded(shared: &Shared) -> Result<Settings, Error> {
    let (reply, answered) = oneshot::channel();
    let stopped = || {
        Error::from(TeamdReason::TeamdNotRunning(
            shared.identity.team_home.clone(),
        ))
    };
    shared
        .jobs
        .send(Job::Settings(reply))
        .await
        .map_err(|_| stopped())?;
    answered.await.map_err(|_| stopped())?
}

async fn blocking<T: Send + 'static>(
    work: impl FnOnce() -> Result<T, Error> + Send + 'static,
) -> Result<T, Error> {
    tokio::task::spawn_blocking(work)
        .await
        .unwrap_or_else(|error| Err(Error::from(TeamdReason::RuntimeFailed(error.to_string()))))
}

async fn look(
    shared: &Shared,
    settings: Settings,
    machine: String,
    name: MachineSetting,
) -> Result<Looked, Error> {
    let platform = Arc::clone(&shared.platform);
    let rules = shared.code.join("bin/lib");
    blocking(move || {
        let platform = platform.as_ref();
        let path = platform.config_dir().join(name.file());
        let (file, written) = read_setting(platform, &path);
        let standing = settings.get(&machine, name);
        let mut copies = kept_copies(platform, standing);
        let judged = match &file {
            Text::Held(bytes) => {
                let sha = file.sha();
                let copy = keep_copy(platform, &sha, bytes)?;
                copies.insert(sha, bytes.clone());
                judge(platform, &rules, name, &copy)
            }
            Text::Absent => Judged::Valid,
            Text::Unread => Judged::Unclear,
        };
        let mut seen = Seen {
            machine,
            name,
            file,
            judged,
            written,
            copies,
            target: None,
        };
        if !matches!(seen.judged, Judged::Valid) {
            seen.target = standing
                .and_then(|standing| standing.target(&seen))
                .filter(|sha| seen.copies.contains_key(*sha))
                .map(|sha| judge(platform, &rules, name, &copies_of(platform).join(sha)));
        }
        Ok(Looked { path, seen })
    })
    .await
}

fn read_setting(platform: &dyn Platform, path: &Path) -> (Text, Option<Timestamp>) {
    let modified = |path: &Path| {
        platform.file_state(path).map(|state| {
            state.map(|state| {
                (
                    state.kind,
                    state.length,
                    Timestamp::try_from(state.modified).ok(),
                )
            })
        })
    };
    match modified(path) {
        Ok(None) => {
            let directory = path.parent().and_then(|parent| modified(parent).ok());
            (
                Text::Absent,
                directory.flatten().and_then(|(_, _, written)| written),
            )
        }
        Ok(Some((FileKind::File, length, written))) if length <= LARGEST_SETTING => {
            let text = match platform.read(path) {
                Ok(Some(bytes)) => Text::Held(bytes),
                Ok(None) => Text::Absent,
                Err(_) => Text::Unread,
            };
            (text, written)
        }
        Ok(Some((FileKind::File | FileKind::Directory | FileKind::Other, _, written))) => {
            (Text::Unread, written)
        }
        Err(_) => (Text::Unread, None),
    }
}

fn copies_of(platform: &dyn Platform) -> PathBuf {
    platform.state_dir().join("settings")
}

fn kept_copy(platform: &dyn Platform, sha: &str) -> Option<Vec<u8>> {
    platform
        .read(&copies_of(platform).join(sha))
        .ok()
        .flatten()
        .filter(|bytes| sha256_hex(bytes) == sha)
}

fn keep_copy(platform: &dyn Platform, sha: &str, bytes: &[u8]) -> Result<PathBuf, Error> {
    let directory = copies_of(platform);
    let path = directory.join(sha);
    if kept_copy(platform, sha).is_none() {
        platform.create_dir_all(&directory)?;
        platform.make_private(&directory)?;
        platform.replace_private(&path, bytes)?;
    }
    Ok(path)
}

fn kept_copies(platform: &dyn Platform, standing: Option<&Standing>) -> BTreeMap<String, Vec<u8>> {
    standing
        .into_iter()
        .flat_map(named)
        .filter_map(|sha| kept_copy(platform, sha).map(|bytes| (sha.to_owned(), bytes)))
        .collect()
}

fn named(standing: &Standing) -> impl Iterator<Item = &str> {
    let kept = standing
        .good
        .iter()
        .chain(&standing.settled)
        .map(|kept| kept.sha.as_str());
    let asked = standing
        .asking
        .iter()
        .chain(&standing.earlier)
        .map(|question| question.line.said.sha.as_str());
    let doubted = standing.doubts.iter().flat_map(|doubt| {
        iter::once(&doubt.sha)
            .chain(&doubt.settled_since)
            .map(String::as_str)
    });
    kept.chain(asked).chain(doubted)
}

fn judge(platform: &dyn Platform, rules: &Path, name: MachineSetting, copy: &Path) -> Judged {
    let Some(jq) = platform.find_program("jq") else {
        tracing::warn!("a setting could not be judged: there is no jq");
        return Judged::Unclear;
    };
    let mut args = vec![OsString::from("-rs"), "-L".into(), rules.into()];
    match name {
        MachineSetting::Capacity => {
            let Some(cpus) = cores(platform) else {
                tracing::warn!("a setting could not be judged: the cores could not be counted");
                return Judged::Unclear;
            };
            let cpus = cpus.to_string().into();
            args.extend([
                "--argjson".into(),
                "cpus".into(),
                cpus,
                CAPACITY_RULE.into(),
            ]);
        }
        MachineSetting::Stack => args.push(STACK_RULE.into()),
    }
    args.push(copy.into());
    let finished = run(platform, jq, args);
    let judged = match &finished {
        Ok(finished) => verdict(name.file(), finished),
        Err(_) => Judged::Unclear,
    };
    if matches!(judged, Judged::Unclear) {
        tracing::warn!(
            setting = name.file(),
            "a setting could not be judged: jq said {finished:?}"
        );
    }
    judged
}

fn cores(platform: &dyn Platform) -> Option<u32> {
    let nproc = platform
        .find_program("nproc")
        .or_else(|| platform.find_program("gnproc"))?;
    let finished = run(platform, nproc, vec!["--all".into()]).ok()?;
    if !finished.status?.success() {
        return None;
    }
    finished.stdout.trim().parse().ok().filter(|cpus| *cpus > 0)
}

fn run(platform: &dyn Platform, program: PathBuf, args: Vec<OsString>) -> Result<Finished, Error> {
    let mut spec = ProcessSpec::new(program).args(args);
    spec.stdin = Stdio::Null;
    spec.stdout = Stdio::Capture;
    spec.stderr = Stdio::Capture;
    platform
        .spawn(&spec)
        .and_then(|child| platform.finish(child, Some(JQ_LIMIT)))
}

fn verdict(file: &str, finished: &Finished) -> Judged {
    let Some(status) = finished.status else {
        return Judged::Unclear;
    };
    if status.success() {
        return match finished.stdout.lines().find(|line| !line.is_empty()) {
            Some(line) => Judged::Broken(cut(&format!("{file}{line}"), PROBLEM_CHARS)),
            None => Judged::Valid,
        };
    }
    let unparsed = ["jq: parse error", "parse error"]
        .iter()
        .any(|start| finished.stderr.starts_with(start));
    if unparsed {
        Judged::Broken(format!("{file} is not JSON"))
    } else {
        Judged::Unclear
    }
}

fn cut(text: &str, chars: usize) -> String {
    text.chars().take(chars).collect()
}

async fn repair(
    shared: &Arc<Shared>,
    looked: &Looked,
    starts: SettingLine,
    target: &str,
) -> Result<(), Error> {
    let began = withheld(shared, starts.clone()).await;
    let platform = Arc::clone(&shared.platform);
    let path = looked.path.clone();
    let now = blocking(move || Ok(read_setting(platform.as_ref(), &path).0.sha())).await?;
    if now != looked.seen.file.sha() {
        return Ok(());
    }
    record(shared, began).await?;
    let platform = Arc::clone(&shared.platform);
    let path = looked.path.clone();
    let bytes = looked.seen.copies.get(target).cloned();
    let wanted = target.to_owned();
    let put = blocking(move || Ok(put_back(platform.as_ref(), &path, bytes, &wanted))).await?;
    let line = match put {
        Ok(()) => rules::repaired(&starts),
        Err(why) => Some(SettingLine {
            problem: starts.problem.as_ref().map(|problem| {
                let why = cut(&why, PROBLEM_CHARS);
                format!("{problem}; putting it back failed: {why}")
            }),
            why: Some(SettingWhy::Failed),
            ..starts
        }),
    };
    match line {
        Some(line) => append(shared, line).await,
        None => Ok(()),
    }
}

fn put_back(
    platform: &dyn Platform,
    path: &Path,
    bytes: Option<Vec<u8>>,
    target: &str,
) -> Result<(), String> {
    let said = |error: Error| error.to_string();
    let real = platform
        .real_path(path)
        .map_err(said)?
        .unwrap_or_else(|| path.to_path_buf());
    match bytes {
        Some(bytes) => platform.replace_atomically(&real, &bytes).map_err(said)?,
        None => platform.remove(&real).map_err(said)?,
    }
    if read_setting(platform, path).0.sha() == target {
        Ok(())
    } else {
        Err("the file read back is another text".to_owned())
    }
}

async fn scanned(shared: &Arc<Shared>, text: &str) -> Result<(), Error> {
    let staged = Staged::write(shared, text.as_bytes())?;
    posts::scan_files(shared, notices::SURFACE, None, &[&staged.path]).await
}

async fn append(shared: &Arc<Shared>, line: SettingLine) -> Result<(), Error> {
    let line = withheld(shared, line).await;
    record(shared, line).await
}

async fn withheld(shared: &Arc<Shared>, mut line: SettingLine) -> SettingLine {
    if let Some(problem) = &line.problem
        && let Err(error) = scanned(shared, problem).await
    {
        tracing::warn!("a setting's problem is logged withheld: {error}");
        line.problem = Some(WITHHELD.to_owned());
    }
    line
}

async fn record(shared: &Arc<Shared>, line: SettingLine) -> Result<(), Error> {
    let event = NewEvent::team(&day::stamp(shared), line);
    posts::append_all(shared, vec![event], None)
        .await
        .map(|_| ())
}

async fn tell(shared: &Arc<Shared>, name: MachineSetting) -> Result<(), Error> {
    let machine = shared.platform.machine()?;
    let settings = folded(shared).await?;
    let Some(standing) = settings.get(&machine, name) else {
        return Ok(());
    };
    for told in &standing.to_tell {
        let key = EffectKey {
            effect: EffectKind::DoorPost.into(),
            target: DoorChannel::Coordinator.name().to_owned(),
            key: format!(
                "setting/{}/{}/{}",
                name.as_str(),
                told.line.said.state.as_str(),
                told.line.ts.as_str()
            ),
        };
        let done = shared.snapshot.borrow().effects.state(&key) == Some(EffectState::Done);
        if !done {
            post(shared, told, key.key).await?;
        }
    }
    Ok(())
}

async fn post(shared: &Arc<Shared>, told: &Told, key: String) -> Result<(), Error> {
    let zone = day::zone_of(shared).await?;
    let claimed = Claimed::claim(
        shared,
        EffectKind::DoorPost,
        DoorChannel::Coordinator.name(),
        key,
    )
    .await?;
    let sent = match cleared(shared, told, &zone).await {
        Ok(text) => {
            let what = format!("the post about {}", told.line.said.name.file());
            claimed::posted(shared, DoorChannel::Coordinator, &what, text).await
        }
        Err(error) => Err(Failure::Teamd(error)),
    };
    match sent {
        Ok(message) => {
            claimed
                .settle(
                    shared,
                    &Settle::Done,
                    std::slice::from_ref(&message),
                    Vec::new(),
                )
                .await
        }
        Err(failure) => {
            claimed
                .settle(shared, &Settle::Failed(failure.reason()), &[], Vec::new())
                .await
        }
    }
}

async fn ask(shared: &Arc<Shared>, name: MachineSetting) -> Result<(), Error> {
    let machine = shared.platform.machine()?;
    let settings = folded(shared).await?;
    let Some(standing) = settings.get(&machine, name) else {
        return Ok(());
    };
    if let Some(question) = standing
        .asking
        .as_ref()
        .filter(|question| question.item.is_none())
        && !post_question(shared, name, standing, question).await?
    {
        return Ok(());
    }
    let replaced: Vec<String> = standing
        .earlier
        .iter()
        .filter(|question| question.item.is_some() && !question.closed)
        .map(|question| question.id.clone())
        .collect();
    if replaced.is_empty() {
        return Ok(());
    }
    owes::end(shared, replaced).await
}

async fn post_question(
    shared: &Arc<Shared>,
    name: MachineSetting,
    standing: &Standing,
    question: &Question,
) -> Result<bool, Error> {
    let zone = day::zone_of(shared).await?;
    let mut claimed = Claimed::claim(
        shared,
        EffectKind::DoorPost,
        DoorChannel::Coordinator.name(),
        format!("setting-ask/{}", question.id),
    )
    .await?;
    let sent = match question_text(shared, standing, question, &zone).await {
        Ok(text) => {
            let what = format!("the question about {}", name.file());
            claimed::asked(shared, DoorChannel::Coordinator, &what, text.clone())
                .await
                .map(|message| (text, message))
        }
        Err(error) => Err(Failure::Teamd(error)),
    };
    match sent {
        Ok((text, message)) => {
            let place = format!("Discord {}", message.id());
            let messages = vec![message];
            let settled = claimed.settle_line(shared, &Settle::Done, &messages)?;
            owes::ask(
                shared,
                owes::Asking {
                    key: team_ask_key(&question.id),
                    text: items::first_line(&text),
                    place,
                    messages,
                    after: vec![settled],
                },
            )
            .await?;
            Ok(true)
        }
        Err(failure) => {
            claimed
                .settle(shared, &Settle::Failed(failure.reason()), &[], Vec::new())
                .await?;
            Ok(false)
        }
    }
}

async fn question_text(
    shared: &Arc<Shared>,
    standing: &Standing,
    question: &Question,
    zone: &Shown,
) -> Result<String, Error> {
    match question.line.said.state {
        SettingState::Good => changed_question(shared, standing, question).await,
        SettingState::Broken | SettingState::Repaired => {
            broken_question(shared, standing, &question.line, zone).await
        }
    }
}

async fn broken_question(
    shared: &Arc<Shared>,
    standing: &Standing,
    line: &Line,
    zone: &Shown,
) -> Result<String, Error> {
    let platform = Arc::clone(&shared.platform);
    let was = line.said.was.clone();
    let copy = blocking(move || Ok(was.and_then(|sha| kept_copy(platform.as_ref(), &sha)))).await?;
    let text =
        |shown: Option<&str>| broken_words(shared.platform.as_ref(), standing, line, zone, shown);
    let shown = copy.as_deref().map(shown);
    withholding(shared, shown.as_deref(), text).await
}

async fn changed_question(
    shared: &Arc<Shared>,
    standing: &Standing,
    question: &Question,
) -> Result<String, Error> {
    let line = &question.line;
    let platform = Arc::clone(&shared.platform);
    let settled = standing.settled.as_ref().map(|kept| kept.sha.clone());
    let (now, before) = (line.said.sha.clone(), settled.clone());
    let answered_before = question.answered_before.clone();
    let (now, before, answered) = blocking(move || {
        let of = |sha: String| settings_of(platform.as_ref(), &sha);
        Ok((of(now), before.and_then(of), answered_before.and_then(of)))
    })
    .await?;
    let as_it_was = now.is_some() && now == answered;
    let back = settled.map(|sha| {
        let file = line.said.name.file();
        let setting = from_home(
            shared.platform.as_ref(),
            &shared.platform.config_dir().join(file),
        );
        if before.is_none() {
            "I cannot say how to go back: my copy of the settings before is missing or changed."
                .to_owned()
        } else if sha == Text::Absent.sha() {
            format!("To go back: `rm {setting}`")
        } else {
            let copy = from_home(
                shared.platform.as_ref(),
                &copies_of(shared.platform.as_ref()).join(sha),
            );
            format!("To go back: `cp {copy} {setting}`")
        }
    });
    let changed = now.map(|now| changed_keys(before.as_ref(), &now));
    let keys = match changed {
        None => GONE.to_owned(),
        Some(changed) => keys_cleared(shared, &changed).await?,
    };
    let text = |keys: Option<&str>| changed_words(line, keys, as_it_was, back.as_deref());
    withholding(shared, Some(keys.as_str()), text).await
}

fn settings_of(platform: &dyn Platform, sha: &str) -> Option<BTreeMap<String, Value>> {
    if sha == Text::Absent.sha() {
        return Some(BTreeMap::new());
    }
    kept_copy(platform, sha).and_then(|bytes| serde_json::from_slice(&bytes).ok())
}

fn changed_keys(
    before: Option<&BTreeMap<String, Value>>,
    now: &BTreeMap<String, Value>,
) -> Vec<(String, String)> {
    let value = |settings: &BTreeMap<String, Value>, key: &str| {
        settings.get(key).map_or_else(
            || "not set".to_owned(),
            |value| cut(&value.to_string(), SHOWN_CHARS),
        )
    };
    let keys: BTreeSet<&String> = before
        .into_iter()
        .flat_map(BTreeMap::keys)
        .chain(now.keys())
        .collect();
    keys.into_iter()
        .filter(|key| before.is_none_or(|before| before.get(*key) != now.get(*key)))
        .map(|key| {
            let old = before.map_or_else(|| "not known".to_owned(), |before| value(before, key));
            (key.clone(), format!("{old} -> {}", value(now, key)))
        })
        .collect()
}

async fn keys_cleared(shared: &Arc<Shared>, changed: &[(String, String)]) -> Result<String, Error> {
    let mut lines = Vec::new();
    for (key, change) in changed {
        let line = format!("{key}: {change}");
        lines.push(match scanned(shared, &line).await {
            Ok(()) => line,
            Err(error) if refused(&error) => format!("{key}: {WITHHELD}"),
            Err(error) => return Err(error),
        });
    }
    Ok(lines.join("\n"))
}

fn changed_words(line: &Line, keys: Option<&str>, as_it_was: bool, back: Option<&str>) -> String {
    let file = line.said.name.file();
    let machine = &line.said.machine;
    let mut lines = vec![format!(
        "`{file}` on {machine} changed, and I cannot tell who changed it. Was it meant?"
    )];
    lines.extend(keys.filter(|keys| !keys.is_empty()).map(str::to_owned));
    if line.said.sha == Text::Absent.sha() {
        lines.push("The file is gone, so every setting is at its default.".to_owned());
    }
    if as_it_was {
        lines.push("You answered an hour ago or more, and the file is as it was.".to_owned());
    }
    lines.push(
        "The change is valid and in force, and nothing was written. \
         If it was meant, answer `yes`."
            .to_owned(),
    );
    lines.extend(back.map(str::to_owned));
    lines.join("\n")
}

async fn withholding(
    shared: &Arc<Shared>,
    shown: Option<&str>,
    text: impl Fn(Option<&str>) -> String,
) -> Result<String, Error> {
    let whole = text(shown);
    match scanned(shared, &whole).await {
        Ok(()) => Ok(whole),
        Err(error) if refused(&error) => {
            let withheld = text(shown.map(|_| WITHHELD));
            scanned(shared, &withheld).await?;
            Ok(withheld)
        }
        Err(error) => Err(error),
    }
}

fn broken_words(
    platform: &dyn Platform,
    standing: &Standing,
    line: &Line,
    zone: &Shown,
    shown: Option<&str>,
) -> String {
    let said = &line.said;
    let file = said.name.file();
    let machine = &said.machine;
    let why = said.why.map_or("", why_words);
    let mut lines = vec![format!(
        "`{file}` on {machine} is broken, and I did not put it back: {why}."
    )];
    if let Some(problem) = &said.problem {
        lines.push(format!("What is wrong: {problem}"));
    }
    lines.push(
        match said.name {
            MachineSetting::Capacity => {
                "Until it is fixed no worker starts, since `team-capacity` refuses the file."
            }
            MachineSetting::Stack => {
                "Until it is fixed the heartbeat's Docker steps fail, since they refuse the file."
            }
        }
        .to_owned(),
    );
    let written = if said.why == Some(SettingWhy::Failed) {
        "The write did not take."
    } else {
        "Nothing was written."
    };
    let target = said.was.as_deref().and_then(|sha| {
        let absent = (sha == Text::Absent.sha())
            .then(|| "no file, so every setting is at its default.".to_owned());
        let kept = shown.map(|shown| {
            let copy = from_home(platform, &copies_of(platform).join(sha));
            format!("{shown}, kept in `{copy}`")
        });
        let holds = absent.or(kept)?;
        let since = standing.good.as_ref().filter(|good| good.sha == sha);
        Some(match since {
            Some(good) => format!(
                "The last settings that worked, since {}: {holds}",
                at(zone, &good.since, Shown::stamp)
            ),
            None => format!("The settings from before the change you did not confirm: {holds}"),
        })
    });
    lines.push(match target {
        Some(target) => format!("{written} {target}"),
        None => written.to_owned(),
    });
    if said
        .was
        .as_deref()
        .is_some_and(|was| standing.asked_and_not_answered(was))
    {
        lines.push("I had asked whether those were meant, and you have not said yet.".to_owned());
    }
    lines.push("What should it hold?".to_owned());
    lines.join("\n")
}

fn why_words(why: SettingWhy) -> &'static str {
    match why {
        SettingWhy::NoGood => "I have no copy of it that worked, or none that you confirmed",
        SettingWhy::Refused => "the team's code no longer takes the last settings that worked",
        SettingWhy::Twice => {
            "I began to put it back twice in the last 24 hours, and it is broken again"
        }
        SettingWhy::Failed => "putting it back did not work",
        SettingWhy::CopyLost => "my copy of the last settings that worked is missing or changed",
        SettingWhy::Unread => "it cannot be read, so I cannot keep its text",
        SettingWhy::Still => "it is still broken after your last answer",
    }
}

async fn cleared(shared: &Arc<Shared>, told: &Told, zone: &Shown) -> Result<String, Error> {
    let platform = Arc::clone(&shared.platform);
    let restored = told.line.said.sha.clone();
    let settings = blocking(move || Ok(kept_copy(platform.as_ref(), &restored))).await?;
    let words = |shown: Option<&str>| words(shared.platform.as_ref(), told, zone, shown);
    let shown = (told.line.said.sha != Text::Absent.sha())
        .then(|| settings.as_deref().map_or_else(|| GONE.to_owned(), shown));
    withholding(shared, shown.as_deref(), words).await
}

fn refused(error: &Error) -> bool {
    notices::scan_why(&error.to_string()).is_some_and(|why| why.starts_with("refused at "))
}

fn shown(bytes: &[u8]) -> String {
    let compact = serde_json::from_slice::<Value>(bytes).map_or_else(
        |_| String::from_utf8_lossy(bytes).trim().to_owned(),
        |value| value.to_string(),
    );
    cut(&compact, SHOWN_CHARS)
}

fn words(platform: &dyn Platform, told: &Told, zone: &Shown, shown: Option<&str>) -> String {
    let line = &told.line.said;
    let file = line.name.file();
    let machine = &line.machine;
    match line.state {
        SettingState::Good => {
            let now = shown.unwrap_or("no file, every setting at its default");
            format!(
                "Since your answer, `{file}` on {machine} is taken as you want it: {now}. \
                 If it is not, say so here."
            )
        }
        SettingState::Broken | SettingState::Repaired => {
            let clock = at(zone, &told.line.ts, Shown::clock);
            let problem = told.problem.as_deref().unwrap_or_default();
            let since = told
                .was_good_since
                .as_ref()
                .map(|ts| at(zone, ts, Shown::stamp));
            let put = match (shown, since) {
                (Some(shown), Some(since)) => {
                    format!("the settings in force since {since}: {shown}")
                }
                (Some(shown), None) => {
                    format!("the settings from before the change you did not confirm: {shown}")
                }
                (None, Some(since)) => {
                    format!("no file, so every setting is at its default again, as since {since}")
                }
                (None, None) => "no file, so every setting is at its default again, \
                                 as before the change you did not confirm"
                    .to_owned(),
            };
            let broken = line.was.as_deref().unwrap_or_default();
            let kept = from_home(platform, &copies_of(platform).join(broken));
            let setting = from_home(platform, &platform.config_dir().join(file));
            format!(
                "`{file}` on {machine} was broken, so I put it back at {clock}.\n\
                 What broke: {problem}\n\
                 Put back: {put}\n\
                 To undo: take the text kept in `{kept}`, correct it, and save it as \
                 `{setting}`. A text that is still broken is not kept: I put the file back at \
                 most twice in 24 hours, and then ask."
            )
        }
    }
}

fn at(zone: &Shown, ts: &Ts, show: fn(&Shown, Timestamp) -> String) -> String {
    time::utc(ts.as_str()).map_or_else(|| ts.as_str().to_owned(), |at| show(zone, at))
}

fn from_home(platform: &dyn Platform, path: &Path) -> String {
    let config = platform.config_dir();
    let home = config.ancestors().nth(2);
    match home.and_then(|home| path.strip_prefix(home).ok()) {
        Some(rest) => format!("~/{}", rest.display()),
        None => path.display().to_string(),
    }
}
