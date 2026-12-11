use team_fetch::link::{Host, Kind};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Reach {
    AnyPublicHost,
    Sites(&'static [&'static str]),
}

impl Reach {
    pub const TOOL_UPDATE: Self = Self::Sites(&[
        "api.github.com",
        "github.com",
        "release-assets.githubusercontent.com",
        "objects.githubusercontent.com",
    ]);

    #[must_use]
    pub fn of(kind: Kind) -> Self {
        match kind {
            Kind::Reel => Self::Sites(&["instagram.com", "cdninstagram.com", "fbcdn.net"]),
            Kind::Video => Self::Sites(&[
                "youtube.com",
                "youtu.be",
                "googlevideo.com",
                "ytimg.com",
                "youtubei.googleapis.com",
            ]),
            Kind::Repository => Self::Sites(&["api.github.com"]),
            Kind::Paper | Kind::Web => Self::AnyPublicHost,
        }
    }

    #[must_use]
    pub fn allows(self, host: &Host) -> bool {
        match self {
            Self::AnyPublicHost => true,
            Self::Sites(sites) => sites.iter().any(|site| {
                host.as_str()
                    .strip_suffix(site)
                    .is_some_and(|before| before.is_empty() || before.ends_with('.'))
            }),
        }
    }
}
