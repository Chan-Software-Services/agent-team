const MICROS_PER_SECOND: i64 = 1_000_000;
const MICROS_PER_DAY: i64 = 86_400 * MICROS_PER_SECOND;

struct Cursor<'text> {
    bytes: &'text [u8],
    at: usize,
}

impl Cursor<'_> {
    fn next(&self) -> Option<u8> {
        self.bytes.get(self.at).copied()
    }

    fn take(&mut self, byte: u8) -> bool {
        let taken = self.next() == Some(byte);
        if taken {
            self.at += 1;
        }
        taken
    }

    fn digits(&mut self, count: usize) -> Option<u32> {
        let digits = self.bytes.get(self.at..self.at + count)?;
        if !digits.iter().all(u8::is_ascii_digit) {
            return None;
        }
        self.at += count;
        Some(
            digits
                .iter()
                .fold(0, |value, digit| value * 10 + u32::from(digit - b'0')),
        )
    }

    fn done(&self) -> bool {
        self.at == self.bytes.len()
    }
}

fn days_in_month(year: u32, month: u32) -> u32 {
    let leap = year.is_multiple_of(4) && (!year.is_multiple_of(100) || year.is_multiple_of(400));
    match month {
        2 if leap => 29,
        2 => 28,
        4 | 6 | 9 | 11 => 30,
        _ => 31,
    }
}

fn days_from_civil(year: u32, month: u32, day: u32) -> i64 {
    let year = i64::from(year) - i64::from(month <= 2);
    let era = year.div_euclid(400);
    let of_era = year - era * 400;
    let month = i64::from(month);
    let shifted = if month > 2 { month - 3 } else { month + 9 };
    let of_year = (153 * shifted + 2) / 5 + i64::from(day) - 1;
    let of_era_days = of_era * 365 + of_era / 4 - of_era / 100 + of_year;
    era * 146_097 + of_era_days - 719_468
}

fn date(cursor: &mut Cursor<'_>) -> Option<i64> {
    let year = cursor.digits(4)?;
    if !cursor.take(b'-') {
        return None;
    }
    let month = cursor.digits(2)?;
    if !cursor.take(b'-') {
        return None;
    }
    let day = cursor.digits(2)?;
    let valid =
        year >= 1 && (1..=12).contains(&month) && (1..=days_in_month(year, month)).contains(&day);
    valid.then(|| days_from_civil(year, month, day))
}

fn clock(cursor: &mut Cursor<'_>, stops: &[u8]) -> Option<i64> {
    let hour = cursor.digits(2)?;
    let mut parts = [hour, 0, 0];
    let mut separated = None;
    let mut fraction = 0;
    for part in parts.iter_mut().skip(1) {
        if cursor.done() || cursor.next().is_some_and(|byte| stops.contains(&byte)) {
            break;
        }
        let colon = cursor.take(b':');
        if *separated.get_or_insert(colon) != colon {
            return None;
        }
        *part = cursor.digits(2)?;
    }
    if cursor
        .next()
        .is_some_and(|byte| byte == b'.' || byte == b',')
    {
        cursor.at += 1;
        let start = cursor.at;
        while cursor.next().is_some_and(|byte| byte.is_ascii_digit()) {
            cursor.at += 1;
        }
        let digits = cursor.bytes.get(start..cursor.at)?;
        let kept = digits.get(..6).unwrap_or(digits);
        let micros = kept
            .iter()
            .fold(0_u32, |value, digit| value * 10 + u32::from(digit - b'0'));
        let scale = 10_u32.pow(u32::try_from(6 - kept.len()).ok()?);
        fraction = i64::from(micros * scale);
    }
    let [hour, minute, second] = parts;
    (hour < 24 && minute < 60 && second < 60)
        .then(|| i64::from(hour * 3600 + minute * 60 + second) * MICROS_PER_SECOND + fraction)
}

fn offset(cursor: &mut Cursor<'_>) -> Option<i64> {
    let sign = match cursor.next() {
        None => return Some(0),
        Some(b'Z') => {
            cursor.at += 1;
            return cursor.done().then_some(0);
        }
        Some(b'+') => 1,
        Some(b'-') => -1,
        Some(_) => return None,
    };
    cursor.at += 1;
    let length = clock(cursor, &[])?;
    (cursor.done() && length < MICROS_PER_DAY).then_some(sign * length)
}

#[must_use]
pub fn epoch_seconds(text: &str) -> Option<f64> {
    let mut cursor = Cursor {
        bytes: text.as_bytes(),
        at: 0,
    };
    let days = date(&mut cursor)?;
    let mut micros = 0;
    if !cursor.done() {
        let separator = text.get(cursor.at..)?.chars().next()?;
        cursor.at += separator.len_utf8();
        micros = clock(&mut cursor, b"Z+-")?;
    }
    let offset = offset(&mut cursor)?;
    let total = days * MICROS_PER_DAY + micros - offset;
    Some(total as f64 / MICROS_PER_SECOND as f64)
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        clippy::panic,
        reason = "a failed expectation is the test's report"
    )]

    use super::epoch_seconds;

    #[test]
    fn claude_codes_timestamps_are_read_to_the_millisecond() {
        assert_eq!(epoch_seconds("1970-01-01T00:00:00.000Z"), Some(0.0));
        assert_eq!(
            epoch_seconds("2026-12-03T23:59:59.999Z"),
            Some(1_796_342_399.999)
        );
        assert_eq!(
            epoch_seconds("2000-02-29T00:00:00.123Z"),
            Some(951_782_400.123)
        );
    }

    #[test]
    fn the_forms_pythons_fromisoformat_reads_are_read() {
        let cases = [
            ("2026-12-03", 1_796_256_000.0),
            ("2026-12-03T10", 1_796_292_000.0),
            ("2026-12-03T10:30", 1_796_293_800.0),
            ("2026-12-03 10:30:15", 1_796_293_815.0),
            ("2026-12-03x103015", 1_796_293_815.0),
            ("2026-12-03T10:30:15,5", 1_796_293_815.5),
            ("2026-12-03T10:30:15.1234567", 1_796_293_815.123_456),
            ("2026-12-03T10:30:15+02:00", 1_796_286_615.0),
            ("2026-12-03T10:30:15-0130", 1_796_299_215.0),
            ("2026-12-03T10:30:15+01:00:30.5", 1_796_290_184.5),
            ("2026-12-03T10:30:15Z", 1_796_293_815.0),
            ("2026-12-03T10:30:15.Z", 1_796_293_815.0),
            ("0001-01-01T00:00:00Z", -62_135_596_800.0),
        ];
        for (text, seconds) in cases {
            assert_eq!(epoch_seconds(text), Some(seconds), "{text}");
        }
    }

    #[test]
    fn a_timestamp_that_is_not_a_real_time_is_not_read() {
        for text in [
            "",
            "yesterday",
            "2026-13-01T00:00:00Z",
            "2026-02-29T00:00:00Z",
            "0000-01-01T00:00:00Z",
            "2026-12-03T24:00:00Z",
            "2026-12-03T10:60:00Z",
            "2026-12-03T10:30:60Z",
            "2026-12-03T10:3015Z",
            "2026-12-03T10:30:15Zjunk",
            "2026-12-03T10:30:15+24:00",
            "2026-12-03T10:30:15 junk",
            "2026-12-03T",
            "26-12-03T10:30:15Z",
        ] {
            assert_eq!(epoch_seconds(text), None, "{text}");
        }
    }
}
