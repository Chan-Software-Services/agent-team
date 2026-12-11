#![cfg(test)]

use serde_json::json;
use team_fetch::contract::{HOSTILE_TEXT, HOSTILE_TITLE, Scene, Subject};
use team_fetch::failure::Tool;
use team_fetch::fake::{Canned, FakeFetcher};
use team_fetch::fetcher::{Capability, Extent, Fetcher};
use team_fetch::link::{Kind, Link};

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
        }
    }

    fn arguments(fetcher: &FakeFetcher) -> Vec<String> {
        fetcher.arguments()
    }
}

team_fetch::contract_suite!(Fake);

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
