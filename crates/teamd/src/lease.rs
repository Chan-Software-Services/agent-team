use std::path::PathBuf;
use std::sync::Arc;

use serde_json::{Map, Number, Value};
use team_api::wire::{
    ErrorEnvelope, LeaseAnchorRequest, LeaseAnswer, LeaseCheckAnswer, LeaseOutcome,
    LeaseReleaseRequest, LeaseStatus, LeaseStatusAnswer, LeaseTakeRequest,
};
use team_core::lease::{Done, Leases, Place, Ports, Shown};
use team_model::error::{Error, TeamdReason};
use team_model::event::{LedgerAccepted, NewEvent};
use team_model::ids::Ts;
use team_model::lease::{Accepted, Anchor, Ask, Typed};

pub const ACCEPTED_KIND: &str = LedgerAccepted::KIND;
pub const WRITER: &str = "teamd";

pub trait LeasePorts {
    fn ports(&self) -> Ports<'_>;
}

pub type PortsFactory = Arc<dyn Fn() -> Result<Box<dyn LeasePorts>, Error> + Send + Sync>;

#[derive(Clone)]
pub struct LeaseService {
    factory: PortsFactory,
    home: PathBuf,
    code: PathBuf,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Taken {
    pub answer: LeaseAnswer,
    pub record: Option<NewEvent>,
}

impl LeaseService {
    #[must_use]
    pub fn new(factory: PortsFactory, home: PathBuf, code: PathBuf) -> LeaseService {
        LeaseService {
            factory,
            home,
            code,
        }
    }

    pub async fn status(&self) -> Result<LeaseStatusAnswer, Error> {
        let answer = self
            .run(|leases, _| leases.status().map(|shown| status_answer(&shown)))
            .await?;
        warn_fenced(answer.lease.fenced_now.as_deref());
        Ok(answer)
    }

    pub async fn held_by_no_other(&self, does: &'static str) -> Result<(), Error> {
        self.run(move |leases, _| leases.held_by_no_other(does))
            .await
    }

    pub async fn check(&self) -> Result<LeaseCheckAnswer, Error> {
        self.run(|leases, _| leases.check().map(|line| LeaseCheckAnswer { line }))
            .await
    }

    pub async fn take(&self, request: LeaseTakeRequest) -> Result<Taken, Error> {
        self.run(move |leases, ports| {
            let at = Ts::new(format!("{:.0}", ports.clock.now()))?;
            let typed = request.steal.as_ref().and_then(|steal| {
                steal.holder.as_ref().map(|typed| Typed {
                    shown: steal.shown.clone().unwrap_or_default(),
                    typed: typed.clone(),
                })
            });
            let done = match (&request.steal, &request.accept_ledger) {
                (Some(_), Some(accept)) => {
                    leases.steal_accepting(typed.as_ref(), accept.lines.as_deref())?
                }
                (None, Some(accept)) => leases.accept_ledger(accept.lines.as_deref())?,
                (Some(_), None) => leases.steal(typed.as_ref())?,
                (None, None) => leases.take()?,
            };
            let fenced_now = match &done {
                Done::Ask { fenced_now, .. } => fenced_now.clone(),
                Done::Written { .. } | Done::Nothing(_) => None,
            };
            let (answer, accepted) = answer(done);
            let record = accepted.map(|accepted| record(&at, *accepted));
            Ok((Taken { answer, record }, fenced_now))
        })
        .await
        .map(|(taken, fenced_now)| {
            warn_fenced(fenced_now.as_deref());
            taken
        })
    }

    pub async fn renew(&self) -> Result<LeaseAnswer, Error> {
        self.run(|leases, _| leases.renew().map(|done| answer(done).0))
            .await
    }

    pub async fn release(&self, request: LeaseReleaseRequest) -> Result<LeaseAnswer, Error> {
        self.run(move |leases, _| {
            leases
                .release(request.commit.as_deref())
                .map(|done| answer(done).0)
        })
        .await
    }

    pub async fn anchor(&self, request: LeaseAnchorRequest) -> Result<LeaseAnswer, Error> {
        self.run(move |leases, _| leases.anchor(&request.commit).map(|done| answer(done).0))
            .await
    }

