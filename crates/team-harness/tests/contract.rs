use std::path::Path;
use std::time::{Duration, UNIX_EPOCH};

use team_harness::contract::{Subject, iso_timestamp};
use team_harness::fake::{FakeHarness, ScriptedTranscript};
use team_harness::harness::SessionCalls;
use team_harness::listing::SessionListing;

struct Fake;

impl Subject for Fake {
    type Harness = FakeHarness;
    type Inbox = usize;

    fn harness(_root: &Path) -> FakeHarness {
        FakeHarness::new()
    }

    fn script_logs(harness: &FakeHarness, _root: &Path, id: &str, text: &str) {
        harness.script_logs(id, text);
    }

    fn script_transcript(
        harness: &FakeHarness,
        _root: &Path,
        session: &SessionListing,
        transcript: &ScriptedTranscript,
    ) {
        if let Some(session_id) = &session.session_id {
            harness.script_transcript(session_id, transcript.clone());
        }
    }

    fn script_calls(harness: &FakeHarness, _root: &Path, harness_id: &str, calls: &SessionCalls) {
        harness.script_calls(harness_id, calls.clone());
    }

    fn listen(harness: &FakeHarness, _root: &Path, _session: &SessionListing) -> usize {
        harness.sent().len()
    }

    fn received(harness: &FakeHarness, inbox: usize) -> Vec<String> {
        harness
            .sent()
            .into_iter()
            .skip(inbox)
            .map(|sent| sent.text)
            .collect()
    }
}

team_harness::contract_suite!(Fake);

#[test]
fn a_timestamp_is_written_as_claude_code_writes_one() {
    let cases = [
        (0, "1970-01-01T00:00:00.000Z"),
        (951_782_400_123, "2000-02-29T00:00:00.123Z"),
        (1_796_342_399_999, "2026-12-03T23:59:59.999Z"),
        (4_107_542_400_000, "2100-03-01T00:00:00.000Z"),
    ];
    for (milliseconds, written) in cases {
        assert_eq!(
            iso_timestamp(UNIX_EPOCH + Duration::from_millis(milliseconds)),
            written
        );
    }
}
