use std::fs;
use std::os::unix::fs::MetadataExt;
use std::path::PathBuf;
use std::time::{Duration, SystemTime};

pub const DEFAULT_INTERVAL: Duration = Duration::from_secs(1);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct State {
    inode: u64,
    length: u64,
    modified: Option<SystemTime>,
}

fn state(path: &PathBuf) -> Option<State> {
    fs::metadata(path).ok().map(|metadata| State {
        inode: metadata.ino(),
        length: metadata.len(),
        modified: metadata.modified().ok(),
    })
}

#[derive(Debug)]
pub struct Watch {
    paths: Vec<PathBuf>,
    interval: Duration,
    last: Vec<Option<State>>,
}

impl Watch {
    #[must_use]
    pub fn new(paths: Vec<PathBuf>, interval: Duration) -> Self {
        let last = paths.iter().map(state).collect();
        Self {
            paths,
            interval,
            last,
        }
    }

    #[must_use]
    pub fn paths(&self) -> &[PathBuf] {
        &self.paths
    }

    #[must_use]
    pub fn interval(&self) -> Duration {
        self.interval
    }

    pub fn changes(&mut self) -> Vec<PathBuf> {
        let mut changed = Vec::new();
        for (path, last) in self.paths.iter().zip(self.last.iter_mut()) {
            let now = state(path);
            if now != *last {
                *last = now;
                changed.push(path.clone());
            }
        }
        changed
    }

    pub async fn next(&mut self) -> Vec<PathBuf> {
        loop {
            tokio::time::sleep(self.interval).await;
            let changed = self.changes();
            if !changed.is_empty() {
                return changed;
            }
        }
    }
}
