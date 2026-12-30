use std::collections::BTreeSet;
use std::future::Future;
use std::sync::{Mutex, PoisonError};

use tokio::task::{AbortHandle, JoinHandle};

use crate::acting::StopBounds;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Background {
    CoordinatorNotices,
    LeaseWatch,
    Inbox,
    MergeList,
    Queue,
    StagedMemories,
    PreferencesRecord,
    WordRechecks,
    OwnNotices,
    LateNotices,
    BeatNotices,
    Uptime,
    DayRoll,
    Findings,
    Proposals,
    HeldProof,
    Settings,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Stop {
    Awaited { turn: u8, named: &'static str },
    CutAtOnce,
    Left,
    AfterTheWriter,
}

impl Background {
    const fn stop(self) -> Stop {
        match self {
            Background::WordRechecks => Stop::Awaited {
                turn: 1,
                named: "the re-check of Daniel's words",
            },
            Background::Inbox => Stop::Awaited {
                turn: 2,
                named: "the inbox's keeping",
            },
            Background::MergeList => Stop::Awaited {
                turn: 3,
                named: "the merge list's keeping",
            },
            Background::Queue => Stop::Awaited {
                turn: 4,
                named: "the queue's keeping",
            },
            Background::StagedMemories => Stop::Awaited {
                turn: 5,
                named: "the filing of staged memories",
            },
            Background::PreferencesRecord => Stop::Awaited {
                turn: 6,
                named: "the writing of the preferences record",
            },
            Background::CoordinatorNotices => Stop::Awaited {
                turn: 7,
                named: "the notices to the coordinator",
            },
            Background::OwnNotices => Stop::CutAtOnce,
            Background::LateNotices
            | Background::BeatNotices
            | Background::Uptime
            | Background::DayRoll
            | Background::Findings
            | Background::Proposals
            | Background::HeldProof
            | Background::Settings => Stop::Left,
            Background::LeaseWatch => Stop::AfterTheWriter,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Asked {
    AllBut(BTreeSet<Background>),
    Only(BTreeSet<Background>),
}

impl Asked {
    #[must_use]
    pub fn holds(&self, job: Background) -> bool {
        match self {
            Asked::AllBut(left_out) => !left_out.contains(&job),
            Asked::Only(named) => named.contains(&job),
        }
    }
}

#[derive(Debug)]
pub(crate) struct Runner {
    asked: Asked,
    bounds: StopBounds,
    kept: Mutex<Vec<(Stop, JoinHandle<()>)>>,
}

impl Runner {
    pub(crate) fn new(asked: Asked, bounds: StopBounds) -> Runner {
        Runner {
            asked,
            bounds,
            kept: Mutex::default(),
        }
    }

    pub(crate) fn start<Work>(&self, job: Background, work: impl FnOnce() -> Work)
    where
        Work: Future<Output = ()> + Send + 'static,
    {
        if !self.asked.holds(job) {
            return;
        }
        let started = tokio::spawn(work());
        let stop = job.stop();
        match stop {
            Stop::Left => {}
            Stop::Awaited { .. } | Stop::CutAtOnce | Stop::AfterTheWriter => self
                .kept
                .lock()
                .unwrap_or_else(PoisonError::into_inner)
                .push((stop, started)),
        }
    }

    pub(crate) async fn end<Written>(self, writer: impl Future<Output = Written>) -> Written {
        let mut awaited = Vec::new();
        let mut after_the_writer = Vec::new();
        for (stop, job) in self
            .kept
            .into_inner()
            .unwrap_or_else(PoisonError::into_inner)
        {
            match stop {
                Stop::Awaited { turn, named } => awaited.push((turn, named, job)),
                Stop::CutAtOnce => job.abort(),
                Stop::Left => {}
                Stop::AfterTheWriter => after_the_writer.push(job),
            }
        }
        awaited.sort_by_key(|(turn, ..)| *turn);
        end_awaited(awaited, self.bounds).await;
        let written = writer.await;
        for job in after_the_writer {
            end_lease_watch(job, self.bounds).await;
        }
        written
    }
}

async fn end_awaited(jobs: Vec<(u8, &'static str, JoinHandle<()>)>, bounds: StopBounds) {
    let stops: Vec<AbortHandle> = jobs.iter().map(|(.., job)| job.abort_handle()).collect();
    let ended = tokio::time::timeout(bounds.loops, async {
        for (_, named, job) in jobs {
            if let Err(error) = job.await {
                tracing::warn!("{named} ended badly: {error}");
            }
        }
    })
    .await;
    if ended.is_err() {
        tracing::warn!(
            "teamd's loops had not ended {} seconds after it stopped serving, so they are cut",
            bounds.loops.as_secs()
        );
        for stop in stops {
            stop.abort();
        }
    }
}

async fn end_lease_watch(job: JoinHandle<()>, bounds: StopBounds) {
    let stop = job.abort_handle();
    if tokio::time::timeout(bounds.lease_watch, job).await.is_err() {
        stop.abort();
        tracing::warn!(
            "the lease watch was still reading {} seconds after teamd stopped serving",
            bounds.lease_watch.as_secs()
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::acting::STOP;
    use std::future;
    use std::io::{self, Write};
    use std::sync::Arc;
    use std::time::Duration;
    use tokio::sync::Notify;

    const SHORT: Duration = Duration::from_millis(50);
    const HANG: Duration = Duration::from_secs(20);

    const EVERY: [Background; 17] = [
        Background::CoordinatorNotices,
        Background::LeaseWatch,
        Background::Inbox,
        Background::MergeList,
        Background::Queue,
        Background::StagedMemories,
        Background::PreferencesRecord,
        Background::WordRechecks,
        Background::OwnNotices,
        Background::LateNotices,
        Background::BeatNotices,
        Background::Uptime,
        Background::DayRoll,
        Background::Findings,
        Background::Proposals,
        Background::HeldProof,
        Background::Settings,
    ];

    #[derive(Clone, Default)]
    struct Told(Arc<Mutex<Vec<String>>>);

    impl Told {
        fn tell(&self, what: &str) {
            self.0.lock().expect("the list").push(what.to_owned());
        }

        fn all(&self) -> Vec<String> {
            self.0.lock().expect("the list").clone()
        }
    }

    impl Write for Told {
        fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
            self.tell(String::from_utf8_lossy(bytes).trim_end());
            Ok(bytes.len())
        }

        fn flush(&mut self) -> io::Result<()> {
            Ok(())
        }
    }

    struct TellsItsCut(Told);

    impl Drop for TellsItsCut {
        fn drop(&mut self) {
            self.0.tell("cut");
        }
    }

    async fn runs_until_cut(told: Told) {
        let _cut = TellsItsCut(told);
        future::pending().await
    }

    fn run(work: impl Future<Output = ()>) -> Vec<String> {
        let log = Told::default();
        let subscriber = tracing_subscriber::fmt()
            .with_ansi(false)
            .without_time()
            .with_level(false)
            .with_target(false)
            .with_writer({
                let log = log.clone();
                move || log.clone()
            })
            .finish();
        tracing::subscriber::with_default(subscriber, || {
            tokio::runtime::Builder::new_current_thread()
                .enable_time()
                .build()
                .expect("a runtime")
                .block_on(async {
                    tokio::time::timeout(HANG, work)
                        .await
                        .expect("the runner ends");
                });
        });
        log.all()
    }

    fn every_job(bounds: StopBounds) -> Runner {
        Runner::new(Asked::AllBut(BTreeSet::new()), bounds)
    }

    async fn turns() {
        for _ in 0..3 {
            tokio::task::yield_now().await;
        }
    }

    #[test]
    fn each_way_of_asking_holds_the_jobs_it_says() {
        let two = || BTreeSet::from([Background::Inbox, Background::MergeList]);
        for job in EVERY {
            let named = two().contains(&job);
            assert!(Asked::AllBut(BTreeSet::new()).holds(job), "{job:?}");
            assert!(!Asked::Only(BTreeSet::new()).holds(job), "{job:?}");
            assert_eq!(Asked::Only(two()).holds(job), named, "{job:?}");
            assert_eq!(Asked::AllBut(two()).holds(job), !named, "{job:?}");
        }
    }

    #[test]
    fn a_job_not_asked_for_never_runs_and_its_work_is_never_made() {
        let told = Told::default();
        run(async {
            let runner = Runner::new(Asked::Only(BTreeSet::from([Background::Queue])), STOP);
            for job in EVERY {
                runner.start(job, || {
                    told.tell(&format!("{job:?} made"));
                    let told = told.clone();
                    async move { told.tell(&format!("{job:?} ran")) }
                });
            }
            turns().await;
            runner.end(async {}).await;
        });
        assert_eq!(told.all(), ["Queue made", "Queue ran"]);
    }

    #[test]
    fn an_awaited_job_is_awaited_before_the_writer() {
        let told = Told::default();
        let logged = run(async {
            let runner = every_job(STOP);
            let job = told.clone();
            runner.start(Background::Queue, || async move {
                tokio::time::sleep(SHORT).await;
                job.tell("the queue");
            });
            runner.end(async { told.tell("the writer") }).await;
        });
        assert_eq!(told.all(), ["the queue", "the writer"]);
        assert_eq!(logged, Vec::<String>::new());
    }

    #[test]
    fn the_awaited_jobs_are_cut_together_at_the_limit() {
        let told = Told::default();
        let logged = run(async {
            let runner = every_job(StopBounds {
                loops: SHORT,
                ..STOP
            });
            for job in [Background::CoordinatorNotices, Background::Inbox] {
                let told = told.clone();
                runner.start(job, || runs_until_cut(told));
            }
            runner
                .end(async {
                    turns().await;
                    told.tell("the writer");
                })
                .await;
        });
        assert_eq!(told.all(), ["cut", "cut", "the writer"]);
        assert_eq!(
            logged,
            ["teamd's loops had not ended 0 seconds after it stopped serving, so they are cut"]
        );
    }

    #[test]
    fn the_awaited_jobs_end_in_their_turn_under_their_names() {
        let logged = run(async {
            let runner = every_job(STOP);
            for job in EVERY {
                runner.start(job, || async { panic!("a job of the test") });
            }
            turns().await;
            runner.end(async {}).await;
        });
        let named: Vec<&str> = logged
            .iter()
            .filter_map(|line| line.split_once(" ended badly: "))
            .map(|(named, _)| named)
            .collect();
        assert_eq!(
            named,
            [
                "the re-check of Daniel's words",
                "the inbox's keeping",
                "the merge list's keeping",
                "the queue's keeping",
                "the filing of staged memories",
                "the writing of the preferences record",
                "the notices to the coordinator",
            ]
        );
    }

    #[test]
    fn the_notices_teamd_owns_are_cut_at_once() {
        let told = Told::default();
        let logged = run(async {
            let runner = every_job(STOP);
            let job = told.clone();
            runner.start(Background::OwnNotices, || runs_until_cut(job));
            turns().await;
            runner
                .end(async {
                    turns().await;
                    told.tell("the writer");
                })
                .await;
        });
        assert_eq!(told.all(), ["cut", "the writer"]);
        assert_eq!(logged, Vec::<String>::new());
    }

    #[test]
    fn a_job_left_holds_up_no_stop_and_is_not_cut() {
        for job in [
            Background::LateNotices,
            Background::BeatNotices,
            Background::Uptime,
            Background::DayRoll,
            Background::Findings,
            Background::Proposals,
            Background::HeldProof,
            Background::Settings,
        ] {
            let told = Told::default();
            let logged = run(async {
                let runner = every_job(STOP);
                for _ in 0..2 {
                    let told = told.clone();
                    runner.start(job, || runs_until_cut(told));
                }
                turns().await;
                runner.end(turns()).await;
                assert_eq!(told.all(), Vec::<String>::new(), "{job:?}");
            });
            assert_eq!(logged, Vec::<String>::new(), "{job:?}");
        }
    }

    #[test]
    fn the_lease_watch_ends_after_the_writer() {
        let told = Told::default();
        let logged = run(async {
            let runner = every_job(StopBounds {
                loops: Duration::ZERO,
                ..STOP
            });
            let written = Arc::new(Notify::new());
            let (job, wrote) = (told.clone(), Arc::clone(&written));
            runner.start(Background::LeaseWatch, || async move {
                wrote.notified().await;
                job.tell("the lease watch");
            });
            let answer = runner
                .end(async {
                    tokio::time::sleep(SHORT).await;
                    told.tell("the writer");
                    written.notify_one();
                    "written"
                })
                .await;
            assert_eq!(answer, "written");
            told.tell("ended");
        });
        assert_eq!(told.all(), ["the writer", "the lease watch", "ended"]);
        assert_eq!(logged, Vec::<String>::new());
    }

    #[test]
    fn a_lease_watch_still_reading_is_cut_at_its_own_limit() {
        let told = Told::default();
        let logged = run(async {
            let runner = every_job(StopBounds {
                lease_watch: SHORT,
                ..STOP
            });
            let job = told.clone();
            runner.start(Background::LeaseWatch, || runs_until_cut(job));
            runner.end(async { told.tell("the writer") }).await;
            turns().await;
            told.tell("ended");
        });
        assert_eq!(told.all(), ["the writer", "cut", "ended"]);
        assert_eq!(
            logged,
            ["the lease watch was still reading 0 seconds after teamd stopped serving"]
        );
    }
}