    pub async fn watch(&self) -> Result<String, Error> {
        self.run(|leases, _| leases.watch().map(|done| answer(done).0.text))
            .await
    }

    async fn run<T, Work>(&self, work: Work) -> Result<T, Error>
    where
        T: Send + 'static,
        Work: FnOnce(&Leases<'_>, Ports<'_>) -> Result<T, Error> + Send + 'static,
    {
        let factory = Arc::clone(&self.factory);
        let (home, code) = (self.home.clone(), self.code.clone());
        tokio::task::spawn_blocking(move || {
            let held = factory()?;
            let ports = held.ports();
            let place = Place {
                home,
                machine: ports.platform.machine()?,
                code,
            };
            work(&Leases::new(ports, place), ports)
        })
        .await
        .map_err(|error| Error::from(TeamdReason::RuntimeFailed(error.to_string())))?
    }
}

fn record(at: &Ts, accepted: Accepted) -> NewEvent {
    NewEvent::team(
        at,
        LedgerAccepted {
            machine: accepted.machine,
            epoch: accepted.epoch.into(),
            anchor: anchor_value(accepted.anchor),
            ledger: anchor_value(accepted.ledger),
            note: None,
        },
    )
}

fn anchor_value(anchor: Anchor) -> Map<String, Value> {
    Map::from_iter([
        (
            "lines".to_owned(),
            Value::Number(Number::from(anchor.lines)),
        ),
        ("head".to_owned(), Value::String(anchor.head)),
    ])
}

fn answer(done: Done) -> (LeaseAnswer, Option<Box<Accepted>>) {
    match done {
        Done::Written { done, accepted } => (
            LeaseAnswer {
                outcome: LeaseOutcome::Written,
                text: done,
                holder: None,
                lines: None,
                warnings: Vec::new(),
            },
            accepted,
        ),
        Done::Nothing(text) => (
            LeaseAnswer {
                outcome: LeaseOutcome::Nothing,
                text,
                holder: None,
                lines: None,
                warnings: Vec::new(),
            },
            None,
        ),
        Done::Ask { ask, prompt, .. } => {
            let (holder, lines) = match ask {
                Ask::Steal { holder, .. } => (Some(holder), None),
                Ask::AcceptLedger { lines, .. } => (None, Some(lines)),
            };
            (
                LeaseAnswer {
                    outcome: LeaseOutcome::Ask,
                    text: prompt,
                    holder,
                    lines,
                    warnings: Vec::new(),
                },
                None,
            )
        }
    }
}

fn warn_fenced(fence: Option<&str>) {
    if let Some(fence) = fence {
        tracing::warn!("a lease read fenced this machine: {fence}");
    }
}

fn status_answer(shown: &Shown) -> LeaseStatusAnswer {
    LeaseStatusAnswer {
        lease: LeaseStatus {
            fenced_now: shown.fenced_now.clone(),
            ..LeaseStatus::of(&shown.view)
        },
        unconfirmed: shown
            .unconfirmed
            .as_ref()
            .map(|error| ErrorEnvelope::from(error).error),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_ask_answers_its_holder_or_its_line_count_whatever_the_prompts_words() {
        let anchor = Anchor {
            lines: 3,
            head: "ab12".to_owned(),
        };
        for (ask, holder, lines) in [
            (
                Ask::Steal {
                    holder: "laptop".to_owned(),
                    epoch: 3,
                    renewed_at: None,
                    age_minutes: None,
                    unchanged_minutes: 75,
                    stale: true,
                },
                Some("laptop"),
                None,
            ),
            (
                Ask::AcceptLedger {
                    lines: 12,
                    anchor,
                    extends: false,
                },
                None,
                Some(12),
            ),
        ] {
            let (answer, accepted) = answer(Done::Ask {
                ask,
                prompt: "Reworded: what do you type? ".to_owned(),
                fenced_now: None,
            });
            assert_eq!(
                (answer.outcome, answer.holder.as_deref(), answer.lines),
                (LeaseOutcome::Ask, holder, lines)
            );
            assert_eq!(answer.text, "Reworded: what do you type? ");
            assert_eq!(accepted, None);
        }
    }
}
