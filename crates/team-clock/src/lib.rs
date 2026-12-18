#![forbid(unsafe_code)]

pub mod clock;
#[cfg(feature = "contract-suite")]
pub mod contract;
pub mod fake;
pub mod schedule;
pub mod system;
pub mod zone;

pub use clock::{Clock, Deadline};
pub use fake::FakeClock;
pub use schedule::Schedule;
pub use system::SystemClock;

pub use jiff::Timestamp;
