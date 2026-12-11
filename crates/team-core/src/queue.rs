use team_model::error::{Error, Reason};

pub fn ranked() -> Result<Vec<String>, Error> {
    Err(Error::bug(Reason::NotBuiltYet(
        "team_core's queue".to_owned(),
    )))
}
