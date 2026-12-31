#![forbid(unsafe_code)]

pub mod approval;
pub mod bodies;
pub mod consults;
pub mod conversations;
pub mod door;
pub mod door_act;
pub mod door_post;
pub mod effects;
pub mod fence;
pub mod findings;
pub mod held;
pub mod items;
pub mod lease;
pub mod ledger;
mod markdown;
pub mod memory;
pub mod notice;
pub mod numbers;
pub mod preferences;
pub mod proposing;
pub mod queue;
pub mod replay;
pub mod reports;
pub mod screens;
pub mod sessions;
pub mod settings;
pub mod uptake;
pub mod words;
pub mod writer;

#[must_use]
pub fn version() -> &'static str {
    env!("CARGO_PKG_VERSION")
}

#[cfg(test)]
mod tests {
    use super::version;

    #[test]
    fn version_is_the_package_version() {
        assert_eq!(version(), "0.1.0");
    }
}
