use team_core::held::Held;
use team_core::ledger::ledger_path;
use team_core::reports::Context;
use team_platform::fake::FakePlatform;
use team_vcs::fake::{FakeVcs, ScriptedGithub};
use team_vcs::types::{Login, LoginKind, RateLimit};

pub fn with_context<R>(then: impl FnOnce(&Context<'_>) -> R) -> R {
    let root = tempfile::tempdir().expect("a temporary root");
    let platform = FakePlatform::new(root.path()).expect("a fake platform inside the root");
    let vcs = FakeVcs::new(ScriptedGithub {
        capabilities: Default::default(),
        prs: Vec::new(),
        reachable: true,
        rate_limit: RateLimit {
            limit: 5000,
            remaining: 5000,
            used: 0,
            reset: 0,
        },
        login: Login {
            name: "some-worker".to_owned(),
            kind: LoginKind::Worker,
        },
    });
    let home = root.path().join("team-home");
    let code = root.path().join("code");
    let held = Held::new(ledger_path(&home));
    then(&Context {
        platform: &platform,
        held: &held,
        home: &home,
        code: &code,
        vcs: &vcs,
    })
}
