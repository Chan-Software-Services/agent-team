use team_model::effect::{EffectKey, EffectKind};

pub const OPEN_INTERRUPTED: &str =
    "interrupted at teamd's start: a thread may have been opened that no line names";
pub const ARCHIVE_INTERRUPTED: &str =
    "interrupted at teamd's start: the conversation may have been archived";
pub const RETRACT_INTERRUPTED: &str =
    "interrupted at teamd's start: the message may have been retracted";

#[must_use]
pub fn task_opening(parent: &str, task: &str, kind: &str) -> EffectKey {
    key(
        EffectKind::ConversationOpen,
        parent,
        format!("open-{task}-{kind}"),
    )
}

#[must_use]
pub fn assistant_opening(parent: &str, hex: &str) -> EffectKey {
    key(
        EffectKind::ConversationOpen,
        parent,
        format!("open-assistant-{hex}"),
    )
}

#[must_use]
pub fn archiving(conversation: &str, hex: &str) -> EffectKey {
    key(
        EffectKind::ConversationArchive,
        conversation,
        format!("archive-{hex}"),
    )
}

#[must_use]
pub fn retracting(conversation: &str, message: &str) -> EffectKey {
    key(
        EffectKind::AttachmentRetract,
        conversation,
        format!("retract-{message}"),
    )
}

fn key(effect: EffectKind, target: &str, key: String) -> EffectKey {
    EffectKey {
        effect: effect.into(),
        target: target.to_owned(),
        key,
    }
}
