use team_model::error::{Error, Reason};

pub fn api_schema() -> Result<String, Error> {
    Err(Error::bug(Reason::NotBuiltYet(
        "generate api-schema".to_owned(),
    )))
}
