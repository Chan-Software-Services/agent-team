use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};

use serde_json::Value;
use team_fetch::failure::{Failure, Tool};
use team_fetch::fetcher::{Capability, Extent};
use team_fetch::link::Kind;
use team_fetch::text::Line;
use team_platform::{Platform, paths};

use crate::install;
use crate::pdf;
use crate::pins::{PINS, Pin, SPEECH_MODEL, VOICE_MODEL, WHISPER, YT_DLP};
use crate::sandbox::{BASH, BUBBLEWRAP};
use crate::stage::{ReadOnly, Runner};
use crate::versions::Versions;

pub const CHROME: [&str; 4] = [
    "google-chrome-stable",
    "google-chrome",
    "chromium",
    "chromium-browser",
];

const SYSTEM_PROGRAMS: &str = "/usr/bin";
const PACKAGES: [Need; 2] = [
    Need::Package {
        name: "the npm package @mozilla/readability",
        place: "@mozilla/readability",
    },
    Need::Package {
        name: "the npm package linkedom",
        place: "linkedom",
    },
];
const FFMPEG: Need = Need::System("ffmpeg");
const SPEECH: [Need; 5] = [
    FFMPEG,
    Need::System("ffprobe"),
    Need::Pinned(WHISPER),
    Need::Pinned(SPEECH_MODEL),
    Need::Pinned(VOICE_MODEL),
];
pub const NODE_PROGRAM: &str = "node";
pub(crate) const NODE_INSIDE: &str = "/opt/node";
const NODE: Need = Need::OnPath {
    name: "Node",
    programs: &[NODE_PROGRAM],
};

const PDFTOTEXT: Need = Need::System(pdf::NAME);

#[derive(Debug, Clone, Copy)]
enum Need {
    OnPath {
        name: &'static str,
        programs: &'static [&'static str],
    },
    System(&'static str),
    Pinned(Pin),
    Package {
        name: &'static str,
        place: &'static str,
    },
}

impl Need {
    const fn tool(self) -> Tool {
        match self {
            Self::OnPath { name, .. } | Self::System(name) | Self::Package { name, .. } => Tool {
                name,
                installable: false,
            },
            Self::Pinned(pin) => Tool {
                name: pin.name,
                installable: true,
            },
        }
    }
}

pub struct Capabilities<'a> {
    platform: &'a dyn Platform,
    runner: &'a dyn Runner,
    servers: PathBuf,
    system: PathBuf,
    pins: &'a [Pin],
}

impl<'a> Capabilities<'a> {
    #[must_use]
    pub fn new(platform: &'a dyn Platform, runner: &'a dyn Runner, servers: &Path) -> Self {
        Self {
            platform,
            runner,
            servers: servers.to_path_buf(),
            system: SYSTEM_PROGRAMS.into(),
            pins: &PINS,
        }
    }

    #[must_use]
    pub fn with_system_programs_in(mut self, directory: &Path) -> Self {
        self.system = directory.to_path_buf();
        self
    }

    #[must_use]
    pub fn with_pins(mut self, pins: &'a [Pin]) -> Self {
        self.pins = pins;
        self
    }

    #[must_use]
    pub fn of(&self, kind: Kind) -> Capability {
        let (needed, wanted, without_wanted) = needs(kind);
        let mut missing = self.sandbox();
        missing.extend(self.lacking(&needed));
        let stopped = !missing.is_empty();
        let lessened = self.lacking(&wanted);
        let extent = if stopped {
            Extent::None
        } else if lessened.is_empty() {
            Extent::Whole
        } else {
            without_wanted
        };
        missing.extend(lessened);
        Capability { extent, missing }
    }

    pub(crate) fn suffice_for(&self, kind: Kind) -> Result<Option<Failure>, Failure> {
        let Capability { extent, missing } = self.of(kind);
        let lacking = missing
            .first()
            .map(|tool| Failure::MissingTool { kind, tool: *tool });
        match (extent, lacking) {
            (Extent::None, Some(why)) => Err(why),
            (_, lacking) => Ok(lacking),
        }
    }

