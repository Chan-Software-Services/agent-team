use team_model::error::Error;
use team_platform::Platform;

#[allow(dead_code, reason = "teamd serve calls it from ticket 04")]
pub fn start(_platform: &dyn Platform) -> Result<(), Error> {
    Ok(())
}
