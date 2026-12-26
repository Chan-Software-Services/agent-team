use jiff::Timestamp;
use jiff::civil::{Date, DateTime, Time};
use jiff::tz::{AmbiguousOffset, TimeZone};
use team_model::error::{ClockReason, Error};

const DAYS_SEARCHED: usize = 4;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Schedule {
    pub zone: TimeZone,
    pub times: Vec<Time>,
}

impl Schedule {
    pub fn parse(zone: &str, times: &[&str]) -> Result<Self, Error> {
        let zone = TimeZone::get(zone)
            .map_err(|_| Error::from(ClockReason::UnknownTimeZone(zone.to_owned())))?;
        let mut parsed = times
            .iter()
            .map(|text| parse_time(text))
            .collect::<Result<Vec<Time>, Error>>()?;
        if parsed.is_empty() {
            return Err(Error::from(ClockReason::EmptySchedule));
        }
        parsed.sort();
        parsed.dedup();
        Ok(Self {
            zone,
            times: parsed,
        })
    }

    #[must_use]
    pub fn next_after(&self, at: Timestamp) -> Option<Timestamp> {
        let today = self.zone.to_datetime(at).date();
        let mut day = today.yesterday().unwrap_or(today);
        let mut next: Option<Timestamp> = None;
        for _ in 0..DAYS_SEARCHED {
            for time in &self.times {
                let candidate = self.instant(day, *time).filter(|instant| *instant > at);
                next = match (next, candidate) {
                    (Some(found), Some(instant)) => Some(found.min(instant)),
                    (found, None) => found,
                    (None, instant) => instant,
                };
            }
            match day.tomorrow() {
                Ok(tomorrow) => day = tomorrow,
                Err(_) => break,
            }
        }
        next
    }

    fn instant(&self, day: Date, time: Time) -> Option<Timestamp> {
        let local: DateTime = day.to_datetime(time);
        let ambiguous = self.zone.to_ambiguous_timestamp(local);
        match ambiguous.offset() {
            AmbiguousOffset::Unambiguous { .. } | AmbiguousOffset::Fold { .. } => {
                ambiguous.earlier().ok()
            }
            AmbiguousOffset::Gap { after, .. } => {
                let before_the_gap_ends = after.to_timestamp(local).ok()?;
                self.zone
                    .following(before_the_gap_ends)
                    .next()
                    .map(|transition| transition.timestamp())
            }
        }
    }
}

fn parse_time(text: &str) -> Result<Time, Error> {
    let invalid = || Error::from(ClockReason::InvalidScheduleTime(text.to_owned()));
    let (hour, minute) = text.split_once(':').ok_or_else(invalid)?;
    let two_digits = |part: &str| part.len() == 2 && part.bytes().all(|byte| byte.is_ascii_digit());
    if !two_digits(hour) || !two_digits(minute) {
        return Err(invalid());
    }
    let hour: i8 = hour.parse().map_err(|_| invalid())?;
    let minute: i8 = minute.parse().map_err(|_| invalid())?;
    Time::new(hour, minute, 0, 0).map_err(|_| invalid())
}
