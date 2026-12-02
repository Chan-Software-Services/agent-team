use team_model::error::{Error, Reason};

pub fn show() -> Result<(), Error> {
    Err(Error::bug(Reason::NotBuiltYet(
        "team report show".to_owned(),
    )))
}
