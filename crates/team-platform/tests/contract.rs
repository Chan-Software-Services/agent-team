use std::path::Path;

use team_model::error::Error;
use team_platform::Environment;
use team_platform::contract::Subject;
use team_platform::fake::FakePlatform;

struct Fake;

impl Subject for Fake {
    type Platform = FakePlatform;
    const RUNS_PROGRAMS: bool = false;

    fn platform(root: &Path, environment: Environment) -> Result<FakePlatform, Error> {
        FakePlatform::with_environment(root, environment)
    }

    fn service_platform(root: &Path) -> Result<FakePlatform, String> {
        FakePlatform::new(root).map_err(|error| error.to_string())
    }
}

team_platform::contract_suite!(Fake);

#[test]
fn a_short_child_that_ends_late_is_not_read_as_held() {
    team_platform::contract::a_short_child_that_ends_late_is_not_read_as_held::<Fake>();
}
