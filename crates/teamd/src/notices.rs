use team_model::authority::Verb;
use team_model::error::Error;

use crate::api::{Reply, Shared, not_built};

pub fn judge(_shared: &Shared) -> Result<Reply, Error> {
    Err(not_built(Verb::NoticeJudge))
}

pub fn list(_shared: &Shared) -> Result<Reply, Error> {
    Err(not_built(Verb::NoticeList))
}
