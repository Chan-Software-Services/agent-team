// A crate that reads two covered files, one by an embed and one by a join on its directory.
pub const COVERED: &str = include_str!("../../../data/covered.json");
pub fn lib() -> std::path::PathBuf {
    std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../lib/x.jq")
}
// data/uncovered.json is named only in this comment.
