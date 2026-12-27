use team_model::check::doc::StepRow;

fn names_a_task(cell: &str) -> bool {
    let bytes = cell.as_bytes();
    bytes.iter().enumerate().any(|(at, byte)| {
        *byte == b'T'
            && bytes.get(at + 1).is_some_and(u8::is_ascii_digit)
            && at
                .checked_sub(1)
                .and_then(|before| bytes.get(before))
                .is_none_or(|before| !before.is_ascii_alphanumeric())
    })
}

#[must_use]
pub fn step_state(rows: &[StepRow], text: &str) -> &'static str {
    let key = text
        .split_whitespace()
        .last()
        .unwrap_or_default()
        .to_lowercase();
    let landed = |row: &StepRow| names_a_task(&row.done_by);
    let whole = key.chars().all(|letter| letter.is_ascii_digit());
    let lettered: Vec<&StepRow> = rows
        .iter()
        .filter(|row| {
            let step = row.step.to_lowercase();
            whole
                && step.len() == key.len() + 1
                && step.starts_with(&key)
                && step.ends_with(|letter: char| letter.is_ascii_alphabetic())
        })
        .collect();
    if !lettered.is_empty() {
        return if lettered.iter().all(|row| landed(row)) {
            "landed"
        } else {
            "not landed"
        };
    }
    match rows.iter().find(|row| row.step.to_lowercase() == key) {
        Some(row) if landed(row) => "landed",
        Some(_) => "not landed",
        None => "unknown",
    }
}
