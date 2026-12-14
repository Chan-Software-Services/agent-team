use jiff::Timestamp;

const UTC_SECOND_LEN: usize = "2026-10-22T01:00:00Z".len();

#[must_use]
pub fn utc(text: &str) -> Option<Timestamp> {
    if text.len() != UTC_SECOND_LEN {
        return None;
    }
    text.parse::<Timestamp>()
        .ok()
        .filter(|time| time.subsec_nanosecond() == 0 && time.to_string() == text)
}

pub(crate) fn whole_second(seconds: i64) -> Timestamp {
    Timestamp::new(seconds, 0).unwrap_or_else(|_| {
        if seconds < 0 {
            Timestamp::MIN
        } else {
            last_second()
        }
    })
}

fn last_second() -> Timestamp {
    Timestamp::new(Timestamp::MAX.as_second(), 0).unwrap_or(Timestamp::MAX)
}
