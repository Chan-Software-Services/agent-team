use std::path::Path;

use team_model::error::Error;
use team_platform::Environment;
use team_platform::contract::Subject;
use team_platform::fake::FakePlatform;

struct Fake;

impl Subject for Fake {
    type Platform = FakePlatform;

    fn platform(root: &Path, environment: Environment) -> Result<FakePlatform, Error> {
        FakePlatform::with_environment(root, environment)
    }
}

team_platform::contract_suite!(Fake);
