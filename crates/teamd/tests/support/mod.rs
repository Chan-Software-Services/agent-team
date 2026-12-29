#![allow(
    dead_code,
    unused_imports,
    reason = "each test file uses its own part of this module"
)]

#[path = "../home/mod.rs"]
mod home;

use std::fs;
use std::ops::Deref;
use std::path::PathBuf;
use std::sync::Arc;

use team_core::ledger::ledger_path;
use team_platform::Platform;
use team_platform::fake::FakePlatform;
use team_platform::socket::Peer;
use teamd::service::Parts;
use tempfile::TempDir;

pub use home::{Engine, Gate, LISTEN_WAIT, Log, NOW, UID, no_lease, only, parts, unserved};

pub struct Layout {
    pub root: TempDir,
    pub platform: Arc<FakePlatform>,
    pub home: PathBuf,
    pub code: PathBuf,
}

impl Layout {
    pub fn new(peer_pid: Option<u32>) -> Layout {
        let root = TempDir::new().expect("a temporary directory");
        let platform = Arc::new(FakePlatform::new(root.path()).expect("the fake platform"));
        platform.set_peer(Some(Peer {
            uid: UID,
            gid: UID,
            pid: peer_pid,
        }));
        fs::create_dir_all(platform.runtime_dir()).expect("the runtime directory");
        let home = root.path().join("records");
        let code = root.path().join("code");
        fs::create_dir_all(&home).expect("the team home");
        fs::create_dir_all(code.join("bin")).expect("the code checkout");
        Layout {
            root,
            platform,
            home,
            code,
        }
    }

    pub fn ledger(self, text: &str) -> Layout {
        fs::write(ledger_path(&self.home), text).expect("the ledger");
        self
    }

    pub fn parts(&self) -> Parts {
        parts(&self.platform, self.home.clone(), self.code.clone())
    }

    pub fn serve(self, parts: Parts) -> Served {
        Served {
            engine: Engine::start(Arc::clone(&self.platform), parts),
            layout: self,
        }
    }
}

pub struct Served {
    engine: Engine,
    pub layout: Layout,
}

impl Deref for Served {
    type Target = Engine;

    fn deref(&self) -> &Engine {
        &self.engine
    }
}
