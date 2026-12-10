use std::fmt;

use serde::{Serialize, Serializer};
use url::Url;

use crate::address;
use crate::failure::Failure;
use crate::text::is_dropped;

const LONGEST_HOST: usize = 253;
const PRIVATE_SUFFIXES: &[&str] = &["localhost", "local", "internal", "lan", "home.arpa"];
const GITHUBS_OWN_PAGES: &[&str] = &[
    "about",
    "apps",
    "collections",
    "contact",
    "customer-stories",
    "enterprise",
    "explore",
    "features",
    "marketplace",
    "notifications",
    "orgs",
    "pricing",
    "resources",
    "search",
    "security",
    "settings",
    "site",
    "solutions",
    "sponsors",
    "stars",
    "topics",
    "trending",
    "users",
];

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Kind {
    Reel,
    Video,
    Paper,
    Repository,
    Web,
}

impl Kind {
    pub const ALL: &[Kind] = &[
        Kind::Reel,
        Kind::Video,
        Kind::Paper,
        Kind::Repository,
        Kind::Web,
    ];

    #[must_use]
    pub fn as_str(self) -> &'static str {
        match self {
            Kind::Reel => "reel",
            Kind::Video => "video",
            Kind::Paper => "paper",
            Kind::Repository => "repository",
            Kind::Web => "web",
        }
    }

    #[must_use]
    pub(crate) fn noun(self) -> &'static str {
        match self {
            Kind::Web => "web page",
            Kind::Reel | Kind::Video | Kind::Paper | Kind::Repository => self.as_str(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct Host(String);

impl Host {
    pub fn parse(raw: &str) -> Result<Self, Failure> {
        let host = url::Host::parse(raw).map_err(|_| Failure::NotALink)?;
        Self::checked(&host)
    }

    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }

    fn checked<S: AsRef<str>>(host: &url::Host<S>) -> Result<Self, Failure> {
        let (host, is_public) = match host {
            url::Host::Ipv4(ip) => (Self(ip.to_string()), address::is_public(*ip)),
            url::Host::Ipv6(ip) => (Self(format!("[{ip}]")), false),
            url::Host::Domain(name) => {
                let name = name.as_ref();
                let name = name.strip_suffix('.').unwrap_or(name);
                if !is_spelled_as_a_name(name) {
                    return Err(Failure::NotALink);
                }
                (Self(name.to_owned()), is_public_name(name))
            }
        };
        if is_public {
            Ok(host)
        } else {
            Err(Failure::PrivateAddress { host })
        }
    }

    fn site(&self) -> &str {
        ["www.", "m."]
            .iter()
            .find_map(|prefix| self.0.strip_prefix(prefix))
            .unwrap_or(&self.0)
    }
}

impl fmt::Display for Host {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(&self.0)
    }
}

impl Serialize for Host {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.serialize_str(&self.0)
    }
}

