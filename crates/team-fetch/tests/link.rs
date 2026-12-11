#![cfg(test)]

use team_fetch::failure::Failure;
use team_fetch::link::{Host, Kind, Link, Place};

fn link(raw: &str) -> Link {
    Link::parse(raw).unwrap_or_else(|failure| panic!("{raw}: {failure}"))
}

fn reads_as(raw: &str, kind: Kind, address: &str) {
    let link = link(raw);
    assert_eq!((link.kind(), link.address()), (kind, address), "{raw}");
}

fn refusal(host: &str) -> String {
    format!(
        "{host} is an address of this machine or a private network, which the fetcher never reads"
    )
}

fn private(raw: &str, host: &str) {
    assert_eq!(
        Link::parse(raw).map_err(|failure| failure.to_string()),
        Err(refusal(host)),
        "{raw}"
    );
}

#[test]
fn a_reels_address_is_rebuilt_from_its_code() {
    let reel = "https://www.instagram.com/reel/DAbc_12-xyz/";
    for raw in [
        "https://www.instagram.com/reel/DAbc_12-xyz/?igsh=MzRlODBiNWFlZA==&utm_source=x#top",
        "http://instagram.com/reel/DAbc_12-xyz",
        "https://instagram.com/reels/DAbc_12-xyz/",
        "https://m.instagram.com/some.account/reel/DAbc_12-xyz/",
        "HTTPS://WWW.INSTAGRAM.COM//reel//DAbc_12-xyz//",
        "https://www.instagram.com./reel/DAbc_12-xyz/",
    ] {
        reads_as(raw, Kind::Reel, reel);
    }
    reads_as(
        "https://www.instagram.com/some.account/p/DAbc_12-xyz/?img_index=2",
        Kind::Reel,
        "https://www.instagram.com/p/DAbc_12-xyz/",
    );
    reads_as(
        "https://www.instagram.com/tv/DAbc_12-xyz",
        Kind::Reel,
        "https://www.instagram.com/tv/DAbc_12-xyz/",
    );
    assert_eq!(
        link("https://instagram.com/reels/DAbc_12-xyz/").place(),
        &Place::Reel {
            code: "DAbc_12-xyz".to_owned()
        }
    );
}

#[test]
fn a_share_link_is_a_reel_still_to_be_followed() {
    for (raw, address) in [
        (
            "https://www.instagram.com/share/reel/BAabc123_x?utm=1",
            "https://www.instagram.com/share/reel/BAabc123_x/",
        ),
        (
            "https://instagram.com/share/BAabc123_x/",
            "https://www.instagram.com/share/BAabc123_x/",
        ),
    ] {
        reads_as(raw, Kind::Reel, address);
        assert_eq!(link(raw).place(), &Place::ReelShare);
    }
}

#[test]
fn a_videos_address_is_rebuilt_from_its_id() {
    for raw in [
        "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PL123&t=42s&si=track",
        "https://youtube.com/watch?app=desktop&v=dQw4w9WgXcQ",
        "https://m.youtube.com/watch?v=dQw4w9WgXcQ",
        "https://www.youtube.com/shorts/dQw4w9WgXcQ?feature=share",
        "https://www.youtube.com/live/dQw4w9WgXcQ",
        "https://youtu.be/dQw4w9WgXcQ?si=track",
    ] {
        reads_as(
            raw,
            Kind::Video,
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
        );
        assert_eq!(
            link(raw).place(),
            &Place::Video {
                id: "dQw4w9WgXcQ".to_owned()
            }
        );
    }
}

#[test]
fn an_arxiv_papers_address_is_rebuilt_from_its_id() {
    for (raw, id) in [
        ("https://arxiv.org/abs/2401.12345", "2401.12345"),
        (
            "http://www.arxiv.org/pdf/2401.12345v2.pdf?x=1",
            "2401.12345v2",
        ),
        ("https://arxiv.org/html/2401.12345v1#S2", "2401.12345v1"),
        ("https://arxiv.org/abs/0704.0001", "0704.0001"),
        ("https://arxiv.org/abs/hep-th/9901001", "hep-th/9901001"),
        (
            "https://arxiv.org/pdf/math.GT/0309136v1",
            "math.GT/0309136v1",
        ),
    ] {
        reads_as(raw, Kind::Paper, &format!("https://arxiv.org/abs/{id}"));
        assert_eq!(link(raw).place(), &Place::Arxiv { id: id.to_owned() });
    }
}

#[test]
fn a_doi_is_a_paper() {
    for raw in [
        "https://doi.org/10.1000/xyz123",
        "https://dx.doi.org/10.1000/xyz123",
    ] {
        assert_eq!(
            (link(raw).kind(), link(raw).place()),
            (Kind::Paper, &Place::Doi)
        );
    }
    reads_as(
        "http://dx.doi.org/10.1002/(SICI)1097?utm_source=x#top",
        Kind::Paper,
        "https://doi.org/10.1002/(SICI)1097",
    );
    reads_as("https://doi.org/", Kind::Web, "https://doi.org/");
}

#[test]
fn a_repositorys_address_is_rebuilt_from_its_owner_and_name() {
    for raw in [
        "https://github.com/some-owner/some.repo_1",
        "https://www.github.com/some-owner/some.repo_1/?tab=readme-ov-file#usage",
        "https://github.com/some-owner/some.repo_1.git",
        "https://github.com/some-owner/some.repo_1/tree/main/docs",
    ] {
        reads_as(
            raw,
            Kind::Repository,
            "https://github.com/some-owner/some.repo_1",
        );
        assert_eq!(
            link(raw).place(),
            &Place::Repository {
                owner: "some-owner".to_owned(),
                name: "some.repo_1".to_owned()
            }
        );
    }
}

