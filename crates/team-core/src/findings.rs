use team_model::error::{Error, Reason};

pub fn due() -> Result<Vec<String>, Error> {
    Err(Error::bug(Reason::NotBuiltYet(
        "team_core's findings".to_owned(),
    )))
}
