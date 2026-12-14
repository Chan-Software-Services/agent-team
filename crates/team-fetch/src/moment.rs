use std::fmt;
use std::time::Duration;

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
