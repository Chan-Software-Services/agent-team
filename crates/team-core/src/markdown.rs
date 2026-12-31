const FENCE_MARKS: [(&str, char); 2] = [("```", '`'), ("~~~", '~')];

pub(crate) fn with_code_marked<'a>(
    lines: impl Iterator<Item = &'a str>,
) -> impl Iterator<Item = (&'a str, bool)> {
    let mut open = None;
    lines.map(move |line| {
        let is_code = open.is_some() || fence_of(line).is_some();
        open = open_after(open, line);
        (line, is_code)
    })
}

pub(crate) fn unclosed_fence<'a>(lines: impl Iterator<Item = &'a str>) -> Option<usize> {
    lines
        .enumerate()
        .fold((None, None), |(open, from), (at, line)| {
            let open = open_after(open, line);
            (open, open.and(from.or(Some(at))))
        })
        .1
}

fn fence_of(line: &str) -> Option<(&'static str, bool)> {
    let start = line.trim_start_matches(|letter: char| letter.is_ascii_whitespace());
    FENCE_MARKS
        .into_iter()
        .find(|(mark, _)| start.starts_with(mark))
        .map(|(mark, sign)| (mark, start.trim_start_matches(sign).contains(mark)))
}

fn open_after(open: Option<&'static str>, line: &str) -> Option<&'static str> {
    match (open, fence_of(line)) {
        (_, None | Some((_, true))) => open,
        (None, Some((mark, false))) => Some(mark),
        (Some(held), Some((mark, false))) => (held != mark).then_some(held),
    }
}
