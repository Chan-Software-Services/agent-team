use std::collections::{BTreeSet, HashMap};

use team_model::event::{AttachmentPostedConversationKind, Event, EventKind};
use team_model::ids::DoorRef;

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct TaskConversations {
    pub conversation: Option<DoorRef>,
    pub interview: Option<DoorRef>,
    images: HashMap<String, DoorRef>,
    gone: BTreeSet<String>,
}

impl TaskConversations {
    #[must_use]
    pub fn interview_image(&self, message: &str) -> Option<&DoorRef> {
        self.images.get(message)
    }

    #[must_use]
    pub fn retracted(&self, message: &str) -> bool {
        self.gone.contains(message)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Conversations {
    tasks: HashMap<String, TaskConversations>,
}

impl Conversations {
    #[must_use]
    pub fn new() -> Conversations {
        Conversations::default()
    }

    #[must_use]
    pub fn of(&self, task: &str) -> Option<&TaskConversations> {
        self.tasks.get(task)
    }

    pub fn apply(&mut self, event: &Event) {
        let task = || event.task.as_str().to_owned();
        if let EventKind::Conversation(opened) = &event.kind {
            self.tasks.entry(task()).or_default().conversation = Some(opened.conversation.clone());
        } else if let EventKind::InterviewConversation(opened) = &event.kind {
            self.tasks.entry(task()).or_default().interview = Some(opened.conversation.clone());
        } else if let EventKind::AttachmentPosted(posted) = &event.kind
            && posted.conversation_kind == AttachmentPostedConversationKind::Interview
        {
            self.tasks
                .entry(task())
                .or_default()
                .images
                .insert(posted.message.id().to_owned(), posted.conversation.clone());
        } else if let EventKind::AttachmentRetracted(retracted) = &event.kind {
            self.tasks
                .entry(task())
                .or_default()
                .gone
                .insert(retracted.message.id().to_owned());
        }
    }
}
