use team_model::authority::Verb;
use team_model::error::Error;

use crate::api::{Reply, Shared, not_built};

pub fn add(_shared: &Shared) -> Result<Reply, Error> {
    Err(not_built(Verb::OweAdd))
}

pub fn done(_shared: &Shared) -> Result<Reply, Error> {
    Err(not_built(Verb::OweDone))
}

pub fn renew(_shared: &Shared) -> Result<Reply, Error> {
    Err(not_built(Verb::OweRenew))
}
