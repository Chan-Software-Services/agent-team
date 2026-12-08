use std::io::Write;

use team_api::client::Client;
use team_model::error::Error;
use team_platform::Platform;

use crate::not_built;

pub enum Shape {
    Written,
    Lines,
    Json,
    Item(u32),
    Adopt,
}

pub fn run(
    platform: &dyn Platform,
    _shape: Shape,
    _stderr: &mut dyn Write,
) -> Result<String, Error> {
    let _client = Client::connect(&platform.runtime_dir(), &platform.team_home()?)?;
    Err(not_built("team inbox"))
}
