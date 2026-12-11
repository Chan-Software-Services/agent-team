use team_model::authority::Verb;
use team_model::error::Error;

use crate::api::{Reply, Shared, not_built};

pub fn record(_shared: &Shared) -> Result<Reply, Error> {
    Err(not_built(Verb::FindingsRecord))
}

pub fn triage(_shared: &Shared) -> Result<Reply, Error> {
    Err(not_built(Verb::FindingsTriage))
}

pub fn list(_shared: &Shared) -> Result<Reply, Error> {
    Err(not_built(Verb::FindingsList))
}
