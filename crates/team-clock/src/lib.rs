#![forbid(unsafe_code)]

pub mod clock;
pub mod contract;
pub mod fake;
pub mod schedule;
pub mod system;

pub use clock::{Clock, Deadline};
pub use fake::FakeClock;
pub use schedule::Schedule;
pub use system::SystemClock;

pub use jiff::Timestamp;
