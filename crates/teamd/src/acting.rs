use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

use team_model::error::{Error, Reason};
use tokio::sync::watch;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct StopBounds {
    pub drain: Duration,
    pub loops: Duration,
    pub writer: Duration,
    pub lease_watch: Duration,
    pub connections: Duration,
    pub runtime: Duration,
}

impl StopBounds {
    #[must_use]
    pub const fn total(&self) -> Duration {
        self.drain
            .saturating_add(self.loops)
            .saturating_add(self.writer)
            .saturating_add(self.lease_watch)
            .saturating_add(self.connections)
            .saturating_add(self.runtime)
    }
}

pub const STOP: StopBounds = StopBounds {
    drain: Duration::from_secs(240),
    loops: Duration::from_secs(30),
    writer: Duration::from_secs(35),
    lease_watch: Duration::from_secs(5),
    connections: Duration::from_secs(5),
    runtime: Duration::from_secs(5),
};

#[derive(Debug, Clone, Copy, Default)]
struct Count {
    held: usize,
    draining: bool,
    cut: bool,
}

#[derive(Debug, Clone)]
pub struct Acting {
    count: Arc<watch::Sender<Count>>,
    home: PathBuf,
}

#[derive(Debug)]
#[must_use = "an effect is counted only while its token is held"]
pub struct Token {
    count: Arc<watch::Sender<Count>>,
}

impl Acting {
    #[must_use]
    pub fn new(home: PathBuf) -> Acting {
        Acting {
            count: Arc::new(watch::Sender::new(Count::default())),
            home,
        }
    }

    pub fn begin(&self) -> Result<Token, Error> {
        let given = self.count.send_if_modified(|count| {
            if count.draining {
                return false;
            }
            count.held += 1;
            true
        });
        if given {
            Ok(Token {
                count: Arc::clone(&self.count),
            })
        } else {
            Err(Error::unavailable(Reason::TeamdNotRunning(
                self.home.clone(),
            )))
        }
    }

    pub async fn drain(&self) {
        self.count.send_modify(|count| count.draining = true);
        let mut count = self.count.subscribe();
        let _drained = count.wait_for(|count| count.held == 0).await;
    }

    pub fn cut(&self) {
        self.count.send_modify(|count| {
            count.draining = true;
            count.cut = true;
        });
    }

    pub async fn cut_off(&self) {
        let mut count = self.count.subscribe();
        let _cut = count.wait_for(|count| count.cut).await;
    }

    #[must_use]
    pub fn held(&self) -> usize {
        self.count.borrow().held
    }
}

impl Drop for Token {
    fn drop(&mut self) {
        self.count
            .send_modify(|count| count.held = count.held.saturating_sub(1));
    }
}
