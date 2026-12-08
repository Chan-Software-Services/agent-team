use std::sync::Arc;
use std::time::Instant;

use team_core::reports::intake::caller;
use team_core::sessions::Listed;
use team_harness::listing::SessionListing;
use team_model::authority::{Principal, SessionKind};
use team_model::error::{Error, Reason};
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
        .unwrap_or_else(|error| Err(Error::bug(Reason::RuntimeFailed(error.to_string()))))?;
    let now = Instant::now();
    for fresh in [false, true] {
        let listed = if fresh {
            api::refreshed(&shared.poll, &shared.observe, now).await?
        } else {
            api::polled(&shared.poll, &shared.observe, now).await?
        };
        let known = shared.snapshot.borrow().known.clone();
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
        return Err(Error::refused(Reason::PostRefused(
            "teamd cannot tell who sends the post: the socket names no process".to_owned(),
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

fn listings(listed: Vec<Listed>) -> Vec<SessionListing> {
    listed.into_iter().map(|listed| listed.listing).collect()
}
