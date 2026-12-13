use std::time::Duration;

use team_model::error::{Class, Error, LeaseReason, Reason};
use tokio::sync::watch;
use tokio::time::MissedTickBehavior;

use crate::lease::LeaseService;

pub const INTERVAL: Duration = Duration::from_secs(60);

pub async fn run(lease: LeaseService, interval: Duration, mut stopping: watch::Receiver<bool>) {
    let mut ticks = tokio::time::interval(interval);
    ticks.set_missed_tick_behavior(MissedTickBehavior::Delay);
    loop {
        if *stopping.borrow() {
            return;
        }
        tokio::select! {
            _ = ticks.tick() => log(&tick(&lease).await),
            changed = stopping.changed() => {
                if changed.is_err() {
                    return;
                }
            }
        }
    }
}

pub async fn tick(lease: &LeaseService) -> Result<String, Error> {
    lease.watch().await
}

fn log(read: &Result<String, Error>) {
    match read {
        Ok(line) => tracing::debug!("the lease watch read: {line}"),
        Err(error)
            if matches!(
                error.reason,
                Reason::Lease(LeaseReason::LeaseLostFenced { .. })
            ) =>
        {
            tracing::warn!("the lease watch fenced this machine: {error}");
        }
        Err(error) if error.class == Class::Refused => {
            tracing::debug!("the lease watch read: {error}");
        }
        Err(error) => tracing::info!("the lease watch could not read the lease: {error}"),
    }
}
