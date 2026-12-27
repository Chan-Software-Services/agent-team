#![cfg(test)]

use std::fs;
use std::path::PathBuf;
use std::time::Duration;

use fetch_sites::fake::{FakeRunner, Recorded};
use fetch_sites::hosts::Reach;
use fetch_sites::proxy::{Reason, Refusal, Traffic};
use fetch_sites::stage::{Ending, Ran, Runner, Stage};
use team_fetch::failure::Failure;
use team_fetch::link::{Host, Kind};

fn stage(argument: &str) -> Stage {
    Stage {
        args: vec![argument.into()],
        network: Some(Reach::of(Kind::Web)),
        ..Stage::new("/usr/bin/curl", Duration::from_secs(60))
    }
}

fn host(name: &str) -> Host {
    Host::parse(name).unwrap()
}

fn ran(ending: Ending) -> Ran {
    Ran {
        ending,
        output: Vec::new(),
        errors: Vec::new(),
        traffic: Traffic::default(),
    }
}

#[test]
fn a_stages_ending_gives_the_fetchs_failure() {
    let words = |ending| {
        ran(ending)
            .ended_well(&stage("x"), &host("example.org"), "curl")
            .map_err(|failure| failure.to_string())
    };
    assert_eq!(words(Ending::Exited(0)), Ok(()));
    assert_eq!(
        words(Ending::Exited(22)),
        Err("example.org gave no usable answer (curl exited 22)".to_owned())
    );
    assert_eq!(
        words(Ending::OverTime),
        Err("example.org took longer than 60 seconds".to_owned())
    );
    assert_eq!(
        words(Ending::OverBytes),
        Err("example.org gave no usable answer (curl exited 143)".to_owned())
    );
}

#[test]
fn the_fake_answers_each_stage_in_turn_and_records_it() {
    let work = tempfile::tempdir().unwrap();
    let runner = FakeRunner::new([
        Recorded::printing("page")
            .saying("a warning")
            .leaving("sound.wav", "sound")
            .reaching("example.org"),
        Recorded::printing("").exiting(22),
    ]);
    runner.ready().unwrap();
    let first = runner.run(&stage("first"), work.path()).unwrap();
    let second = runner.run(&stage("second"), work.path()).unwrap();

    assert_eq!(first.ending, Ending::Exited(0));
    assert_eq!(first.output, b"page");
    assert_eq!(first.errors, b"a warning");
    assert_eq!(first.traffic.hosts, [host("example.org")]);
    assert_eq!(fs::read(work.path().join("sound.wav")).unwrap(), b"sound");
    assert_eq!(second.ending, Ending::Exited(22));
    assert_eq!(runner.stages(), [stage("first"), stage("second")]);
    assert_eq!(runner.stages()[0].program, PathBuf::from("/usr/bin/curl"));
}

#[test]
fn a_refusal_for_a_private_address_is_the_failure_whatever_the_tool_said() {
    let work = tempfile::tempdir().unwrap();
    for private in ["192.168.1.1", "rebound.example.org"] {
        let runner = FakeRunner::new([Recorded::printing("all fine").refusing(private)]);
        let failure = runner.run(&stage("x"), work.path()).unwrap_err();
        assert_eq!(
            failure.to_string(),
            format!(
                "{private} is an address of this machine or a private network, which the fetcher never reads"
            )
        );
    }

    let outside = Refusal {
        host: Some(host("example.org")),
        reason: Reason::OutsideTheKind,
    };
    let fine = Ran {
        traffic: Traffic {
            hosts: Vec::new(),
            refusals: vec![outside],
        },
        ..ran(Ending::Exited(0))
    };
    assert_eq!(fine.clone().unless_private(), Ok(fine));
}

#[test]
fn a_fake_with_no_sandbox_runs_nothing() {
    let work = tempfile::tempdir().unwrap();
    let failure = Failure::NoSandboxHere { os: "macos" };
    let runner = FakeRunner::unavailable(failure.clone());
    assert_eq!(runner.ready(), Err(failure.clone()));
    assert_eq!(runner.run(&stage("x"), work.path()), Err(failure));
    assert_eq!(runner.stages(), []);
}