fn is_spelled_as_a_name(name: &str) -> bool {
    name.len() <= LONGEST_HOST
        && name.split('.').all(|label| {
            !label.is_empty()
                && label
                    .bytes()
                    .all(|byte| matches!(byte, b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_'))
        })
}

fn is_public_name(name: &str) -> bool {
    name.contains('.')
        && !PRIVATE_SUFFIXES.iter().any(|suffix| {
            name.strip_suffix(suffix)
                .is_some_and(|before| before.is_empty() || before.ends_with('.'))
        })
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Place {
    Reel { code: String },
    ReelShare,
    Video { id: String },
    Arxiv { id: String },
    Doi,
    Repository { owner: String, name: String },
    Web,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Link {
    given: String,
    address: String,
    host: Host,
    place: Place,
}

impl Link {
    pub fn parse(raw: &str) -> Result<Self, Failure> {
        let given = raw.trim();
        if given
            .chars()
            .any(|one| one.is_whitespace() || is_dropped(one))
        {
            return Err(Failure::NotALink);
        }
        let mut url = Url::parse(given).map_err(|_| Failure::NotALink)?;
        let is_web = matches!(url.scheme(), "http" | "https")
            && url.username().is_empty()
            && url.password().is_none()
            && matches!(url.port(), None | Some(80 | 443));
        if !is_web {
            return Err(Failure::NotALink);
        }
        let host = Host::checked(&url.host().ok_or(Failure::NotALink)?)?;
        url.set_host(Some(host.as_str()))
            .map_err(|_| Failure::NotALink)?;
        url.set_fragment(None);

        let (place, host, address) = match known(&host, &url) {
            Some(known) => (
                known.place,
                Host(known.host.to_owned()),
                format!("https://{}{}", known.host, known.path),
            ),
            None => (Place::Web, host, url.into()),
        };
        Ok(Self {
            given: given.to_owned(),
            address,
            host,
            place,
        })
    }

    #[must_use]
    pub fn given(&self) -> &str {
        &self.given
    }

    #[must_use]
    pub fn address(&self) -> &str {
        &self.address
    }

    #[must_use]
    pub fn host(&self) -> &Host {
        &self.host
    }

    #[must_use]
    pub fn place(&self) -> &Place {
        &self.place
    }

    #[must_use]
    pub fn kind(&self) -> Kind {
        match self.place {
            Place::Reel { .. } | Place::ReelShare => Kind::Reel,
            Place::Video { .. } => Kind::Video,
            Place::Arxiv { .. } | Place::Doi => Kind::Paper,
            Place::Repository { .. } => Kind::Repository,
            Place::Web => Kind::Web,
        }
    }
}

struct Known {
    place: Place,
    host: &'static str,
    path: String,
}

fn known(host: &Host, url: &Url) -> Option<Known> {
    let segments = url
        .path_segments()?
        .filter(|segment| !segment.is_empty())
        .collect::<Vec<_>>();
    match host.site() {
        "instagram.com" => instagram(&segments),
        "youtube.com" => youtube(&segments, url),
        "youtu.be" => match segments[..] {
            [id] => video(id),
            _ => None,
        },
        "arxiv.org" => arxiv(&segments),
        "doi.org" | "dx.doi.org" => doi(url.path()),
        "github.com" => repository(&segments),
        _ => None,
    }
}

fn instagram(segments: &[&str]) -> Option<Known> {
    const HOST: &str = "www.instagram.com";
    if let ["share", shared @ ..] = segments {
        let is_shared = matches!(shared.len(), 1 | 2) && shared.iter().all(|part| is_code(part));
        return is_shared.then(|| Known {
            place: Place::ReelShare,
            host: HOST,
            path: format!("/share/{}/", shared.join("/")),
        });
    }
    let ([form, code] | [_, form, code]) = segments else {
        return None;
    };
    let form = match *form {
        "reel" | "reels" => "reel",
        "p" => "p",
        "tv" => "tv",
        _ => return None,
    };
    is_code(code).then(|| Known {
        place: Place::Reel {
            code: (*code).to_owned(),
        },
        host: HOST,
        path: format!("/{form}/{code}/"),
    })
}

fn youtube(segments: &[&str], url: &Url) -> Option<Known> {
    match segments {
        ["watch"] => {
            let (_, id) = url.query_pairs().find(|(name, _)| name == "v")?;
            video(&id)
        }
        ["shorts" | "live", id] => video(id),
        _ => None,
    }
}

fn video(id: &str) -> Option<Known> {
    (id.len() == 11 && is_code(id)).then(|| Known {
        place: Place::Video { id: id.to_owned() },
        host: "www.youtube.com",
        path: format!("/watch?v={id}"),
    })
}

fn arxiv(segments: &[&str]) -> Option<Known> {
    let ["abs" | "pdf" | "html", id @ ..] = segments else {
        return None;
    };
    let id = id.join("/");
    let id = id.strip_suffix(".pdf").unwrap_or(&id);
    is_arxiv_id(id).then(|| Known {
        place: Place::Arxiv { id: id.to_owned() },
        host: "arxiv.org",
        path: format!("/abs/{id}"),
    })
}

fn is_arxiv_id(id: &str) -> bool {
    let number = match id.rsplit_once('v') {
        Some((number, version)) if is_digits(version, 1..=3) => number,
        _ => id,
    };
    if let Some((month, paper)) = number.split_once('.')
        && is_digits(month, 4..=4)
    {
        return is_digits(paper, 4..=5);
    }
    let Some((archive, paper)) = number.split_once('/') else {
        return false;
    };
    let (archive, subject) = archive.split_once('.').unwrap_or((archive, "AA"));
    is_digits(paper, 7..=7)
        && (2..=10).contains(&archive.len())
        && archive
            .bytes()
            .all(|byte| byte == b'-' || byte.is_ascii_lowercase())
        && subject.len() == 2
        && subject.bytes().all(|byte| byte.is_ascii_uppercase())
}

fn doi(path: &str) -> Option<Known> {
    path.starts_with("/10.").then(|| Known {
        place: Place::Doi,
        host: "doi.org",
        path: path.to_owned(),
    })
}

fn repository(segments: &[&str]) -> Option<Known> {
    let ([owner, name] | [owner, name, "tree", ..]) = segments else {
        return None;
    };
    let name = name.strip_suffix(".git").unwrap_or(name);
    let is_owner = (1..=39).contains(&owner.len())
        && owner
            .bytes()
            .all(|byte| byte == b'-' || byte.is_ascii_alphanumeric())
        && !owner.starts_with('-')
        && !GITHUBS_OWN_PAGES.contains(&owner.to_ascii_lowercase().as_str());
    let is_name = (1..=100).contains(&name.len())
        && !matches!(name, "." | "..")
        && name
            .bytes()
            .all(|byte| matches!(byte, b'-' | b'_' | b'.') || byte.is_ascii_alphanumeric());
    (is_owner && is_name).then(|| Known {
        place: Place::Repository {
            owner: (*owner).to_owned(),
            name: name.to_owned(),
        },
        host: "github.com",
        path: format!("/{owner}/{name}"),
    })
}

fn is_code(text: &str) -> bool {
    (1..=64).contains(&text.len())
        && text
            .bytes()
            .all(|byte| matches!(byte, b'-' | b'_') || byte.is_ascii_alphanumeric())
}

fn is_digits(text: &str, lengths: std::ops::RangeInclusive<usize>) -> bool {
    lengths.contains(&text.len()) && text.bytes().all(|byte| byte.is_ascii_digit())
}
