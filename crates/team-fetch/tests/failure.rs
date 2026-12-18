#![cfg(test)]

use team_fetch::failure::{ChromeWas, Failure, Tool};
use team_fetch::link::{Host, Kind};
use team_fetch::text::Line;
use team_model::error::{Class, DoorReason, Error, Reason};

fn host() -> Host {
    Host::parse("example.org").unwrap()
}

const NODE: Tool = Tool {
    name: "node",
    installable: false,
};
const YT_DLP: Tool = Tool {
    name: "yt-dlp",
    installable: true,
};

#[test]
fn each_failure_says_its_sentence_in_its_class() {
    let refused = [
        (
            Failure::NotALink,
            "this is no web link: give one http or https address",
        ),
        (
            Failure::PrivateAddress { host: host() },
            "example.org is an address of this machine or a private network, which the fetcher never reads",
        ),
        (
            Failure::LoginWall { host: host() },
            "example.org asks for a login to show this, and the fetcher never logs in: paste the text instead",
        ),
        (
            Failure::NothingThere {
                host: host(),
                status: 404,
            },
            "example.org has nothing public at this link (404)",
        ),
        (
            Failure::UnreadableFile { file_type: "zip" },
            "this link gives a zip file, which the fetcher does not read",
        ),
        (
            Failure::KindNotRead(Kind::Reel),
            "the fetcher reads no reel yet",
        ),
        (
            Failure::KindNotRead(Kind::Web),
            "the fetcher reads no web page yet",
        ),
        (
            Failure::NoVideo(Kind::Paper),
            "frames come from a reel or a YouTube video, and this link is a paper",
        ),
        (
            Failure::NoVideo(Kind::Web),
            "frames come from a reel or a YouTube video, and this link is a web page",
        ),
        (
            Failure::NoSuchVideo {
                videos: 2,
                asked: 3,
            },
            "this link has 2 videos, so there is no video 3",
        ),
        (
            Failure::NoSuchVideo {
                videos: 1,
                asked: 2,
            },
            "this link has one video, so there is no video 2",
        ),
        (
            Failure::NoSuchVideo {
                videos: 0,
                asked: 1,
            },
            "this link has no video to look at",
        ),
        (
            Failure::PastTheEnd,
            "the video ends before every time asked for",
        ),
    ];
    let unavailable = [
        (
            Failure::RateLimit { host: host() },
            "example.org limits reads without a login for now: try again later",
        ),
        (
            Failure::MissingTool {
                kind: Kind::Video,
                tool: YT_DLP,
            },
            "fetching a video needs yt-dlp, which this machine lacks: run team fetch --install",
        ),
        (
            Failure::MissingTool {
                kind: Kind::Web,
                tool: NODE,
            },
            "fetching a web page needs node, which this machine lacks",
        ),
        (
            Failure::SandboxNotStarted {
                line: Line::read("bwrap: No permissions to create a new namespace\n"),
            },
            "the sandbox does not start here, so nothing was fetched: bwrap: No permissions to create a new namespace",
        ),
        (
            Failure::SandboxNotStarted { line: None },
            "the sandbox does not start here, so nothing was fetched",
        ),
        (
            Failure::LocalError {
                line: Line::read("No space left on device (os error 28)"),
            },
            "the fetcher's own work failed on this machine, so the fetch ended: No space left on device (os error 28)",
        ),
        (
            Failure::LocalError { line: None },
            "the fetcher's own work failed on this machine, so the fetch ended",
        ),
        (
            Failure::NoSandboxHere { os: "macos" },
            "no sandbox on macos yet, so nothing was fetched",
        ),
        (
            Failure::TookTooLong {
                host: host(),
                seconds: 60,
            },
            "example.org took longer than 60 seconds",
        ),
        (
            Failure::NoUsableAnswer {
                host: host(),
                tool: "yt-dlp",
                code: 1,
            },
            "example.org gave no usable answer (yt-dlp exited 1)",
        ),
        (
            Failure::ShareNotResolved {
                host: host(),
                chrome: ChromeWas::Missing,
            },
            "example.org gave no usable answer (curl exited 0), and Chrome is not installed here, so the share link could not be resolved",
        ),
        (
            Failure::ShareNotResolved {
                host: host(),
                chrome: ChromeWas::NoReel,
            },
            "example.org gave no usable answer (curl exited 0), and Chrome gave no reel address for it",
        ),
        (
            Failure::NothingReadable,
            "nothing readable was found at this link",
        ),
        (Failure::NoFrame, "no frame could be read from this video"),
        (
            Failure::NoChanges,
            "the changes of this video's picture could not be read",
        ),
    ];

    for (failure, sentence) in refused {
        assert_eq!(failure.to_string(), sentence);
        let error = Error::from(failure);
        assert_eq!((error.class, error.exit_code()), (Class::Refused, 1));
        assert_eq!(
            error.reason,
            Reason::from(DoorReason::LinkRefused(sentence.to_owned()))
        );
    }
    for (failure, sentence) in unavailable {
        assert_eq!(failure.to_string(), sentence);
        let error = Error::from(failure);
        assert_eq!((error.class, error.exit_code()), (Class::Unavailable, 75));
        assert_eq!(
            error.reason,
            Reason::from(DoorReason::FetchUnavailable(sentence.to_owned()))
        );
    }
}

#[test]
fn each_failure_has_its_own_name_for_the_log() {
    let named = [
        (Failure::NotALink, "not_a_link"),
        (Failure::PrivateAddress { host: host() }, "private_address"),
        (Failure::LoginWall { host: host() }, "login_wall"),
        (
            Failure::NothingThere {
                host: host(),
                status: 404,
            },
            "nothing_there",
        ),
        (
            Failure::UnreadableFile { file_type: "zip" },
            "unreadable_file",
        ),
        (Failure::KindNotRead(Kind::Reel), "kind_not_read"),
        (Failure::RateLimit { host: host() }, "rate_limit"),
        (
            Failure::MissingTool {
                kind: Kind::Reel,
                tool: YT_DLP,
            },
            "missing_tool",
        ),
        (
            Failure::SandboxNotStarted { line: None },
            "sandbox_not_started",
        ),
        (Failure::LocalError { line: None }, "local_error"),
        (Failure::NoSandboxHere { os: "macos" }, "no_sandbox_here"),
        (
            Failure::TookTooLong {
                host: host(),
                seconds: 60,
            },
            "took_too_long",
        ),
        (
            Failure::NoUsableAnswer {
                host: host(),
                tool: "yt-dlp",
                code: 1,
            },
            "no_usable_answer",
        ),
        (
            Failure::ShareNotResolved {
                host: host(),
                chrome: ChromeWas::Missing,
            },
            "no_usable_answer",
        ),
        (Failure::NothingReadable, "nothing_readable"),
        (Failure::NoVideo(Kind::Paper), "no_video"),
        (
            Failure::NoSuchVideo {
                videos: 1,
                asked: 2,
            },
            "no_such_video",
        ),
        (Failure::PastTheEnd, "past_the_end"),
        (Failure::NoFrame, "no_frame"),
        (Failure::NoChanges, "no_changes"),
    ];
    for (failure, name) in named {
        assert_eq!(failure.name(), name);
    }
}
