use std::fmt;
use std::path::{Path, PathBuf};

use team_model::decider;
use team_platform::Platform;

#[derive(Debug)]
pub enum Unread {
    Missing {
        file: PathBuf,
    },
    Failed {
        file: PathBuf,
        why: Box<team_model::error::Error>,
    },
}

impl fmt::Display for Unread {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Unread::Missing { file } => {
                write!(formatter, "cannot read {}: no such file", file.display())
            }
            Unread::Failed { file, why } => {
                write!(formatter, "cannot read {}: {why}", file.display())
            }
        }
    }
}

impl std::error::Error for Unread {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Unread::Missing { .. } => None,
            Unread::Failed { why, .. } => Some(why.as_ref()),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Marks {
    pub classifier: String,
    pub consultant: String,
}

impl Marks {
    #[must_use]
    pub fn fingerprint(&self) -> String {
        decider::fingerprint(&self.classifier, &self.consultant, decider::SOURCE)
    }
}

pub fn marks(platform: &dyn Platform, home: &Path, code: &Path) -> Result<Marks, Unread> {
    let mark = |agent: &str| {
        let file = home
            .join(decider::INSTALLED_AGENTS)
            .join(format!("{agent}.md"));
        match platform.read(&file) {
            Ok(Some(bytes)) => Ok(decider::installed_mark(
                &String::from_utf8_lossy(&bytes),
                &code.to_string_lossy(),
            )),
            Ok(None) => Err(Unread::Missing { file }),
            Err(why) => Err(Unread::Failed {
                file,
                why: Box::new(why),
            }),
        }
    };
    Ok(Marks {
        classifier: mark(decider::CLASSIFIER)?,
        consultant: mark(decider::CONSULTANT)?,
    })
}
