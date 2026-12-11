use team_model::error::{Error, Reason};

pub fn read() -> Result<Vec<String>, Error> {
    Err(Error::bug(Reason::NotBuiltYet(
        "team_core's bodies".to_owned(),
    )))
}
