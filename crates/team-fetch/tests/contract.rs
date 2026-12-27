#![cfg(test)]

use std::num::NonZeroUsize;

use serde_json::json;
use team_fetch::contract::{HOSTILE_TEXT, HOSTILE_TITLE, Scene, Subject};
use team_fetch::failure::Tool;
use team_fetch::fake::{Canned, FakeFetcher};
use team_fetch::fetcher::{Capability, Extent, Fetcher};
use team_fetch::link::{Kind, Link};
use team_fetch::moment::{Look, Moments};

const READER: Tool = Tool {
    name: "reader",
    installable: true,
};

struct Fake;

fn page(title: &str, text: &str) -> FakeFetcher {
    FakeFetcher::new(
        Kind::Web,
        Canned::Page {
            title: title.to_owned(),
            text: text.to_owned(),
        },
    )
}

impl Subject for Fake {
    type Fetcher = FakeFetcher;

    fn link() -> Link {
        Link::parse("https://example.org/a/page").unwrap()
    }

    fn fetcher(scene: Scene) -> FakeFetcher {
        match scene {
            Scene::Readable => page("A page", "Some words."),
            Scene::Empty => page("A page", " \u{200b}\n\t"),
            Scene::LoginWall => FakeFetcher::new(Kind::Web, Canned::LoginWall),
            Scene::PrivateAddress => FakeFetcher::new(Kind::Web, Canned::PrivateAddress),
            Scene::MissingTool => page("A page", "Some words.").without(READER),
            Scene::Hostile => page(HOSTILE_TITLE, HOSTILE_TEXT),
            Scene::Looked | Scene::Changed => page("A page", "Some words."),
        }
    }

    fn arguments(fetcher: &FakeFetcher) -> Vec<String> {
        fetcher.arguments()
    }
}

team_fetch::contract_suite!(Fake);

mod with_a_video {
    use team_fetch::contract::{HOSTILE_TEXT, HOSTILE_TITLE, Scene, Subject};
    use team_fetch::fake::{Canned, FakeFetcher};
    use team_fetch::link::{Kind, Link};

    use super::READER;

    struct FakeReel;

    fn reel(title: &str, text: &str) -> FakeFetcher {
        let canned = Canned::Page {
            title: title.to_owned(),
            text: text.to_owned(),
        };
        FakeFetcher::new(Kind::Reel, canned)
    }

    impl Subject for FakeReel {
        type Fetcher = FakeFetcher;

        fn link() -> Link {
            Link::parse("https://www.instagram.com/reel/Cinvented01/").unwrap()
        }

        fn fetcher(scene: Scene) -> FakeFetcher {
            match scene {
                Scene::Readable | Scene::Looked | Scene::Changed => reel("A reel", "Some words."),
                Scene::Empty => reel("A reel", " \u{200b}\n\t"),
                Scene::LoginWall => FakeFetcher::new(Kind::Reel, Canned::LoginWall),
                Scene::PrivateAddress => FakeFetcher::new(Kind::Reel, Canned::PrivateAddress),
                Scene::MissingTool => reel("A reel", "Some words.").without(READER),
                Scene::Hostile => reel(HOSTILE_TITLE, HOSTILE_TEXT),
            }
        }

        fn arguments(fetcher: &FakeFetcher) -> Vec<String> {
            fetcher.arguments()
        }
    }

    team_fetch::contract_suite!(FakeReel);
}

struct UnlookableReel;

impl Subject for UnlookableReel {
    type Fetcher = FakeFetcher;

    fn link() -> Link {
        Link::parse("https://www.instagram.com/reel/Cinvented01/").unwrap()
    }

    fn fetcher(_scene: Scene) -> FakeFetcher {
        FakeFetcher::new(Kind::Reel, Canned::LoginWall)
    }

    fn arguments(fetcher: &FakeFetcher) -> Vec<String> {
        fetcher.arguments()
    }
}

#[test]
#[should_panic(expected = "a look of a video succeeds")]
fn the_suite_fails_a_kind_with_a_video_whose_look_fails() {
    team_fetch::contract::a_look_of_a_video_succeeds_and_a_kind_with_no_video_refuses_it::<
        UnlookableReel,
    >();
}

#[test]
fn a_canned_reel_is_looked_at_with_an_image_a_moment() {
    let fetcher = FakeFetcher::new(
        Kind::Reel,
        Canned::Page {
            title: "A reel".to_owned(),
            text: "Some words.".to_owned(),
        },
    );
    let link = Link::parse("https://www.instagram.com/reel/Cinvented01/").unwrap();
    let look = Look::At(Moments::parse("0:47,0:12").unwrap());
    let fetched = fetcher.look(&link, NonZeroUsize::MIN, &look).unwrap();
    assert_eq!(fetched.text.as_str(), "Frames at:\n0:12\n0:47");
    let shown = fetched.images.iter().map(|image| image.shows.to_string());
    assert_eq!(
        shown.collect::<Vec<_>>(),
        ["frame at 0:12", "frame at 0:47"]
    );
}

#[test]
fn a_canned_reels_picture_changes_at_its_start_alone_and_gives_no_image() {
    let fetcher = FakeFetcher::new(
        Kind::Reel,
        Canned::Page {
            title: "A reel".to_owned(),
            text: "Some words.".to_owned(),
        },
    );
    let link = Link::parse("https://www.instagram.com/reel/Cinvented01/").unwrap();
    let fetched = fetcher
        .look(&link, NonZeroUsize::MIN, &Look::Changes)
        .unwrap();
    assert_eq!(fetched.text.as_str(), "The picture changes at:\n0:00");
    assert_eq!(fetched.source, "canned changes");
    assert_eq!(fetched.images, []);
}

#[test]
fn a_canned_page_is_fetched_whole() {
    let fetcher = page("A \npage", "Some words.  \n\n\n\nMore.");
    let fetched = fetcher.fetch(&Fake::link()).unwrap();
    assert_eq!(fetched.title.unwrap().as_str(), "A page");
    assert_eq!(fetched.text.as_str(), "Some words.\n\nMore.");
    assert_eq!(fetched.kind, Kind::Web);
    assert_eq!(fetched.hosts, [Fake::link().host().clone()]);
    assert_eq!(fetcher.arguments(), ["https://example.org/a/page"]);
}

#[test]
fn a_capability_is_written_with_what_is_missing() {
    let capability = Capability {
        extent: Extent::CaptionAlone,
        missing: vec![READER],
    };
    assert_eq!(
        serde_json::to_value(&capability).unwrap(),
        json!({
            "extent": "caption_alone",
            "missing": [{ "name": "reader", "installable": true }]
        })
    );
}
