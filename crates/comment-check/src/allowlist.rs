use crate::source::Comment;

const OPENINGS: &[&str] = &["///", "//!", "//", "/**", "/*", "<!--", "#"];
const GENERATED_MARKERS: &[&str] = &["@generated", "DO NOT EDIT"];
const GENERATED_WITHIN_LINES: usize = 5;
const ENCODING_WITHIN_LINES: usize = 2;
const PYTHON_DIRECTIVES: &[&str] = &[
    "noqa", "type:", "pyright:", "mypy:", "pylint:", "ruff:", "fmt:", "isort:", "pragma:", "nosec",
    "pyre-",
];
const SCRIPT_DIRECTIVES: &[&str] = &[
    "eslint-disable",
    "eslint-enable",
    "eslint ",
    "global ",
    "globals ",
    "@ts-expect-error",
    "@ts-ignore",
    "@ts-nocheck",
    "@ts-check",
    "prettier-ignore",
    "istanbul ignore",
    "c8 ignore",
    "v8 ignore",
    "@vitest-environment",
    "@jest-environment",
    "@vite-ignore",
    "webpackChunkName",
    "#__PURE__",
    "@__PURE__",
    "#__NO_SIDE_EFFECTS__",
    "biome-ignore",
    "oxlint-disable",
    "deno-lint-ignore",
];
const TRIPLE_SLASH_DIRECTIVES: &[&str] = &["<reference", "<amd-"];
const TEMPLATE_DIRECTIVES: &[&str] = &["eslint-disable", "eslint-enable", "prettier-ignore"];
const STYLE_DIRECTIVES: &[&str] = &["stylelint-disable", "stylelint-enable", "prettier-ignore"];
const SHELLCHECK_DIRECTIVES: &[&str] = &[
    "shellcheck disable=",
    "shellcheck enable=",
    "shellcheck source=",
    "shellcheck source-path=",
    "shellcheck shell=",
    "shellcheck external-sources=",
    "shellcheck extended-analysis=",
];

#[derive(Clone, Copy)]
pub(crate) enum Entry {
    LicenseHeader,
    Shebang,
    Encoding,
    PythonDirective,
    ScriptDirective,
    TemplateDirective,
    StyleDirective,
    ShellcheckDirective,
}

impl Entry {
    pub(crate) fn exempts(self, comment: &Comment) -> bool {
        let text = comment.text.as_str();
        let body = body(text);
        match self {
            Self::LicenseHeader => {
                comment.opens_file
                    && (body.contains("SPDX-License-Identifier:") || body.starts_with("Copyright"))
            }
            Self::Shebang => comment.first_line == 1 && text.starts_with("#!"),
            Self::Encoding => {
                comment.first_line <= ENCODING_WITHIN_LINES
                    && comment.starts_its_line
                    && text.starts_with('#')
                    && declares_an_encoding(text)
            }
            Self::PythonDirective => begins_with_one_of(body, PYTHON_DIRECTIVES),
            Self::ScriptDirective => {
                begins_with_one_of(body, SCRIPT_DIRECTIVES)
                    || text.starts_with("///") && begins_with_one_of(body, TRIPLE_SLASH_DIRECTIVES)
            }
            Self::TemplateDirective => begins_with_one_of(body, TEMPLATE_DIRECTIVES),
            Self::StyleDirective => begins_with_one_of(body, STYLE_DIRECTIVES),
            Self::ShellcheckDirective => begins_with_one_of(body, SHELLCHECK_DIRECTIVES),
        }
    }
}

fn begins_with_one_of(body: &str, directives: &[&str]) -> bool {
    directives
        .iter()
        .any(|directive| body.starts_with(directive))
}

fn declares_an_encoding(text: &str) -> bool {
    text.split("coding").skip(1).any(|after| {
        after.strip_prefix([':', '=']).is_some_and(|name| {
            name.trim_start_matches([' ', '\t'])
                .starts_with(|character: char| {
                    character.is_ascii_alphanumeric() || "-_.".contains(character)
                })
        })
    })
}