    pub(crate) fn suffice_to_look(&self, kind: Kind) -> Result<Option<Failure>, Failure> {
        self.suffice_for(kind)?;
        match self.lacking(&[FFMPEG]).pop() {
            Some(tool) => Err(Failure::MissingTool { kind, tool }),
            None => Ok(None),
        }
    }

    pub(crate) fn decodes(&self) -> bool {
        self.lacking(&[FFMPEG]).is_empty()
    }

    pub(crate) fn node(&self) -> ReadOnly {
        ReadOnly {
            from: self
                .platform
                .find_program(NODE_PROGRAM)
                .unwrap_or_else(|| NODE_PROGRAM.into()),
            to: NODE_INSIDE.into(),
        }
    }

    #[must_use]
    pub fn yt_dlp(&self) -> Versions<'_> {
        let pin = self.pins.iter().find(|held| held.name == YT_DLP.name);
        Versions::new(self.platform, pin.unwrap_or(&YT_DLP))
    }

    #[must_use]
    pub fn chrome(&self) -> Option<PathBuf> {
        CHROME
            .iter()
            .find_map(|program| self.platform.find_program(program))
    }

    #[must_use]
    pub fn pdftotext_missing(&self) -> Option<Tool> {
        self.lacking(&[PDFTOTEXT]).pop()
    }

    #[must_use]
    pub fn servers(&self) -> &Path {
        &self.servers
    }

    #[must_use]
    pub fn package_versions(&self) -> BTreeMap<&'static str, Line> {
        PACKAGES
            .into_iter()
            .filter_map(|need| {
                let Need::Package { place, .. } = need else {
                    return None;
                };
                let package = fs::read(self.package(place)).ok()?;
                let package: Value = serde_json::from_slice(&package).ok()?;
                let version = package.get("version")?.as_str().and_then(Line::read)?;
                Some((place.rsplit('/').next()?, version))
            })
            .collect()
    }

    fn package(&self, place: &str) -> PathBuf {
        self.servers
            .join("node_modules")
            .join(place)
            .join("package.json")
    }

    fn sandbox(&self) -> Vec<Tool> {
        let missing = self.lacking(&[
            Need::OnPath {
                name: "bubblewrap",
                programs: &[BUBBLEWRAP],
            },
            Need::OnPath {
                name: "bash",
                programs: &[BASH],
            },
        ]);
        if missing.is_empty() && self.runner.ready().is_err() {
            return vec![Tool {
                name: "a sandbox that starts",
                installable: false,
            }];
        }
        missing
    }

    fn lacking(&self, needs: &[Need]) -> Vec<Tool> {
        needs
            .iter()
            .filter(|need| !self.has(**need))
            .map(|need| need.tool())
            .collect()
    }

    fn has(&self, need: Need) -> bool {
        match need {
            Need::OnPath { programs, .. } => programs
                .iter()
                .any(|program| self.platform.find_program(program).is_some()),
            Need::System(program) => {
                paths::find_program(Some(self.system.as_os_str()), program).is_some()
            }
            Need::Pinned(pin) if pin.name == YT_DLP.name => self.yt_dlp().in_use().is_some(),
            Need::Pinned(pin) => self
                .pins
                .iter()
                .find(|held| held.name == pin.name)
                .is_some_and(|held| held.is_installed(&install::tools(self.platform))),
            Need::Package { place, .. } => self.package(place).is_file(),
        }
    }
}

fn needs(kind: Kind) -> (Vec<Need>, Vec<Need>, Extent) {
    let curl = Need::System("curl");
    let page = [&[curl, NODE], PACKAGES.as_slice()].concat();
    match kind {
        Kind::Reel => (
            vec![Need::Pinned(YT_DLP)],
            SPEECH.to_vec(),
            Extent::CaptionAlone,
        ),
        Kind::Video => (
            vec![Need::Pinned(YT_DLP), NODE],
            SPEECH.to_vec(),
            Extent::Whole,
        ),
        Kind::Paper => ([page, vec![PDFTOTEXT]].concat(), Vec::new(), Extent::Whole),
        Kind::Repository => (vec![curl], Vec::new(), Extent::Whole),
        Kind::Web => (
            page,
            vec![Need::OnPath {
                name: "Chrome",
                programs: &CHROME,
            }],
            Extent::Whole,
        ),
    }
}
