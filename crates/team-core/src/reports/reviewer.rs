use super::Fields;

pub fn events(kind: &str) -> Result<Vec<(&'static str, Fields)>, Vec<String>> {
    Err(vec![format!("the {kind} report is not built yet")])
}
