#![cfg(test)]

use team_core::screens::{ChangedPicture, Layout, post};

type Picture = (&'static str, u32, Layout);

struct Case {
    name: &'static str,
    changed: &'static [Picture],
    new: usize,
    gone: usize,
    text: &'static [&'static str],
    shown: &'static [&'static str],
}

const SIDE: Layout = Layout::SideBySide;
const STACKED: Layout = Layout::Stacked;

const CASES: &[Case] = &[
    Case {
        name: "one screen at one width",
        changed: &[("pictures/gift-card-390.png", 5, SIDE)],
        new: 0,
        gone: 0,
        text: &[
            "This merge changed how 1 screen looks, in 1 of the pictures the project keeps of its screens.",
            "Before and after:",
            "1. Gift card on a phone: before on the left, after on the right",
        ],
        shown: &["pictures/gift-card-390.png"],
    },
    Case {
        name: "one screen at both widths",
        changed: &[
            ("pictures/gift-card-390.png", 5, SIDE),
            ("pictures/gift-card-1920.png", 9, STACKED),
        ],
        new: 0,
        gone: 0,
        text: &[
            "This merge changed how 1 screen looks, in 2 of the pictures the project keeps of its screens.",
            "Before and after of each:",
            "1. Gift card on a computer: before above, after below",
            "2. Gift card on a phone: before on the left, after on the right",
        ],
        shown: &["pictures/gift-card-1920.png", "pictures/gift-card-390.png"],
    },
    Case {
        name: "more than three pictures of four screens, with new and gone ones",
        changed: &[
            ("pictures/basket-1920.png", 700, STACKED),
            ("pictures/basket-390.png", 600, SIDE),
            ("pictures/gift-card-1920.png", 800, STACKED),
            ("pictures/gift-card-390.png", 900, SIDE),
            ("pictures/opening_hours-390.png", 500, SIDE),
            ("pictures/sign-in-390.png", 400, SIDE),
        ],
        new: 1,
        gone: 2,
        text: &[
            "This merge changed how 4 screens look, in 6 of the pictures the project keeps of its screens.",
            "Shown are the 3 that changed most, with no screen shown twice while another is left:",
            "1. Gift card on a phone: before on the left, after on the right",
            "2. Basket on a computer: before above, after below",
            "3. Opening hours on a phone: before on the left, after on the right",
            "Also, 1 picture is new and 2 are gone, so they have no before and after.",
        ],
        shown: &[
            "pictures/gift-card-390.png",
            "pictures/basket-1920.png",
            "pictures/opening_hours-390.png",
        ],
    },
    Case {
        name: "fewer than three screens with more than three pictures",
        changed: &[
            ("pictures/basket-390.png", 100, SIDE),
            ("pictures/gift-card-1920.png", 800, STACKED),
            ("pictures/gift-card-390.png", 900, SIDE),
            ("pictures/gift-card-600.png", 700, SIDE),
        ],
        new: 0,
        gone: 0,
        text: &[
            "This merge changed how 2 screens look, in 4 of the pictures the project keeps of its screens.",
            "Shown are the 3 that changed most, with no screen shown twice while another is left:",
            "1. Gift card on a phone: before on the left, after on the right",
            "2. Basket on a phone: before on the left, after on the right",
            "3. Gift card on a computer: before above, after below",
        ],
        shown: &[
            "pictures/gift-card-390.png",
            "pictures/basket-390.png",
            "pictures/gift-card-1920.png",
        ],
    },
    Case {
        name: "ties go by path, and a share of 0 is still shown",
        changed: &[
            ("pictures/sign-in-390.png", 0, SIDE),
            ("pictures/basket-390.png", 0, SIDE),
            ("pictures/gift-card-390.png", 0, SIDE),
        ],
        new: 0,
        gone: 0,
        text: &[
            "This merge changed how 3 screens look, in 3 of the pictures the project keeps of its screens.",
            "Before and after of each:",
            "1. Basket on a phone: before on the left, after on the right",
            "2. Gift card on a phone: before on the left, after on the right",
            "3. Sign in on a phone: before on the left, after on the right",
        ],
        shown: &[
            "pictures/basket-390.png",
            "pictures/gift-card-390.png",
            "pictures/sign-in-390.png",
        ],
    },
    Case {
        name: "a name with no width, and the widths either side of the limit",
        changed: &[
            ("pictures/basket.png", 3, STACKED),
            ("pictures/gift-card-640.png", 2, SIDE),
            ("pictures/sign-in-641.png", 1, STACKED),
        ],
        new: 1,
        gone: 0,
        text: &[
            "This merge changed how 3 screens look, in 3 of the pictures the project keeps of its screens.",
            "Before and after of each:",
            "1. Basket: before above, after below",
            "2. Gift card on a phone: before on the left, after on the right",
            "3. Sign in on a computer: before above, after below",
            "Also, 1 picture is new, so it has no before and after.",
        ],
        shown: &[
            "pictures/basket.png",
            "pictures/gift-card-640.png",
            "pictures/sign-in-641.png",
        ],
    },
    Case {
        name: "two gone beside a changed one",
        changed: &[("pictures/basket.png", 3, STACKED)],
        new: 0,
        gone: 2,
        text: &[
            "This merge changed how 1 screen looks, in 1 of the pictures the project keeps of its screens.",
            "Before and after:",
            "1. Basket: before above, after below",
            "Also, 2 pictures are gone, so they have no before and after.",
        ],
        shown: &["pictures/basket.png"],
    },
    Case {
        name: "new ones alone",
        changed: &[],
        new: 2,
        gone: 0,
        text: &[
            "2 pictures the project keeps of its screens are new, so they have no before and after.",
        ],
        shown: &[],
    },
    Case {
        name: "one gone alone",
        changed: &[],
        new: 0,
        gone: 1,
        text: &[
            "1 picture the project keeps of its screens is gone, so it has no before and after.",
        ],
        shown: &[],
    },
    Case {
        name: "new and gone ones alone",
        changed: &[],
        new: 2,
        gone: 1,
        text: &[
            "2 pictures the project keeps of its screens are new and 1 is gone, so they have no before and after.",
        ],
        shown: &[],
    },
];

#[test]
fn the_choice_and_the_text_of_each_case() {
    for case in CASES {
        let changed: Vec<ChangedPicture> = case
            .changed
            .iter()
            .map(|(path, parts_per_million, layout)| ChangedPicture {
                path: (*path).to_owned(),
                parts_per_million: *parts_per_million,
                layout: *layout,
            })
            .collect();
        let made = post(&changed, case.new, case.gone).expect(case.name);
        assert_eq!(made.text, case.text.join("\n"), "{}", case.name);
        assert_eq!(made.shown, case.shown, "{}", case.name);
    }
}

#[test]
fn nothing_changed_new_or_gone_gives_no_text() {
    assert_eq!(post(&[], 0, 0), None);
}

#[test]
fn a_picture_up_to_640_wide_stands_side_by_side() {
    assert_eq!(Layout::of_width(640), Layout::SideBySide);
    assert_eq!(Layout::of_width(641), Layout::Stacked);
}
