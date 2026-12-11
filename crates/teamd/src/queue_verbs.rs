use team_model::authority::Verb;
use team_model::error::Error;

use crate::api::{Reply, Shared, not_built};

pub fn propose(_shared: &Shared) -> Result<Reply, Error> {
    Err(not_built(Verb::QueuePropose))
}

pub fn amend(_shared: &Shared) -> Result<Reply, Error> {
    Err(not_built(Verb::QueueAmend))
}

pub fn approve(_shared: &Shared) -> Result<Reply, Error> {
    Err(not_built(Verb::QueueApprove))
}

pub fn drop(_shared: &Shared) -> Result<Reply, Error> {
    Err(not_built(Verb::QueueDrop))
}

pub fn take(_shared: &Shared) -> Result<Reply, Error> {
    Err(not_built(Verb::QueueTake))
}

pub fn set(_shared: &Shared) -> Result<Reply, Error> {
    Err(not_built(Verb::QueueSet))
}

pub fn tidy(_shared: &Shared) -> Result<Reply, Error> {
    Err(not_built(Verb::QueueTidy))
}

pub fn import(_shared: &Shared) -> Result<Reply, Error> {
    Err(not_built(Verb::QueueImport))
}
