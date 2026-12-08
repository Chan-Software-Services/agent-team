use team_model::error::{Error, Reason};

pub fn plan() -> Result<Vec<String>, Error> {
    Err(Error::bug(Reason::NotBuiltYet(
        "team_core's notices".to_owned(),
    )))
}
