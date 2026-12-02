use std::path::Path;

use team_vcs::contract::Subject;
use team_vcs::fake::{FakeVcs, ScriptedGithub};

struct Fake;

impl Subject for Fake {
    type Vcs = FakeVcs;

    fn vcs(_root: &Path, github: &ScriptedGithub) -> FakeVcs {
        FakeVcs::new(github.clone())
    }
}

team_vcs::contract_suite!(Fake);
