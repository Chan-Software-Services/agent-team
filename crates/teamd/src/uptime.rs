use team_model::error::{Error, Reason};

use crate::api::Shared;

pub fn check(_shared: &Shared) -> Result<Vec<String>, Error> {
    Err(Error::bug(Reason::NotBuiltYet(
        "teamd's uptime checks".to_owned(),
    )))
}
