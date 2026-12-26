#![cfg(test)]

use fetch_sites::hosts::Reach;
use team_fetch::link::{Host, Kind};

fn allows(reach: Reach, host: &str) -> bool {
    reach.allows(&Host::parse(host).expect("a public host"))
}

#[test]
fn each_kind_reaches_its_own_sites_and_their_subdomains() {
    for (kind, hosts) in [
        (
            Kind::Reel,
            &[
                "instagram.com",
                "www.instagram.com",
                "scontent.cdninstagram.com",
                "video.xx.fbcdn.net",
            ][..],
        ),
        (
            Kind::Video,
            &[
                "www.youtube.com",
                "youtu.be",
                "rr3---sn-abc.googlevideo.com",
                "i.ytimg.com",
                "youtubei.googleapis.com",
            ],
        ),
        (Kind::Repository, &["api.github.com"]),
    ] {
        for host in hosts {
            assert!(allows(Reach::of(kind), host), "{kind:?} reaches {host}");
        }
    }
}

#[test]
fn a_kind_reaches_no_site_but_its_own() {
    for (kind, host) in [
        (Kind::Reel, "youtube.com"),
        (Kind::Reel, "notinstagram.com"),
        (Kind::Reel, "instagram.com.example.org"),
        (Kind::Video, "www.googleapis.com"),
        (Kind::Video, "instagram.com"),
        (Kind::Repository, "github.com"),
        (Kind::Repository, "raw.githubusercontent.com"),
    ] {
        assert!(!allows(Reach::of(kind), host), "{kind:?} reaches {host}");
    }
}

#[test]
fn a_page_and_a_paper_may_reach_any_public_host() {
    assert!(allows(Reach::of(Kind::Web), "example.org"));
    assert!(allows(Reach::of(Kind::Paper), "publisher.example.org"));
}

#[test]
fn the_tools_update_reaches_githubs_releases_alone() {
    for host in [
        "api.github.com",
        "github.com",
        "release-assets.githubusercontent.com",
        "objects.githubusercontent.com",
    ] {
        assert!(allows(Reach::TOOL_UPDATE, host), "{host}");
    }
    assert!(!allows(Reach::TOOL_UPDATE, "raw.githubusercontent.com"));
    assert!(!allows(Reach::TOOL_UPDATE, "example.org"));
}
