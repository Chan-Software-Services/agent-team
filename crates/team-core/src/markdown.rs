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

#[derive(Clone, Copy)]
struct Opener {
    sign: char,
    run: usize,
}

fn fence_of(line: &str) -> Option<(Opener, bool)> {
    let start = line.trim_start_matches(|letter: char| letter.is_ascii_whitespace());
    FENCE_MARKS
        .into_iter()
        .find(|(mark, _)| start.starts_with(mark))
        .map(|(mark, sign)| {
            let rest = start.trim_start_matches(sign);
            let run = start.len() - rest.len();
            (Opener { sign, run }, rest.contains(mark))
        })
}

fn closes(line: &str, opener: Opener) -> bool {
    let bare = line.trim_matches(|letter: char| letter.is_ascii_whitespace());
    bare.len() >= opener.run && bare.chars().all(|letter| letter == opener.sign)
}

fn open_after(open: Option<Opener>, line: &str) -> Option<Opener> {
    match open {
        Some(opener) => (!closes(line, opener)).then_some(opener),
        None => fence_of(line).and_then(|(opener, on_one_line)| (!on_one_line).then_some(opener)),
    }
}
