use team_model::error::{Error, Reason};

pub fn split() -> Result<Vec<String>, Error> {
    Err(Error::bug(Reason::NotBuiltYet(
        "team_core's memory".to_owned(),
    )))
}
