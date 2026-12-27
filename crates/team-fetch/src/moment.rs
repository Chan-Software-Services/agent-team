use std::fmt;
use std::str::FromStr;
use std::time::Duration;

use serde::{Serialize, Serializer};

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct Moment(u64);

impl Moment {
    #[must_use]
    pub const fn from_second(second: u64) -> Self {
        Self(second)
    }

    #[must_use]
    pub const fn down_from(duration: Duration) -> Self {
        Self(duration.as_secs())
    }

    #[must_use]
    pub const fn second(self) -> u64 {
        self.0
    }
}

impl fmt::Display for Moment {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        let (hours, minutes, seconds) = (self.0 / 3600, self.0 / 60 % 60, self.0 % 60);
        if hours == 0 {
            write!(formatter, "{minutes}:{seconds:02}")
        } else {
            write!(formatter, "{hours}:{minutes:02}:{seconds:02}")
        }
    }
}

impl FromStr for Moment {
    type Err = Malformed;

    fn from_str(spelling: &str) -> Result<Self, Malformed> {
        read(spelling).map(Self).ok_or(Malformed)
    }
}

fn read(spelling: &str) -> Option<u64> {
    let parts = spelling.split(':').collect::<Vec<_>>();
    match parts[..] {
        [minutes, seconds] => {
            let minutes = digits(minutes, 1..=2).filter(|minutes| *minutes < 60);
            Some(minutes? * 60 + sixty(seconds)?)
        }
        [hours, minutes, seconds] => {
            let hours = digits(hours, 1..=usize::MAX).filter(|_| !hours.starts_with('0'));
            hours?
                .checked_mul(3600)?
                .checked_add(sixty(minutes)? * 60 + sixty(seconds)?)
        }
        _ => None,
    }
}

fn sixty(part: &str) -> Option<u64> {
    digits(part, 2..=2).filter(|value| *value < 60)
}

fn digits(part: &str, length: std::ops::RangeInclusive<usize>) -> Option<u64> {
    let digits = length.contains(&part.len()) && part.bytes().all(|byte| byte.is_ascii_digit());
    if digits { part.parse().ok() } else { None }
}

impl Serialize for Moment {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.collect_str(self)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Moments(Vec<Moment>);

impl Moments {
    pub const MOST: usize = 10;

    pub fn parse(list: &str) -> Result<Self, Malformed> {
        let mut moments = list
            .split(',')
            .map(str::parse)
            .collect::<Result<Vec<Moment>, _>>()?;
        moments.sort_unstable();
        moments.dedup();
        if moments.len() > Self::MOST {
            return Err(Malformed);
        }
        Ok(Self(moments))
    }

    pub fn iter(&self) -> impl Iterator<Item = Moment> + '_ {
        self.0.iter().copied()
    }
}

impl FromStr for Moments {
    type Err = Malformed;

    fn from_str(list: &str) -> Result<Self, Malformed> {
        Self::parse(list)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Malformed;

impl fmt::Display for Malformed {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str("give 1 to 10 times, as 0:12,1:04:30")
    }
}

impl std::error::Error for Malformed {}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Look {
    At(Moments),
    Changes,
}
