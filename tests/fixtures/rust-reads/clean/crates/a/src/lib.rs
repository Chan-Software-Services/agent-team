// A crate that reads a covered file two ways.
pub const COVERED: &str = include_str!("../../../data/covered.json");
pub fn lib() -> std::path::PathBuf {
    std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../lib/x.jq")
}
// data/uncovered.json is named only in this comment.