pub(crate) fn marks_a_generated_file(comment: &Comment) -> bool {
    let lines_in_reach = (GENERATED_WITHIN_LINES + 1).saturating_sub(comment.first_line);
    comment
        .text
        .lines()
        .take(lines_in_reach)
        .any(|line| GENERATED_MARKERS.iter().any(|marker| line.contains(marker)))
}

fn body(text: &str) -> &str {
    OPENINGS
        .iter()
        .find_map(|opening| text.strip_prefix(opening))
        .unwrap_or(text)
        .trim_start_matches(|character: char| character.is_whitespace() || character == '*')
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::source::Kind;

    fn comment(text: &str, first_line: usize, opens_file: bool) -> Comment {
        Comment {
            first_line,
            last_line: first_line + text.lines().count().saturating_sub(1),
            kind: Kind::Comment,
            text: text.to_owned(),
            opens_file,
            starts_its_line: true,
        }
    }

    #[test]
    fn a_license_header_is_the_comment_that_opens_the_file_and_names_the_license() {
        for (text, opens_file, exempt) in [
            ("// SPDX-License-Identifier: MIT", true, true),
            ("/*\n * SPDX-License-Identifier: MIT\n */", true, true),
            ("//! Copyright 2026 A. Person", true, true),
            ("/** Copyright 2026 A. Person */", true, true),
            ("// SPDX-License-Identifier: MIT", false, false),
            ("// The Copyright is theirs", true, false),
            ("// copyright 2026", true, false),
            ("// SPDX-License-Identifier", true, false),
        ] {
            let comment = comment(text, 1, opens_file);

            assert_eq!(Entry::LicenseHeader.exempts(&comment), exempt, "{text:?}");
        }
    }

    #[test]
    fn a_shebang_is_a_comment_on_the_first_line_that_begins_as_one() {
        for (text, first_line, exempt) in [
            ("#!/usr/bin/env python3", 1, true),
            ("#!/usr/bin/env python3", 2, false),
            ("# !/usr/bin/env python3", 1, false),
            ("# Run it by #!/usr/bin/env python3", 1, false),
        ] {
            let comment = comment(text, first_line, false);

            assert_eq!(Entry::Shebang.exempts(&comment), exempt, "{text:?}");
        }
    }

    #[test]
    fn an_encoding_declaration_is_its_own_line_among_the_first_two() {
        for (text, first_line, starts_its_line, exempt) in [
            ("# -*- coding: utf-8 -*-", 1, true, true),
            ("# vim: set fileencoding=utf-8 :", 2, true, true),
            ("#coding=latin-1", 2, true, true),
            ("# -*- coding: utf-8 -*-", 3, true, false),
            ("# -*- coding: utf-8 -*-", 1, false, false),
            ("# coding utf-8", 1, true, false),
            ("# On coding:", 1, true, false),
            ("# The encoding is utf-8.", 1, true, false),
            ("\"\"\"Set coding: utf-8.\"\"\"", 1, true, false),
        ] {
            let comment = Comment {
                starts_its_line,
                ..comment(text, first_line, false)
            };

            assert_eq!(Entry::Encoding.exempts(&comment), exempt, "{text:?}");
        }
    }

    #[test]
    fn a_python_directive_is_what_a_comment_begins_with() {
        for directive in [
            "noqa", "type:", "pyright:", "mypy:", "pylint:", "ruff:", "fmt:", "isort:", "pragma:",
            "nosec", "pyre-",
        ] {
            for (text, exempt) in [
                (format!("# {directive} x"), true),
                (format!("#{directive} x"), true),
                (format!("# see the {directive} above"), false),
                (format!("# {}", directive.to_uppercase()), false),
            ] {
                let comment = comment(&text, 3, false);

                assert_eq!(Entry::PythonDirective.exempts(&comment), exempt, "{text:?}");
            }
        }
    }

    #[test]
    fn a_script_directive_is_what_a_comment_begins_with() {
        for directive in [
            "eslint-disable",
            "eslint-enable",
            "eslint ",
            "global ",
            "globals ",
            "@ts-expect-error",
            "@ts-ignore",
            "@ts-nocheck",
            "@ts-check",
            "prettier-ignore",
            "istanbul ignore",
            "c8 ignore",
            "v8 ignore",
            "@vitest-environment",
            "@jest-environment",
            "@vite-ignore",
            "webpackChunkName",
            "#__PURE__",
            "@__PURE__",
            "#__NO_SIDE_EFFECTS__",
            "biome-ignore",
            "oxlint-disable",
            "deno-lint-ignore",
        ] {
            for (text, exempt) in [
                (format!("// {directive} x"), true),
                (format!("/*{directive} x*/"), true),
                (format!("/**\n * {directive} x\n */"), true),
                (format!("// see the {directive} above"), false),
            ] {
                let comment = comment(&text, 3, false);

                assert_eq!(Entry::ScriptDirective.exempts(&comment), exempt, "{text:?}");
            }
        }
    }

    #[test]
    fn a_template_directive_is_what_a_comment_begins_with() {
        for directive in ["eslint-disable", "eslint-enable", "prettier-ignore"] {
            for (text, exempt) in [
                (format!("<!-- {directive} x -->"), true),
                (format!("<!--{directive}-->"), true),
                (format!("<!-- see the {directive} above -->"), false),
            ] {
                let comment = comment(&text, 3, false);

                assert_eq!(
                    Entry::TemplateDirective.exempts(&comment),
                    exempt,
                    "{text:?}"
                );
            }
        }
    }

    #[test]
    fn a_style_directive_is_what_a_comment_begins_with() {
        for directive in ["stylelint-disable", "stylelint-enable", "prettier-ignore"] {
            for (text, exempt) in [
                (format!("/* {directive} x */"), true),
                (format!("/*{directive}*/"), true),
                (format!("/* see the {directive} above */"), false),
            ] {
                let comment = comment(&text, 3, false);

                assert_eq!(Entry::StyleDirective.exempts(&comment), exempt, "{text:?}");
            }
        }
    }

    #[test]
    fn a_shellcheck_directive_is_a_comment_that_begins_with_one_of_its_keys() {
        for (text, exempt) in [
            ("# shellcheck disable=SC2034", true),
            ("#shellcheck disable=SC2034,SC2154 # why", true),
            ("# shellcheck enable=require-variable-braces", true),
            ("# shellcheck source=lib/team.sh", true),
            ("# shellcheck source-path=SCRIPTDIR", true),
            ("# shellcheck shell=bash", true),
            ("# shellcheck external-sources=true", true),
            ("# shellcheck extended-analysis=false", true),
            ("# shellcheck reads this file", false),
            ("# shellcheck disable is not wanted here", false),
            ("# shellcheck: disable=SC2034", false),
            ("# shellcheck wrapper=1", false),
            ("# see shellcheck disable=SC2034", false),
            ("## shellcheck disable=SC2034", false),
        ] {
            let comment = comment(text, 3, false);

            assert_eq!(
                Entry::ShellcheckDirective.exempts(&comment),
                exempt,
                "{text:?}"
            );
        }
    }

    #[test]
    fn a_reference_is_a_directive_only_after_three_slashes() {
        for (text, exempt) in [
            ("/// <reference path=\"a.d.ts\" />", true),
            ("///<reference types=\"node\" />", true),
            ("/// <amd-module name=\"a\" />", true),
            ("// <reference path=\"a.d.ts\" />", false),
            ("/* <reference path=\"a.d.ts\" /> */", false),
            ("/// See <reference path=\"a.d.ts\" />", false),
            ("/// globally shared", false),
        ] {
            let comment = comment(text, 1, false);

            assert_eq!(Entry::ScriptDirective.exempts(&comment), exempt, "{text:?}");
        }
    }

    #[test]
    fn a_generated_marker_counts_only_within_the_first_five_lines() {
        for (text, first_line, marks) in [
            ("// @generated by a tool", 1, true),
            ("// Code generated by a tool. DO NOT EDIT.", 5, true),
            ("// @generated by a tool", 6, false),
            ("/*\n@generated\n*/", 4, true),
            ("/*\n\n@generated\n*/", 4, false),
            ("// Do not edit this by hand", 1, false),
            ("// generated by a tool", 1, false),
        ] {
            let comment = comment(text, first_line, false);

            assert_eq!(marks_a_generated_file(&comment), marks, "{text:?}");
        }
    }
}
