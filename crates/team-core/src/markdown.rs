pub(crate) fn with_code_marked<'a>(
    lines: impl Iterator<Item = &'a str>,
) -> impl Iterator<Item = (&'a str, bool)> {
    let mut fenced = false;
    lines.map(move |line| {
        let start = line.trim_start_matches(|letter: char| letter.is_ascii_whitespace());
        if start.starts_with("```") || start.starts_with("~~~") {
            fenced = !fenced;
            (line, true)
        } else {
            (line, fenced)
        }
    })
}
