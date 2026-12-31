use std::cmp::Reverse;
use std::collections::BTreeSet;

const MOST_SHOWN: usize = 3;
const WIDEST_PHONE: u32 = 640;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Layout {
    SideBySide,
    Stacked,
}

impl Layout {
    #[must_use]
    pub fn of_width(width: u32) -> Self {
        if width <= WIDEST_PHONE {
            Self::SideBySide
        } else {
            Self::Stacked
        }
    }

    fn words(self) -> &'static str {
        match self {
            Self::SideBySide => "before on the left, after on the right",
            Self::Stacked => "before above, after below",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ChangedPicture {
    pub path: String,
    pub parts_per_million: u32,
    pub layout: Layout,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Post {
    pub text: String,
    pub shown: Vec<String>,
}

#[must_use]
pub fn post(changed: &[ChangedPicture], new: usize, gone: usize) -> Option<Post> {
    if changed.is_empty() {
        let text = unpaired(new, gone, " the project keeps of its screens")?;
        return Some(Post {
            text,
            shown: Vec::new(),
        });
    }

    let screens: BTreeSet<String> = changed
        .iter()
        .map(|picture| screen(&picture.path))
        .collect();
    let shown = choose(changed);
    let mut lines = vec![
        format!(
            "This merge changed how {}, in {} of the pictures the project keeps of its screens.",
            match screens.len() {
                1 => "1 screen looks".to_owned(),
                count => format!("{count} screens look"),
            },
            changed.len()
        ),
        if changed.len() > shown.len() {
            format!(
                "Shown are the {} that changed most, with no screen shown twice while another is left:",
                shown.len()
            )
        } else if changed.len() == 1 {
            "Before and after:".to_owned()
        } else {
            "Before and after of each:".to_owned()
        },
    ];
    lines.extend(shown.iter().zip(1..).map(|(picture, number)| {
        format!(
            "{number}. {}{}: {}",
            screen(&picture.path),
            width_words(&picture.path),
            picture.layout.words()
        )
    }));
    lines.extend(unpaired(new, gone, "").map(|line| format!("Also, {line}")));

    Some(Post {
        text: lines.join("\n"),
        shown: shown.iter().map(|picture| picture.path.clone()).collect(),
    })
}

fn choose(changed: &[ChangedPicture]) -> Vec<&ChangedPicture> {
    let mut ranked: Vec<&ChangedPicture> = changed.iter().collect();
    ranked.sort_by_key(|picture| (Reverse(picture.parts_per_million), &picture.path));

    let mut screens = BTreeSet::new();
    let (mut chosen, rest): (Vec<_>, Vec<_>) = ranked
        .into_iter()
        .partition(|picture| screens.insert(screen(&picture.path)));
    chosen.extend(rest);
    chosen.truncate(MOST_SHOWN);
    chosen
}

fn unpaired(new: usize, gone: usize, whose: &str) -> Option<String> {
    let is = |count: usize| if count == 1 { "is" } else { "are" };
    let pictures = |count: usize| {
        let noun = if count == 1 { "picture" } else { "pictures" };
        format!("{count} {noun}{whose} {}", is(count))
    };
    let counts = match (new, gone) {
        (0, 0) => return None,
        (new, 0) => format!("{} new", pictures(new)),
        (0, gone) => format!("{} gone", pictures(gone)),
        (new, gone) => format!("{} new and {gone} {} gone", pictures(new), is(gone)),
    };
    let they_have = if new + gone == 1 {
        "it has"
    } else {
        "they have"
    };
    Some(format!("{counts}, so {they_have} no before and after."))
}

fn screen(path: &str) -> String {
    let (name, _) = name_and_width(path);
    let spaced = name.replace(['-', '_'], " ");
    let mut letters = spaced.chars();
    letters
        .next()
        .map(|first| first.to_uppercase().chain(letters).collect())
        .unwrap_or_default()
}

fn width_words(path: &str) -> &'static str {
    let (_, width) = name_and_width(path);
    match width.map(str::parse::<u32>) {
        None => "",
        Some(Ok(width)) if width <= WIDEST_PHONE => " on a phone",
        Some(Ok(_) | Err(_)) => " on a computer",
    }
}

fn name_and_width(path: &str) -> (&str, Option<&str>) {
    let stem = stem(path);
    match stem.rsplit_once('-') {
        Some((name, digits))
            if !name.is_empty()
                && !digits.is_empty()
                && digits.bytes().all(|byte| byte.is_ascii_digit()) =>
        {
            (name, Some(digits))
        }
        Some(_) | None => (stem, None),
    }
}

#[must_use]
pub fn stem(path: &str) -> &str {
    let file = path.rsplit_once('/').map_or(path, |(_, file)| file);
    file.rsplit_once('.').map_or(file, |(stem, _)| stem)
}
