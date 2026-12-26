use std::path::Path;
use std::time::Duration;

use serde_json::Value;
use team_fetch::failure::Failure;
use team_fetch::link::{Kind, Link};
use team_fetch::record::{Image, MOST_PICTURES, Missing, Shows};

use crate::curl;
use crate::hosts::Reach;
use crate::stage::Runs;
use crate::still::Stills;
use crate::work;

pub(crate) const SOURCE: &str = "yt-dlp pictures";
const LIMIT: Duration = Duration::from_secs(60);
const MOST_BYTES: u64 = 20 * 1024 * 1024;
const REFERER: &str = "https://www.instagram.com/";
const SAFE: &str = "https://";

#[derive(Default)]
pub(crate) struct Pictures {
    pub(crate) images: Vec<Image>,
    pub(crate) missing: Vec<Missing>,
    pub(crate) failed: Option<Failure>,
}

impl Pictures {
    pub(crate) fn unread(count: usize) -> Self {
        Self {
            missing: (count > 0)
                .then_some(Missing::Pictures {
                    unread: count,
                    of: count,
                })
                .into_iter()
                .collect(),
            ..Self::default()
        }
    }

    pub(crate) fn read(
        stills: &[Value],
        runs: &mut Runs<'_>,
        decoder: &Stills<'_>,
    ) -> Result<Self, Failure> {
        let count = stills.len();
        let asked = count.min(MOST_PICTURES);
        let addresses = stills
            .iter()
            .take(asked)
            .map(address)
            .collect::<Result<Vec<_>, _>>()?;
        let mut images = Vec::new();
        let mut failed = None;
        for (place, address) in (1..).zip(addresses) {
            let Some(address) = address else { continue };
            match one(runs, decoder, place, &address)? {
                Had::Png(png) => images.push(Image {
                    png,
                    shows: Shows::Picture { place, of: count },
                }),
                Had::Nothing => {}
                Had::TurnedAway(why) => {
                    failed = Some(why);
                    break;
                }
            }
        }
        if images.is_empty() {
            return Ok(Self {
                failed,
                ..Self::unread(count)
            });
        }
        let unread = asked - images.len();
        let missing = (unread > 0)
            .then_some(Missing::Pictures { unread, of: count })
            .into_iter()
            .chain((count > asked).then_some(Missing::PictureLimit(count)))
            .collect();
        Ok(Self {
            images,
            missing,
            failed,
        })
    }
}

enum Had {
    Png(Vec<u8>),
    Nothing,
    TurnedAway(Failure),
}

fn address(still: &Value) -> Result<Option<Link>, Failure> {
    let copies = still.get("thumbnails").and_then(Value::as_array);
    let copies = copies
        .map_or(&[][..], Vec::as_slice)
        .iter()
        .filter_map(|copy| {
            let url = copy.get("url")?.as_str()?;
            let side = |name| copy.get(name).and_then(Value::as_u64);
            let area = side("width")
                .zip(side("height"))
                .map(|(w, h)| w.saturating_mul(h));
            Some((url, area))
        });
    let copies = copies.collect::<Vec<_>>();
    let sized = copies
        .iter()
        .filter_map(|(url, area)| Some((*url, (*area)?)));
    let largest = sized.max_by_key(|(_, area)| *area).map(|(url, _)| url);
    let Some(url) = largest.or_else(|| copies.last().map(|(url, _)| *url)) else {
        return Ok(None);
    };
    match Link::parse(url) {
        Err(why @ Failure::PrivateAddress { .. }) => Err(why),
        Err(_) => Ok(None),
        Ok(link) => Ok((link.address().starts_with(SAFE)
            && Reach::of(Kind::Reel).allows(link.host()))
        .then_some(link)),
    }
}

fn one(
    runs: &mut Runs<'_>,
    decoder: &Stills<'_>,
    place: usize,
    address: &Link,
) -> Result<Had, Failure> {
    let file = format!("picture-{place}");
    let most_bytes = MOST_BYTES.to_string();
    let stage = curl::stage(
        Reach::of(Kind::Reel),
        LIMIT,
        curl::AS_CHROME,
        [
            "--proto",
            "=https",
            "--max-filesize",
            &most_bytes,
            "--referer",
            REFERER,
            "--fail",
            "--output",
            &file,
            "--write-out",
            "%{http_code}",
            "--",
            address.address(),
        ],
    );
    let ran = runs.run(&stage)?;
    let status = String::from_utf8_lossy(&ran.output).trim().parse().ok();
    if let Some(why) = status.and_then(|status| turned_away(status, address)) {
        return Ok(Had::TurnedAway(why));
    }
    let fetched = ran.ended_well(&stage, address.host(), curl::NAME).is_ok()
        && status.is_some_and(|status| (200..300).contains(&status))
        && work::length(runs.work, Path::new(&file)).is_ok_and(|bytes| bytes <= MOST_BYTES);
    if !fetched {
        return Ok(Had::Nothing);
    }
    Ok(decoder.picture(&file)?.map_or(Had::Nothing, Had::Png))
}

fn turned_away(status: u16, address: &Link) -> Option<Failure> {
    match status {
        401 | 407 | 429 => curl::refusal(status, address.host()),
        _ => None,
    }
}