#[test]
fn every_other_public_link_is_web() {
    for raw in [
        "https://example.org/a/page?q=1",
        "http://example.org:80/",
        "https://example.org:443/",
        "http://example.org:443/",
        "https://example.org:80/",
        "https://8.8.8.8/",
        "https://github.com/some-owner/some-repo/issues/12",
        "https://github.com/some-owner/some-repo/pull/12",
        "https://github.com/some-owner/some-repo/blob/main/README.md",
        "https://github.com/some-owner",
        "https://github.com/orgs/some-owner",
        "https://gist.github.com/some-owner/0123456789abcdef",
        "https://www.instagram.com/some.account/",
        "https://www.instagram.com/reels/audio/123456/",
        "https://www.instagram.com/reel/not%20a%20code/",
        "https://www.youtube.com/@channel",
        "https://www.youtube.com/watch?v=tooshort",
        "https://www.youtube.com/watch?v=not.an.id.x",
        "https://arxiv.org/list/cs.AI/recent",
        "https://arxiv.org/abs/..%2f..%2fetc",
        "https://instagram.com.example.org/reel/DAbc_12-xyz/",
        "https://notyoutube.com/watch?v=dQw4w9WgXcQ",
    ] {
        assert_eq!(link(raw).kind(), Kind::Web, "{raw}");
        assert_eq!(link(raw).place(), &Place::Web, "{raw}");
    }
    reads_as(
        " https://Example.ORG./a/page?q=1#part\n",
        Kind::Web,
        "https://example.org/a/page?q=1",
    );
}

#[test]
fn a_link_keeps_its_words_as_given_and_its_host() {
    let reel = link(" https://instagram.com/reels/DAbc_12-xyz/?igsh=x ");
    assert_eq!(
        reel.given(),
        "https://instagram.com/reels/DAbc_12-xyz/?igsh=x"
    );
    assert_eq!(reel.host().as_str(), "www.instagram.com");
    assert_eq!(link("https://example.org/").host().as_str(), "example.org");
}

#[test]
fn what_is_no_web_link_is_refused() {
    for raw in [
        "",
        "   ",
        "not a link",
        "example.org/page",
        "ftp://example.org/",
        "file:///etc/passwd",
        "javascript:alert(1)",
        "data:text/plain,hi",
        "https://",
        "https://name@example.org/",
        "https://name:word@example.org/",
        "https://:word@example.org/",
        "https://example.org:8080/",
        "https://example.org/ https://example.net/",
        "https://example.org/a\nb",
        "https://example.org/a\u{1b}[31m",
        "https://example.org/a\u{202e}b",
        "--exec=sh",
    ] {
        assert_eq!(Link::parse(raw), Err(Failure::NotALink), "{raw:?}");
    }
}

#[test]
fn a_name_of_this_machine_or_a_private_network_is_refused() {
    for host in [
        "localhost",
        "app.localhost",
        "router",
        "printer.local",
        "db.internal",
        "nas.lan",
        "nas.home.arpa",
        "home.arpa",
    ] {
        private(&format!("http://{host}/page"), host);
        private(&format!("https://{}./", host.to_uppercase()), host);
    }
    assert_eq!(link("https://local.example.org/").kind(), Kind::Web);
    assert_eq!(link("https://notlocal.example/").kind(), Kind::Web);
}

#[test]
fn an_address_in_every_refused_range_is_refused() {
    for host in [
        "0.1.2.3",
        "10.1.2.3",
        "100.64.1.2",
        "127.0.0.1",
        "169.254.169.254",
        "172.16.1.2",
        "192.0.0.8",
        "192.0.2.1",
        "192.88.99.1",
        "192.168.1.1",
        "198.18.0.1",
        "198.51.100.1",
        "203.0.113.1",
        "224.0.0.1",
        "240.0.0.1",
        "255.255.255.255",
    ] {
        private(&format!("http://{host}/"), host);
    }
}

#[test]
fn an_odd_spelling_of_a_private_address_is_refused_as_that_address() {
    for raw in [
        "http://2130706433/",
        "http://0x7f.1/",
        "http://0177.0.0.1/",
        "http://127.1/",
        "http://127.0.0.1./",
        "http://%31%32%37.0.0.1/",
    ] {
        private(raw, "127.0.0.1");
    }
    private("http://[::1]/", "[::1]");
    private("http://[::ffff:8.8.8.8]/", "[::ffff:8.8.8.8]");
    private("http://[2001:4860:4860::8888]/", "[2001:4860:4860::8888]");
}

#[test]
fn a_host_is_read_alone_by_the_same_rules() {
    assert_eq!(
        Host::parse("Example.ORG.").map(|host| host.to_string()),
        Ok("example.org".to_owned())
    );
    assert_eq!(
        Host::parse("127.1").map_err(|failure| failure.to_string()),
        Err(refusal("127.0.0.1"))
    );
    for raw in ["", "a b.org", "example..org", "example.org:80", "a/b.org"] {
        assert_eq!(Host::parse(raw), Err(Failure::NotALink), "{raw:?}");
    }
}

#[test]
fn a_kind_is_written_as_the_specs_word() {
    for (kind, word) in [
        (Kind::Reel, "reel"),
        (Kind::Video, "video"),
        (Kind::Paper, "paper"),
        (Kind::Repository, "repository"),
        (Kind::Web, "web"),
    ] {
        assert_eq!(serde_json::to_value(kind).unwrap(), word);
        assert_eq!(kind.as_str(), word);
    }
}
