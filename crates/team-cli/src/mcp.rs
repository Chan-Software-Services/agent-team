use team_model::error::{Error, Reason};

pub fn run() -> Result<(), Error> {
    Err(Error::bug(Reason::NotBuiltYet("team mcp".to_owned())))
}
