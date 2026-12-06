use std::path::PathBuf;
use std::sync::Arc;

use serde_json::{Value, json};
use team_api::wire::{
    ErrorEnvelope, LeaseAnchorRequest, LeaseAnswer, LeaseCheckAnswer, LeaseOutcome,
    LeaseReleaseRequest, LeaseStatus, LeaseStatusAnswer, LeaseTakeRequest,
};
use team_core::lease::{Done, Leases, Place, Ports, Shown};
use team_model::error::{Error, Reason};
use team_model::ids::TaskId;
use team_model::lease::{Accepted, Anchor, Typed};

pub const ACCEPTED_KIND: &str = "ledger-accepted";
pub const WRITER: &str = "teamd";
const STEAL_SHOWN: &str = "The lease: holder: ";
const STEAL_EPOCH: &str = ", epoch ";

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

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Taken {
    pub answer: LeaseAnswer,
    pub record: Option<Value>,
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

    pub async fn check(&self) -> Result<LeaseCheckAnswer, Error> {
        self.run(|leases, _| leases.check().map(|line| LeaseCheckAnswer { line }))
            .await
    }

    pub async fn take(&self, request: LeaseTakeRequest) -> Result<Taken, Error> {
        if request.steal.is_some() && request.accept_ledger.is_some() {
            return Err(Error::refused(Reason::RequestUnreadable(
                "a take asks for steal or accept_ledger, not both".to_owned(),
            )));
        }
        self.run(move |leases, ports| {
            let done = match (&request.steal, &request.accept_ledger) {
                (_, Some(accept)) => leases.accept_ledger(accept.lines.as_deref())?,
                (Some(steal), None) => match &steal.holder {
                    None => leases.steal(None)?,
                    Some(typed) => leases.steal(Some(&Typed {
                        shown: steal.shown.clone().unwrap_or_default(),
                        typed: typed.clone(),
                    }))?,
                },
                (None, None) => leases.take()?,
            };
            let fenced_now = match &done {
                Done::Ask { fenced_now, .. } => fenced_now.clone(),
                Done::Written { .. } | Done::Nothing(_) => None,
            };
            let (answer, accepted) = answer(done);
            let record = accepted.map(|accepted| record(ports, &accepted));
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
        .map_err(|error| Error::bug(Reason::RuntimeFailed(error.to_string())))?
    }
}

fn record(ports: Ports<'_>, accepted: &Accepted) -> Value {
    json!({
        "ts": format!("{:.0}", ports.clock.now()),
        "task": TaskId::team().as_str(),
        "event": ACCEPTED_KIND,
        "machine": accepted.machine,
        "epoch": accepted.epoch,
        "anchor": anchor_value(&accepted.anchor),
        "ledger": anchor_value(&accepted.ledger),
    })
}

fn anchor_value(anchor: &Anchor) -> Value {
    json!({"lines": anchor.lines, "head": anchor.head})
}

fn answer(done: Done) -> (LeaseAnswer, Option<Box<Accepted>>) {
    match done {
        Done::Written { done, accepted } => (
            LeaseAnswer {
                outcome: LeaseOutcome::Written,
                text: done,
                holder: None,
                warnings: Vec::new(),
            },
            accepted,
        ),
        Done::Nothing(text) => (
            LeaseAnswer {
                outcome: LeaseOutcome::Nothing,
                text,
                holder: None,
                warnings: Vec::new(),
            },
            None,
        ),
        Done::Ask { prompt, .. } => (
            LeaseAnswer {
                outcome: LeaseOutcome::Ask,
                holder: steal_holder(&prompt),
                text: prompt,
                warnings: Vec::new(),
            },
            None,
        ),
    }
}

fn warn_fenced(fence: Option<&str>) {
    if let Some(fence) = fence {
        tracing::warn!("a lease read fenced this machine: {fence}");
    }
}

fn steal_holder(prompt: &str) -> Option<String> {
    let shown = prompt
        .lines()
        .find_map(|line| line.strip_prefix(STEAL_SHOWN))?;
    let (holder, _) = shown.rsplit_once(STEAL_EPOCH)?;
    Some(holder.to_owned())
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
