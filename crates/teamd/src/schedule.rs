use team_model::error::Error;
use team_platform::Platform;

pub fn start(_platform: &dyn Platform) -> Result<(), Error> {
    Ok(())
}
