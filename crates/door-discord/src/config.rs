use std::fmt;
use std::fs;
use std::path::{Path, PathBuf};

use serde_json::Value;
use team_api::door::DoorChannel;

pub const ENV_FILE: &str = ".env";
pub const ACCESS_FILE: &str = "access.json";
pub const TOKEN_LINE: &str = "DISCORD_BOT_TOKEN=";

#[derive(Clone, PartialEq, Eq)]
pub struct Secret(String);

impl Secret {
    #[must_use]
    pub fn new(text: String) -> Secret {
        Secret(text)
    }

    #[must_use]
    pub fn reveal(&self) -> &str {
        &self.0
    }
}

impl fmt::Debug for Secret {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str("Secret(..)")
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Channels {
    coordinator: Option<String>,
    interview: Option<String>,
    topic: Option<String>,
    assistant: Option<String>,
}

impl Channels {
    pub fn load(
        file: &Path,
        overrides: &dyn Fn(&str) -> Option<String>,
    ) -> Result<Channels, String> {
        let text = fs::read_to_string(file).map_err(|cause| {
            format!("cannot read the channels from {}: {cause}", file.display())
        })?;
        let mut channels = Channels::parse(&text);
        for channel in DoorChannel::ALL {
            let name = format!("TEAM_{}_CHANNEL", channel.name().to_ascii_uppercase());
            match (overrides(&name), channel) {
                (Some(value), DoorChannel::Coordinator) if value.is_empty() => {}
                (Some(value), _) => channels.set(*channel, Some(value).filter(|id| !id.is_empty())),
                (None, _) => {}
            }
        }
        Ok(channels)
    }

    #[must_use]
    pub fn parse(text: &str) -> Channels {
        let mut channels = Channels {
            coordinator: None,
            interview: None,
            topic: None,
            assistant: None,
        };
        for line in text.lines() {
            let Some((name, id)) = line.split_once('=') else {
                continue;
            };
            if id.is_empty() || !id.bytes().all(|byte| byte.is_ascii_digit()) {
                continue;
            }
            if let Some(channel) = DoorChannel::ALL
                .iter()
                .find(|channel| channel.name() == name)
            {
                channels.set(*channel, Some(id.to_owned()));
            }
        }
        channels
    }

    fn set(&mut self, channel: DoorChannel, id: Option<String>) {
        match channel {
            DoorChannel::Coordinator => self.coordinator = id,
            DoorChannel::Interview => self.interview = id,
            DoorChannel::Topic => self.topic = id,
            DoorChannel::Assistant => self.assistant = id,
        }
    }

    #[must_use]
    pub fn id(&self, channel: DoorChannel) -> Option<&str> {
        match channel {
            DoorChannel::Coordinator => self.coordinator.as_deref(),
            DoorChannel::Interview => self.interview.as_deref(),
            DoorChannel::Topic => self.topic.as_deref(),
            DoorChannel::Assistant => self.assistant.as_deref(),
        }
    }

    #[must_use]
    pub fn named(&self, id: &str) -> Option<DoorChannel> {
        [
            DoorChannel::Coordinator,
            DoorChannel::Assistant,
            DoorChannel::Interview,
            DoorChannel::Topic,
        ]
        .into_iter()
        .find(|channel| self.id(*channel) == Some(id))
    }
}

#[derive(Debug, Clone)]
pub struct Discord {
    dir: PathBuf,
}

impl Discord {
    #[must_use]
    pub fn new(dir: PathBuf) -> Discord {
        Discord { dir }
    }

    #[must_use]
    pub fn under_home(home: &Path) -> Discord {
        Discord::new(home.join(".claude").join("channels").join("discord"))
    }

    pub fn bot_token(&self) -> Result<Secret, String> {
        let missing = || "no DISCORD_BOT_TOKEN in ~/.claude/channels/discord/.env".to_owned();
        let text = fs::read_to_string(self.dir.join(ENV_FILE)).map_err(|_| missing())?;
        text.lines()
            .filter_map(|line| line.strip_prefix(TOKEN_LINE))
            .map(str::trim_end)
            .find(|token| !token.is_empty())
            .map(|token| Secret::new(token.to_owned()))
            .ok_or_else(missing)
    }

    pub fn owners(&self) -> Result<Vec<String>, String> {
        let unreadable =
            || "cannot read allowFrom from ~/.claude/channels/discord/access.json".to_owned();
        let text = fs::read_to_string(self.dir.join(ACCESS_FILE)).map_err(|_| unreadable())?;
        let access: Value = serde_json::from_str(&text).map_err(|_| unreadable())?;
        let Some(Value::Array(ids)) = access.get("allowFrom") else {
            return Err(unreadable());
        };
        Ok(ids
            .iter()
            .filter_map(|id| match id {
                Value::String(id) => Some(id.clone()),
                Value::Number(id) => Some(id.to_string()),
                Value::Null | Value::Bool(_) | Value::Array(_) | Value::Object(_) => None,
            })
            .filter(|id| !id.is_empty() && id.bytes().all(|byte| byte.is_ascii_digit()))
            .collect())
    }
}

pub fn door_token(path: &Path) -> Result<Secret, String> {
    let text = fs::read_to_string(path).map_err(|cause| {
        format!(
            "cannot read the door's token at {}: {cause}; teamd door token --door discord writes it",
            path.display()
        )
    })?;
    let token = text.trim();
    if token.is_empty() {
        return Err(format!("the door's token at {} is empty", path.display()));
    }
    Ok(Secret::new(token.to_owned()))
}
