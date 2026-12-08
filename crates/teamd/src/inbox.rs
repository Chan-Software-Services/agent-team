use std::sync::Arc;

use team_api::wire::{AdoptInboxAnswer, InboxAnswer};
use team_model::authority::Verb;
use team_model::error::Error;

use crate::api::{Shared, not_built};

pub async fn list(_shared: Arc<Shared>) -> Result<InboxAnswer, Error> {
    Err(not_built(Verb::ListInbox))
}

pub async fn adopt(_shared: Arc<Shared>) -> Result<AdoptInboxAnswer, Error> {
    Err(not_built(Verb::AdoptInbox))
}
