use std::fs::{self, File, OpenOptions, Permissions};
use std::io;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde_json::Value;
use team_clock::{Clock, Timestamp};
use team_fetch::failure::{Failure, Tool};
use team_fetch::link::{Host, Kind};
use team_platform::Platform;

use crate::capability::Capabilities;
use crate::hosts::Reach;
use crate::page::MOST_PAGE_BYTES;
use crate::pins::{YT_DLP, sha256};
use crate::repository::AS_JSON;
use crate::scratch::Scratch;
use crate::stage::{Ending, Ran, ReadOnly, Runner, Runs, Stage, local_error};
use crate::versions::{LAST_LOOK, Release, Version, Versions};
use crate::yt_dlp::{FLAGS, METADATA_LIMIT, PROGRAM};
use crate::{curl, state, work};

const LOCK: &str = "yt-dlp.lock";
const EVERY: Duration = Duration::from_secs(24 * 60 * 60);
const LATEST: &str = "https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest";
const RELEASES: &str = "https://github.com/yt-dlp/yt-dlp/releases/download";
const SUMS: &str = "SHA2-256SUMS";
const SIGNATURE: &str = "SHA2-256SUMS.sig";
const FILE: &str = "yt-dlp_linux";
const AS_A_FILE: &str = "Accept: application/octet-stream";
const PAGE_LIMIT: Duration = Duration::from_secs(60);
const DOWNLOAD_LIMIT: Duration = Duration::from_secs(300);
const MOST_PROGRAM_BYTES: &str = "209715200";
const MOST_SUMS_BYTES: u64 = 64 * 1024;
const KEY: &[u8] = include_bytes!("yt-dlp.gpg");
const KEYRING: &str = "/tools/yt-dlp.gpg";

pub(crate) struct Current {
    pub(crate) version: Version,
    pub(crate) asked: Vec<Host>,
}

pub(crate) fn current(
    platform: &dyn Platform,
    runner: &dyn Runner,
    clock: &dyn Clock,
    capabilities: &Capabilities<'_>,
    kind: Kind,
) -> Result<Current, Failure> {
    let versions = capabilities.yt_dlp();
    let asked = look(platform, runner, clock, &versions).unwrap_or_default();
    let version = versions.in_use().ok_or(Failure::MissingTool {
        kind,
        tool: Tool {
            name: YT_DLP.name,
            installable: true,
        },
    })?;
    Ok(Current { version, asked })
}

fn look(
    platform: &dyn Platform,
    runner: &dyn Runner,
    clock: &dyn Clock,
    versions: &Versions<'_>,
) -> Result<Vec<Host>, Failure> {
    let held = state::hold(platform, LOCK)?;
    let last = held.state.join(LAST_LOOK);
    if state::last(platform, &last)?.is_some_and(|at| is_recent(at, clock.now())) {
        return Ok(Vec::new());
    }
    state::keep(platform, clock, &last)?;
    let scratch = Scratch::within(&platform.temp_dir()).map_err(local_error)?;
    let work = scratch.path().join("work");
    let keyring = scratch.path().join("yt-dlp.gpg");
    fs::create_dir(&work)
        .and_then(|()| fs::write(&keyring, KEY))
        .map_err(local_error)?;
    let mut update = Update {
        versions,
        runs: Runs::new(runner, &work),
        keyring,
    };
    let _ = update.take_newest();
    let _ = fs::remove_file(versions.partial());
    Ok(update.runs.hosts)
}

fn is_recent(last: Timestamp, now: Timestamp) -> bool {
    Duration::try_from(now.duration_since(last)).is_ok_and(|since| since < EVERY)
}

struct Update<'a> {
    versions: &'a Versions<'a>,
    runs: Runs<'a>,
    keyring: PathBuf,
}

