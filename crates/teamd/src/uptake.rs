use std::sync::Arc;
use std::time::SystemTime;

use team_api::wire::{
    UptakeAnswer, UptakeArm, UptakeGroup, UptakePeriod, UptakeQuery, UptakeSpread, UptakeStopRule,
    UptakeTool,
};
use team_core::uptake::{self, Arm, Group, Period, Query, Spread, Uptake};
use team_model::error::{Error, TeamdReason};
use team_model::ids::Ts;

use crate::api::Shared;

pub async fn answer(shared: &Shared, asked: UptakeQuery) -> Result<UptakeAnswer, Error> {
    let UptakeTool::Codegraph = asked.tool;
    let query = Query {
        project: asked.project,
        since: time(asked.since)?,
        until: time(asked.until)?,
        split: time(asked.split)?,
    };
    let platform = Arc::clone(&shared.platform);
    let harness = Arc::clone(&shared.harness);
    let home = shared.identity.team_home.clone();
    tokio::task::spawn_blocking(move || {
        let harness = harness()?;
        let now = Ts::at(SystemTime::now());
        uptake::view(platform.as_ref(), &home, &query, &now, harness.as_ref())
    })
    .await
    .unwrap_or_else(|error| Err(Error::from(TeamdReason::RuntimeFailed(error.to_string()))))
    .map(wire)
}

fn time(text: Option<String>) -> Result<Option<Ts>, Error> {
    text.map(Ts::new).transpose()
}

fn wire(uptake: Uptake) -> UptakeAnswer {
    let stop_rule = uptake.stop_rule;
    UptakeAnswer {
        groups: uptake.groups.iter().map(group).collect(),
        stop_rule: UptakeStopRule {
            read: stop_rule.read,
            using: stop_rule.using,
            share: stop_rule.share(),
            under_a_third: stop_rule.under_a_third(),
        },
    }
}

fn group(group: &Group) -> UptakeGroup {
    UptakeGroup {
        role: group.role.clone(),
        period: match group.period {
            Period::Before => UptakePeriod::Before,
            Period::After => UptakePeriod::After,
            Period::All => UptakePeriod::All,
        },
        arm: match group.arm {
            Arm::Without => UptakeArm::Without,
            Arm::Codegraph => UptakeArm::Codegraph,
        },
        sessions: group.sessions,
        read: group.read,
        missing: group.missing,
        using: group.using,
        share: group.share(),
        calls: group.calls,
        mcp: group.mcp,
        cli: group.cli,
        calls_per_session: group.calls_per_session(),
        calls_per_using: group.calls_per_using(),
        first: group.first.map(spread),
        after_search: group.after_search,
        searches_per_session: group.searches_per_session(),
        reads_per_session: group.reads_per_session(),
        end_context: group.end_context,
        subagent_calls: group.subagent_calls,
    }
}

fn spread(spread: Spread) -> UptakeSpread {
    UptakeSpread {
        median: spread.median,
        min: spread.min,
        max: spread.max,
    }
}
