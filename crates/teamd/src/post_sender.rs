use std::sync::Arc;
use std::time::Instant;

use rustix::process::{Pid, getsid};
use team_core::reports::intake::caller;
use team_core::sessions::Listed;
use team_harness::listing::SessionListing;
use team_model::authority::{Principal, SessionKind};
use team_model::error::{DoorReason, Error, TeamdReason};
use team_model::session::TaskSession;

use crate::api::{self, Shared};

pub struct Launch {
    pub launch: TaskSession,
    pub session_id: Option<String>,
    pub known: Vec<TaskSession>,
}

pub async fn launch_under(shared: &Shared, pid: u32) -> Result<Option<Launch>, Error> {
    let platform = Arc::clone(&shared.platform);
    let ancestry = tokio::task::spawn_blocking(move || platform.ancestry(pid))
        .await
        .unwrap_or_else(|error| Err(Error::from(TeamdReason::RuntimeFailed(error.to_string()))))?;
    let now = Instant::now();
    for fresh in [false, true] {
        let listed = if fresh {
            api::refreshed(&shared.poll, &shared.observe, now).await?
        } else {
            api::polled(&shared.poll, &shared.observe, now).await?
        };
        let known = shared.snapshot.borrow().sessions.all().to_vec();
        let found = caller(&ancestry, &listings(listed), &known)
            .map(|found| (found.launch.clone(), found.session_id));
        if let Some((launch, session_id)) = found {
            return Ok(Some(Launch {
                launch,
                session_id,
                known,
            }));
        }
    }
    Ok(None)
}

pub async fn sender(shared: &Shared, pid: Option<u32>) -> Result<Principal, Error> {
    let Some(pid) = pid else {
        return Err(Error::from(DoorReason::PostRefused(
            "teamd cannot tell who calls: the socket names no process".to_owned(),
        )));
    };
    Ok(match launch_under(shared, pid).await? {
        Some(Launch { launch, .. }) => Principal::Session {
            kind: SessionKind::Work,
            role: launch.role,
            task: Some(launch.task),
        },
        None => Principal::DanielAtCommandLine,
    })
}

pub async fn named_under(shared: &Shared, pid: u32) -> Result<Option<String>, Error> {
    let platform = Arc::clone(&shared.platform);
    let ancestry = tokio::task::spawn_blocking(move || platform.ancestry(pid))
        .await
        .unwrap_or_else(|error| Err(Error::from(TeamdReason::RuntimeFailed(error.to_string()))))?;
    let now = Instant::now();
    for fresh in [false, true] {
        let listed = if fresh {
            api::refreshed(&shared.poll, &shared.observe, now).await?
        } else {
            api::polled(&shared.poll, &shared.observe, now).await?
        };
        let found = ancestry.iter().find_map(|pid| {
            listed
                .iter()
                .find(|listed| listed.listing.pid == Some(*pid))
                .map(|listed| {
                    listed
                        .listing
                        .name
                        .clone()
                        .or_else(|| listed.listing.id.clone())
                        .unwrap_or_else(|| "unnamed".to_owned())
                })
        });
        if found.is_some() {
            return Ok(found);
        }
    }
    Ok(None)
}

pub async fn judge(shared: &Shared, pid: Option<u32>) -> Result<Principal, Error> {
    match pid {
        Some(pid) if of_heartbeat(shared, pid).await => Ok(Principal::Engine),
        _ => sender(shared, pid).await,
    }
}

async fn of_heartbeat(shared: &Shared, pid: u32) -> bool {
    let Some(run) = *shared.beating.borrow() else {
        return false;
    };
    if !in_session_of(pid, run) {
        return false;
    }
    let platform = Arc::clone(&shared.platform);
    tokio::task::spawn_blocking(move || platform.ancestry(pid))
        .await
        .is_ok_and(|ancestry| ancestry.is_ok_and(|line| line.contains(&run)))
}

fn in_session_of(pid: u32, run: u32) -> bool {
    let session_of = |pid: u32| {
        i32::try_from(pid)
            .ok()
            .and_then(Pid::from_raw)
            .and_then(|pid| getsid(Some(pid)).ok())
    };
    let session = session_of(pid);
    session.is_some() && session == session_of(run)
}

fn listings(listed: Vec<Listed>) -> Vec<SessionListing> {
    listed.into_iter().map(|listed| listed.listing).collect()
}