impl Update<'_> {
    fn take_newest(&mut self) -> Option<()> {
        let before = self.versions.in_use()?;
        let release = self.newest()?;
        if release <= before.release {
            return None;
        }
        self.download(&release, SUMS, MOST_PAGE_BYTES, PAGE_LIMIT)?;
        self.download(&release, SIGNATURE, MOST_PAGE_BYTES, PAGE_LIMIT)?;
        self.run(&self.signed())?;
        let listed = self.listed()?;
        self.download(&release, FILE, MOST_PROGRAM_BYTES, DOWNLOAD_LIMIT)?;
        self.copied(&listed).ok().filter(|right| *right)?;
        self.prints(&release)?;
        self.versions.take(&release, &listed, &before).ok()
    }

    fn newest(&mut self) -> Option<Release> {
        let asked = ["--fail"]
            .into_iter()
            .chain(curl::answering(AS_JSON, MOST_PAGE_BYTES))
            .chain(["--", LATEST]);
        let stage = curl::stage(Reach::TOOL_UPDATE, PAGE_LIMIT, curl::AS_ITSELF, asked);
        let answer: Value = serde_json::from_slice(&self.run(&stage)?.output).ok()?;
        Release::read(answer.get("tag_name")?.as_str()?)
    }

    fn download(
        &mut self,
        release: &Release,
        name: &str,
        most_bytes: &str,
        limit: Duration,
    ) -> Option<()> {
        let address = format!("{RELEASES}/{}/{name}", release.name());
        let asked = ["--fail"]
            .into_iter()
            .chain(curl::answering(AS_A_FILE, most_bytes))
            .chain(["--output", name, "--", &address]);
        let stage = curl::stage(Reach::TOOL_UPDATE, limit, curl::AS_ITSELF, asked);
        self.run(&stage).map(drop)
    }

    fn signed(&self) -> Stage {
        let args = [
            "--homedir",
            "/tmp",
            "--keyring",
            KEYRING,
            "/work/SHA2-256SUMS.sig",
            "/work/SHA2-256SUMS",
        ];
        Stage {
            args: args.map(Into::into).to_vec(),
            read_only: vec![ReadOnly {
                from: self.keyring.clone(),
                to: KEYRING.into(),
            }],
            ..Stage::new("/usr/bin/gpgv", PAGE_LIMIT)
        }
    }

    fn listed(&self) -> Option<String> {
        let sums = work::read(self.runs.work, Path::new(SUMS), MOST_SUMS_BYTES).ok()?;
        let sums = String::from_utf8(sums).ok()?;
        let (sum, _) = sums
            .lines()
            .filter_map(|line| line.split_once("  "))
            .find(|(_, name)| *name == FILE)?;
        Some(sum.to_owned())
    }

    fn copied(&self, listed: &str) -> io::Result<bool> {
        let partial = self.versions.partial();
        let _ = fs::remove_file(&partial);
        let mut downloaded = work::open(self.runs.work, Path::new(FILE))?;
        let mut copy = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&partial)?;
        io::copy(&mut downloaded, &mut copy)?;
        copy.set_permissions(Permissions::from_mode(0o755))?;
        copy.sync_all()?;
        Ok(sha256(&File::open(&partial)?)? == listed)
    }

    fn prints(&mut self, release: &Release) -> Option<()> {
        let stage = Stage {
            args: FLAGS
                .into_iter()
                .chain(["--version"])
                .map(Into::into)
                .collect(),
            read_only: vec![ReadOnly {
                from: self.versions.partial(),
                to: PROGRAM.into(),
            }],
            ..Stage::new(PROGRAM, METADATA_LIMIT)
        };
        let printed = self.run(&stage)?.output;
        (String::from_utf8_lossy(&printed).trim() == release.name()).then_some(())
    }

    fn run(&mut self, stage: &Stage) -> Option<Ran> {
        let ran = self.runs.run(stage).ok()?;
        (ran.ending == Ending::Exited(0)).then_some(ran)
    }
}
