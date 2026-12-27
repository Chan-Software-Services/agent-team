use std::fmt;

use serde::Serialize;

use crate::baseline::Violation;
use crate::error::Error;
use crate::source::Comment;

#[derive(Serialize)]
pub struct Listing {
    pub(crate) files: Vec<ListedFile>,
    #[serde(skip)]
    pub(crate) unreadable: Vec<Violation>,
}

#[derive(Serialize)]
pub(crate) struct ListedFile {
    pub(crate) path: String,
    pub(crate) language: &'static str,
    pub(crate) lines: usize,
    pub(crate) baseline: usize,
    pub(crate) comments: Vec<Comment>,
}

impl Listing {
    pub fn unreadable(&self) -> &[Violation] {
        &self.unreadable
    }

    pub fn to_json(&self) -> Result<String, Error> {
        serde_json::to_string(self)
            .map(|json| json + "\n")
            .map_err(|why| Error::new(format!("cannot write the list: {why}")))
    }
}

impl fmt::Display for Listing {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        for file in &self.files {
            for comment in &file.comments {
                writeln!(
                    formatter,
                    "{}:{}-{}: {}: {}",
                    file.path,
                    comment.first_line,
                    comment.last_line,
                    comment.kind,
                    comment.text.lines().next().unwrap_or_default()
                )?;
            }
        }
        Ok(())
    }
}
