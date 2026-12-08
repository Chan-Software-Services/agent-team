use team_api::client::Client;
use team_api::wire::{ConversationArchiveRequest, ConversationKind, ConversationOpenRequest};
use team_model::error::Error;
use team_platform::Platform;

pub struct Asked {
    pub task: Option<String>,
    pub name: String,
    pub interview: bool,
    pub topic: bool,
    pub assistant: bool,
    pub from: Option<String>,
}

pub fn open(platform: &dyn Platform, asked: Asked) -> Result<String, Error> {
    let kind = if asked.assistant {
        ConversationKind::Assistant
    } else if asked.interview {
        ConversationKind::Interview
    } else if asked.topic {
        ConversationKind::Topic
    } else {
        ConversationKind::Task
    };
    let client = Client::connect(&platform.runtime_dir(), &platform.team_home()?)?;
    let answer = client.conversation_open(&ConversationOpenRequest {
        kind,
        task: asked.task,
        name: asked.name,
        from: asked.from,
    })?;
    Ok(format!("{}\n", answer.conversation))
}

pub fn archive(platform: &dyn Platform, conversation: String) -> Result<String, Error> {
    let client = Client::connect(&platform.runtime_dir(), &platform.team_home()?)?;
    let answer = client.conversation_archive(&ConversationArchiveRequest {
        conversation: conversation.clone(),
    })?;
    Ok(if answer.already {
        format!("{conversation} was archived already\n")
    } else {
        format!("archived {conversation}\n")
    })
}
