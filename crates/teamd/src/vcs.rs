use team_model::error::{Error, Reason};

use crate::Streams;

pub fn pr(_url: &str, _streams: &mut Streams<'_>) -> Result<(), Error> {
    Err(Error::bug(Reason::NotBuiltYet("teamd vcs pr".to_owned())))
}
