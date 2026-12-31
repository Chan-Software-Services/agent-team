use std::sync::Arc;

use team_core::lease::Ports;
use team_harness::fake::FakeHarness;
use team_platform::fake::FakePlatform;
use team_vcs::fake::{FakeVcs, ScriptedGithub};
use team_vcs::types::{Login, LoginKind, RateLimit};
use teamd::api::SharedClock;
use teamd::lease::{LeasePorts, PortsFactory};

struct Fakes {
    platform: Arc<FakePlatform>,
    vcs: Arc<FakeVcs>,
    clock: SharedClock,
    harness: Arc<FakeHarness>,
}

impl LeasePorts for Fakes {
    fn ports(&self) -> Ports<'_> {
        Ports {
            platform: self.platform.as_ref(),
            vcs: self.vcs.as_ref(),
            clock: self.clock.as_ref(),
            harness: self.harness.as_ref(),
        }
    }
}

pub fn lease_ports(
    platform: &Arc<FakePlatform>,
    vcs: &Arc<FakeVcs>,
    clock: SharedClock,
) -> PortsFactory {
    let platform = Arc::clone(platform);
    let vcs = Arc::clone(vcs);
    let harness = Arc::new(FakeHarness::with_sessions(Vec::new()));
    Arc::new(move || {
        Ok(Box::new(Fakes {
            platform: Arc::clone(&platform),
            vcs: Arc::clone(&vcs),
            clock: Arc::clone(&clock),
            harness: Arc::clone(&harness),
        }) as Box<dyn LeasePorts>)
    })
}

pub fn github() -> ScriptedGithub {
    ScriptedGithub {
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
            name: "worker".to_owned(),
            kind: LoginKind::Worker,
        },
    }
}
