use std::fs;
use std::path::Path;

use team_model::error::{Error, VcsReason};
use team_platform::Platform;
use team_vcs::types::{Capabilities, ReviewerApp};

pub fn capabilities(
    platform: &dyn Platform,
    app_file: &Path,
    repos_file: &Path,
) -> Result<Capabilities, Error> {
    let reviewer_app = app(platform, app_file)?;
    let reviewer_app_repos = if reviewer_app.is_some() {
        repos(platform, repos_file)?
    } else {
        Vec::new()
    };
    Ok(Capabilities {
        reviewer_app,
        reviewer_app_repos,
    })
}

fn app(platform: &dyn Platform, file: &Path) -> Result<Option<ReviewerApp>, Error> {
    let malformed = || Error::from(VcsReason::ReviewerAppMalformed(file.to_path_buf()));
    let Some(bytes) = platform.read(file).unwrap_or(Some(Vec::new())) else {
        return Ok(None);
    };
    let text = String::from_utf8(bytes).map_err(|_| malformed())?;
    parse_app(&text).map(Some).ok_or_else(malformed)
}

fn lines(text: &str) -> Vec<&str> {
    let mut lines: Vec<&str> = text.split('\n').collect();
    if lines.last() == Some(&"") {
        lines.pop();
    }
    lines
}

fn parse_app(text: &str) -> Option<ReviewerApp> {
    let [id, slug] = lines(text)[..] else {
        return None;
    };
    let id = id.strip_prefix("id=")?;
    let name = slug.strip_prefix("slug=")?;
    let id_ok =
        !id.starts_with('0') && !id.is_empty() && id.chars().all(|one| one.is_ascii_digit());
    let word = |one: char| one.is_ascii_lowercase() || one.is_ascii_digit();
    let name_ok = name.starts_with(word)
        && name.ends_with(word)
        && name.chars().all(|one| word(one) || one == '-');
    (id_ok && name_ok).then_some(())?;
    Some(ReviewerApp {
        id: id.parse().ok()?,
        name: name.to_owned(),
    })
}

fn repos(platform: &dyn Platform, file: &Path) -> Result<Vec<String>, Error> {
    let malformed = || Error::from(VcsReason::ReviewerAppReposMalformed(file.to_path_buf()));
    let Some(bytes) = platform.read(file).map_err(|_| malformed())? else {
        return if fs::symlink_metadata(file).is_ok() {
            Err(malformed())
        } else {
            Ok(Vec::new())
        };
    };
    let text = String::from_utf8(bytes).map_err(|_| malformed())?;
    parse_repos(&text).ok_or_else(malformed)
}

fn space(one: char) -> bool {
    matches!(one, ' ' | '\t' | '\n' | '\x0b' | '\x0c' | '\r')
}

fn parse_repos(text: &str) -> Option<Vec<String>> {
    let mut repos = Vec::new();
    for line in lines(text) {
        let held = line.trim_start_matches(space);
        if held.is_empty() || held.starts_with('#') {
            continue;
        }
        let (owner, name) = line.split_once('/')?;
        let owner_ok = !owner.is_empty()
            && owner
                .chars()
                .all(|one| one.is_ascii_alphanumeric() || one == '-');
        let name_ok = !name.is_empty()
            && name
                .chars()
                .all(|one| one.is_ascii_alphanumeric() || matches!(one, '.' | '_' | '-'));
        (owner_ok && name_ok).then_some(())?;
        repos.push(line.to_owned());
    }
    Some(repos)
}

#[cfg(test)]
mod tests {
    use super::{parse_app, parse_repos};

    #[test]
    fn the_app_file_is_exactly_an_id_line_and_a_slug_line() {
        let app =
            parse_app("id=5727451\nslug=agent-team-reviewer-dc\n").expect("the committed one");
        assert_eq!(
            (app.id, app.name.as_str()),
            (5_727_451, "agent-team-reviewer-dc")
        );
        assert!(parse_app("id=1\nslug=a").is_some(), "no final newline");
        let overflow = format!("id={}\nslug=a\n", "9".repeat(23));
        for bad in [
            "",
            "id=1\n",
            "id=1\nslug=a\n\n",
            "slug=a\nid=1\n",
            "id=0\nslug=a\n",
            "id=01\nslug=a\n",
            "id=-1\nslug=a\n",
            "id=\nslug=a\n",
            "id=1\nslug=-a\n",
            "id=1\nslug=a-\n",
            "id=1\nslug=A\n",
            "id=1\nslug=a_b\n",
            "id=1\nslug=\n",
            overflow.as_str(),
            "id=1 \nslug=a\n",
            "id=1\nslug=a\nextra=1\n",
        ] {
            assert!(parse_app(bad).is_none(), "{bad:?}");
        }
    }

    #[test]
    fn the_repos_file_skips_blank_and_comment_lines_and_holds_one_owner_and_name_a_line() {
        assert_eq!(
            parse_repos("# a comment\n\n   \n  # indented\nSome-Owner/A.repo_1\nother/b\n"),
            Some(vec!["Some-Owner/A.repo_1".to_owned(), "other/b".to_owned()])
        );
        assert_eq!(parse_repos(""), Some(Vec::new()));
        for bad in [
            "owner\n",
            "owner/\n",
            "/name\n",
            "owner/name/more\n",
            " owner/name\n",
            "owner/name \n",
            "owner/na me\n",
            "ow_ner/name\n",
            "owner/name\r\n",
            "owner/name # not a comment\n",
        ] {
            assert!(parse_repos(bad).is_none(), "{bad:?}");
        }
    }
}
