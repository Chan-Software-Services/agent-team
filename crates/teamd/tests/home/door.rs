use std::fs;
use std::path::Path;
use std::time::Duration;

use serde_json::{Value, json};
use team_api::client::{Client, Events};
use team_api::wire::{DoorJob, DoorJobResult, StreamFrame};
use team_model::ids::DoorKind;
use team_platform::Platform;
use teamd::doors::token_path;

const FRAME_WAIT: Duration = Duration::from_secs(60);

pub fn door(platform: &dyn Platform, runtime: &Path, home: &Path) -> (Client, Events) {
    let token =
        fs::read_to_string(token_path(platform, DoorKind::Discord)).expect("the door's token");
    let door = Client::connect_as_door(runtime, home, token.trim()).expect("the door");
    let events = door.events(None).expect("the door's stream");
    (door, events)
}

pub fn door_job(door: &Client, events: &mut Events) -> DoorJob {
    door_job_within(door, events, FRAME_WAIT)
}

pub fn door_job_within(door: &Client, events: &mut Events, wait: Duration) -> DoorJob {
    loop {
        match door.next_frame(events, wait).expect("a frame") {
            Some(StreamFrame::Job { data }) => return data,
            Some(StreamFrame::Ledger { .. }) => {}
            None => panic!("the door's stream ended"),
        }
    }
}

pub fn answer(result: &Value) -> DoorJobResult {
    serde_json::from_value(result.clone()).expect("a door's result")
}

pub fn posted(id: &str) -> Value {
    json!({"messages": [{"door": "discord", "id": id}]})
}
