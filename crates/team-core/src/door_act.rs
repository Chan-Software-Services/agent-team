use team_model::effect::EffectKey;

pub const OPEN: &str = "conversation-open";
pub const ARCHIVE: &str = "conversation-archive";
pub const RETRACT: &str = "attachment-retract";

pub const OPEN_INTERRUPTED: &str =
    "interrupted at teamd's start: a thread may have been opened that no line names";
pub const ARCHIVE_INTERRUPTED: &str =
    "interrupted at teamd's start: the conversation may have been archived";
pub const RETRACT_INTERRUPTED: &str =
    "interrupted at teamd's start: the message may have been retracted";

#[must_use]
pub fn task_opening(parent: &str, task: &str, kind: &str) -> EffectKey {
    key(OPEN, parent, format!("open-{task}-{kind}"))
}

#[must_use]
pub fn assistant_opening(parent: &str, hex: &str) -> EffectKey {
    key(OPEN, parent, format!("open-assistant-{hex}"))
}

#[must_use]
pub fn archiving(conversation: &str, hex: &str) -> EffectKey {
    key(ARCHIVE, conversation, format!("archive-{hex}"))
}

#[must_use]
pub fn retracting(conversation: &str, message: &str) -> EffectKey {
    key(RETRACT, conversation, format!("retract-{message}"))
}

fn key(effect: &str, target: &str, key: String) -> EffectKey {
    EffectKey {
        effect: effect.to_owned(),
        target: target.to_owned(),
        key,
    }
}
