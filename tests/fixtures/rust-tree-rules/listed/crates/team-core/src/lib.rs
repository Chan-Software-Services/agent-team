#![forbid(unsafe_code)]

pub mod ledger;
pub mod near;

#[cfg(test)]
mod tests;

pub const SERVICE: &str = "GitHub";
