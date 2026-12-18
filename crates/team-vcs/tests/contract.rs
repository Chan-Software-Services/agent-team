use std::path::Path;

use team_vcs::contract::Subject;
use team_vcs::fake::{FakeVcs, ScriptedGithub};

struct Fake;

impl Subject for Fake {
    type Vcs = FakeVcs;

    fn vcs(_root: &Path, github: &ScriptedGithub) -> FakeVcs {
        FakeVcs::new(github.clone())
    }
}

team_vcs::contract_suite!(Fake);

mod fake_records {
    use std::path::Path;

    use team_vcs::contract::{FILE, REF, scripted};
    use team_vcs::fake::{FakeVcs, UNREACHABLE};
    use team_vcs::types::{LoginKind, Record, RecordRead, RecordWrite};
    use team_vcs::vcs::Vcs;

    fn record<'a>(bytes: &'a [u8], parent: Option<&'a str>) -> Record<'a> {
        Record {
            file: FILE,
            bytes,
            parent,
            message: "a record is written",
        }
    }

    fn fake() -> FakeVcs {
        FakeVcs::new(scripted(Vec::new(), LoginKind::Worker))
    }

    #[test]
    fn a_set_rejection_rejects_only_the_next_write_and_writes_nothing() {
        let vcs = fake();
        let home = Path::new("/nowhere");
        vcs.reject_next_write("[rejected] (set by the test)");
        assert_eq!(
            vcs.write_record(home, "origin", REF, record(b"one", None))
                .ok(),
            Some(RecordWrite::Rejected(
                "[rejected] (set by the test)".to_owned()
            ))
        );
        assert_eq!(
            vcs.read_record(home, "origin", REF, FILE).ok(),
            Some(RecordRead::Absent)
        );
        assert!(matches!(
            vcs.write_record(home, "origin", REF, record(b"one", None)),
            Ok(RecordWrite::Written(_))
        ));
    }

    #[test]
    fn a_fake_set_login_refused_answers_records_as_refused_until_set_back() {
        let vcs = fake();
        let home = Path::new("/nowhere");
        vcs.set_login_refused(Some("the login is refused"));
        assert_eq!(
            vcs.write_record(home, "origin", REF, record(b"one", None))
                .ok(),
            Some(RecordWrite::LoginRefused("the login is refused".to_owned()))
        );
        assert_eq!(
            vcs.read_record(home, "origin", REF, FILE).ok(),
            Some(RecordRead::LoginRefused("the login is refused".to_owned()))
        );
        vcs.set_login_refused(None);
        assert_eq!(
            vcs.read_record(home, "origin", REF, FILE).ok(),
            Some(RecordRead::Absent)
        );
    }

    #[test]
    fn a_fake_set_unreachable_answers_records_as_unreachable_until_set_back() {
        let vcs = fake();
        let home = Path::new("/nowhere");
        vcs.set_reachable(false);
        assert_eq!(
            vcs.write_record(home, "origin", REF, record(b"one", None))
                .ok(),
            Some(RecordWrite::Unreachable(UNREACHABLE.to_owned()))
        );
        assert_eq!(
            vcs.read_record(home, "origin", REF, FILE).ok(),
            Some(RecordRead::Unreachable(UNREACHABLE.to_owned()))
        );
        vcs.set_reachable(true);
        assert_eq!(
            vcs.read_record(home, "origin", REF, FILE).ok(),
            Some(RecordRead::Absent)
        );
    }

    #[test]
    fn each_remote_keeps_its_own_ref() {
        let vcs = fake();
        let home = Path::new("/nowhere");
        assert!(matches!(
            vcs.write_record(home, "origin", REF, record(b"one", None)),
            Ok(RecordWrite::Written(_))
        ));
        assert_eq!(
            vcs.read_record(home, "mirror", REF, FILE).ok(),
            Some(RecordRead::Absent)
        );
    }
}
