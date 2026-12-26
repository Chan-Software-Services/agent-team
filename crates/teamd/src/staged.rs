use std::fs::{self, DirBuilder, OpenOptions};
use std::io::{self, Write};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use team_api::door::{DoorAttachment, MAX_FILE, image_type, name_fault};
use team_api::staging::{Opened, Unread, read_once};
use team_core::door;
use team_model::error::{Error, FileAction, TeamdReason};
use team_platform::files::unavailable;

use crate::api::Shared;
use crate::posts::{random_hex, refused};

pub const MAX_TEXT: u64 = 256 * 1024;
const MAX_IMAGES: u64 = 100 * 1024 * 1024;
const BLOCK: u64 = 4096;
const DIRECTORY_MODE: u32 = 0o700;
const FILE_MODE: u32 = 0o600;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum HardLinks {
    Any,
    One,
}

pub(crate) struct Staged {
    pub(crate) path: PathBuf,
}

impl Staged {
    pub(crate) fn write(shared: &Shared, bytes: &[u8]) -> Result<Staged, Error> {
        Staged::within(&shared.staging, bytes)
    }

    fn within(directory: &Path, bytes: &[u8]) -> Result<Staged, Error> {
        let path = directory.join(random_hex()?);
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(FILE_MODE)
            .open(&path)
            .map_err(|error| not_staged(&path, &error))?;
        let staged = Staged { path };
        file.write_all(bytes)
            .map_err(|error| not_staged(&staged.path, &error))?;
        Ok(staged)
    }
}

impl Drop for Staged {
    fn drop(&mut self) {
        let _gone = fs::remove_file(&self.path);
    }
}

pub(crate) struct StagedText {
    pub(crate) real: PathBuf,
    pub(crate) text: String,
    pub(crate) copy: Staged,
}

pub(crate) struct StagedAttachment {
    pub(crate) real: PathBuf,
    pub(crate) name: String,
    copy: Staged,
    size: u64,
}

impl StagedAttachment {
    pub(crate) fn deadline(attached: &[StagedAttachment]) -> Duration {
        door::post_deadline(
            attached
                .iter()
                .fold(0, |sum, image| sum.saturating_add(image.size)),
        )
    }

    pub(crate) fn for_door(&self) -> DoorAttachment {
        DoorAttachment {
            path: self.copy.path.clone(),
            name: self.name.clone(),
        }
    }
}

pub fn prepare(directory: &Path) -> Result<(), Error> {
    match fs::remove_dir_all(directory) {
        Ok(()) => {}
        Err(error) if error.kind() == io::ErrorKind::NotFound => {}
        Err(error) => return Err(unavailable(FileAction::Remove, directory, &error)),
    }
    DirBuilder::new()
        .mode(DIRECTORY_MODE)
        .create(directory)
        .map_err(|error| unavailable(FileAction::CreateDirectory, directory, &error))
}

pub(crate) async fn text(
    shared: &Arc<Shared>,
    file: &Path,
    links: HardLinks,
) -> Result<StagedText, Error> {
    let file = file.to_path_buf();
    blocking(shared, move |directory| {
        let shown = file.display();
        let is_a_link = || refused(&format!("cannot post {shown}: it is a link"));
        let opened = read_once(&file, MAX_TEXT).map_err(|unread| match unread {
            Unread::Missing => refused(&format!("no file to post: {shown}")),
            Unread::Link => is_a_link(),
            Unread::TooLong(_) => refused(&format!(
                "cannot post {shown}: over {MAX_TEXT} bytes is too long for one post"
            )),
        })?;
        if is_shared(&opened, links) {
            return Err(is_a_link());
        }
        let text = String::from_utf8_lossy(&opened.bytes).trim_end().to_owned();
        if text.is_empty() {
            return Err(refused(&format!("nothing to post: {shown} is blank")));
        }
        Ok(StagedText {
            real: opened.path,
            copy: Staged::within(directory, format!("{text}\n").as_bytes())?,
            text,
        })
    })
    .await
}

pub(crate) async fn attachments(
    shared: &Arc<Shared>,
    paths: &[PathBuf],
    links: HardLinks,
) -> Result<Vec<StagedAttachment>, Error> {
    let paths = paths.to_vec();
    blocking(shared, move |directory| {
        let mut room = MAX_IMAGES;
        let mut images = Vec::with_capacity(paths.len());
        for path in &paths {
            let image = image(path, links)?;
            room = room.checked_sub(space(&image.opened)).ok_or_else(|| {
                refused(&format!(
                    "cannot attach {} images: together they take over {MAX_IMAGES} bytes",
                    paths.len()
                ))
            })?;
            images.push(image);
        }
        images
            .into_iter()
            .map(|Image { name, opened }| {
                Ok(StagedAttachment {
                    size: u64::try_from(opened.bytes.len()).unwrap_or(u64::MAX),
                    copy: Staged::within(directory, &opened.bytes)?,
                    real: opened.path,
                    name,
                })
            })
            .collect()
    })
    .await
}

pub(crate) async fn records(
    shared: &Arc<Shared>,
    files: Vec<(String, Vec<u8>)>,
) -> Result<Vec<StagedAttachment>, Error> {
    blocking(shared, move |directory| {
        files
            .into_iter()
            .map(|(name, bytes)| {
                Ok(StagedAttachment {
                    size: u64::try_from(bytes.len()).unwrap_or(u64::MAX),
                    copy: Staged::within(directory, &bytes)?,
                    real: PathBuf::from(&name),
                    name,
                })
            })
            .collect()
    })
    .await
}

struct Image {
    name: String,
    opened: Opened,
}

fn space(opened: &Opened) -> u64 {
    u64::try_from(opened.bytes.len())
        .unwrap_or(u64::MAX)
        .div_ceil(BLOCK)
        .saturating_mul(BLOCK)
}

fn image(path: &Path, links: HardLinks) -> Result<Image, Error> {
    let shown = path.display();
    let cannot = |why: &str| refused(&format!("cannot attach {shown}: {why}"));
    let name = path
        .file_name()
        .map(|name| name.to_string_lossy().into_owned())
        .unwrap_or_default();
    if let Some(fault) = name_fault(&name) {
        return Err(cannot(fault));
    }
    let opened = read_once(path, MAX_FILE).map_err(|unread| match unread {
        Unread::Missing => refused(&format!("no image to attach: {shown}")),
        Unread::Link => cannot("it is a link"),
        Unread::TooLong(size) => cannot(&format!(
            "{size} bytes is over Discord's {MAX_FILE} on one file"
        )),
    })?;
    if is_shared(&opened, links) {
        return Err(cannot("it is a link"));
    }
    if opened.bytes.is_empty() {
        return Err(cannot("it is empty"));
    }
    if image_type(&opened.bytes).is_none() {
        return Err(cannot("not a PNG, JPEG, WebP or GIF by its first bytes"));
    }
    Ok(Image { name, opened })
}

fn is_shared(opened: &Opened, links: HardLinks) -> bool {
    links == HardLinks::One && opened.links != 1
}

fn not_staged(path: &Path, error: &io::Error) -> Error {
    Error::from(TeamdReason::NotStaged {
        path: path.to_path_buf(),
        cause: error.to_string(),
    })
}

async fn blocking<T: Send + 'static>(
    shared: &Arc<Shared>,
    stage: impl FnOnce(&Path) -> Result<T, Error> + Send + 'static,
) -> Result<T, Error> {
    let shared = Arc::clone(shared);
    tokio::task::spawn_blocking(move || stage(&shared.staging))
        .await
        .map_err(|error| Error::from(TeamdReason::RuntimeFailed(error.to_string())))?
}
