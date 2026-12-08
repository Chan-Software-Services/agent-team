pub const LIMIT: usize = 2000;

#[must_use]
pub fn parts(text: &str, limit: usize) -> Vec<String> {
    let trimmed = text.trim_end();
    if trimmed.is_empty() {
        return Vec::new();
    }
    let mut rest: Vec<char> = trimmed.chars().collect();
    let mut found = Vec::new();
    loop {
        if rest.len() <= limit {
            found.push(rest.iter().collect());
            return found;
        }
        let half = limit / 2;
        let cut = match (
            last_at(&rest, &['\n', '\n'], limit),
            last_at(&rest, &['\n'], limit),
            last_at(&rest, &[' '], limit),
        ) {
            (Some(para), _, _) if para > half => para,
            (_, Some(line), _) if line > half => line,
            (_, _, Some(space)) if space > 0 => space,
            _ => limit,
        };
        found.push(rest[..cut].iter().collect());
        let next = rest[cut..]
            .iter()
            .position(|character| *character != '\n')
            .map_or(rest.len(), |skipped| cut + skipped);
        rest.drain(..next);
        if rest.is_empty() {
            return found;
        }
    }
}

fn last_at(text: &[char], pattern: &[char], from: usize) -> Option<usize> {
    let highest = from.min(text.len().checked_sub(pattern.len())?);
    (0..=highest)
        .rev()
        .find(|start| text[*start..*start + pattern.len()] == *pattern)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_short_text_is_one_part_its_trailing_space_dropped() {
        assert_eq!(parts("hello\n\n  \n", LIMIT), vec!["hello".to_owned()]);
        assert!(parts(" \n\t\n", LIMIT).is_empty());
    }

    #[test]
    fn a_long_text_cuts_at_the_last_paragraph_break_past_half_the_limit() {
        let first = "a".repeat(1500);
        let text = format!("{first}\n\nb b\n{}", "c".repeat(600));
        let found = parts(&text, LIMIT);
        assert_eq!(found, vec![first, format!("b b\n{}", "c".repeat(600))]);
    }

    #[test]
    fn a_paragraph_break_before_half_gives_way_to_a_line_break_past_it() {
        let text = format!(
            "{}\n\n{}\n{}",
            "a".repeat(10),
            "b".repeat(1500),
            "c".repeat(600)
        );
        let found = parts(&text, LIMIT);
        assert_eq!(found.len(), 2);
        assert_eq!(
            found[0],
            format!("{}\n\n{}", "a".repeat(10), "b".repeat(1500))
        );
        assert_eq!(found[1], "c".repeat(600));
    }

    #[test]
    fn with_no_break_past_half_it_cuts_at_the_last_space_else_at_the_limit() {
        let text = format!("{} {}", "a".repeat(100), "b".repeat(2500));
        let found = parts(&text, LIMIT);
        assert_eq!(found[0], "a".repeat(100));
        assert_eq!(found[1], format!(" {}", "b".repeat(LIMIT - 1)));
        assert_eq!(found[2], "b".repeat(501));
        let found = parts(&"é".repeat(4100), LIMIT);
        assert_eq!(
            found
                .iter()
                .map(|part| part.chars().count())
                .collect::<Vec<_>>(),
            vec![2000, 2000, 100]
        );
    }

    #[test]
    fn the_space_at_a_cut_stays_on_the_next_part_and_line_breaks_at_a_cut_are_dropped() {
        let text = format!("{} {}", "a".repeat(1500), "b".repeat(600));
        assert_eq!(
            parts(&text, LIMIT),
            vec!["a".repeat(1500), format!(" {}", "b".repeat(600))]
        );
        let text = format!("{}\n\n\n\n{}", "a".repeat(1500), "b".repeat(600));
        assert_eq!(
            parts(&text, LIMIT),
            vec![format!("{}\n\n", "a".repeat(1500)), "b".repeat(600)]
        );
    }
}
