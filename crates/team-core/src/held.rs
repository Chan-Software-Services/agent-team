use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use serde::Deserialize;
use serde_json::Value;
use team_model::chain;
use team_model::error::{Error, FileAction, LedgerReason, PlatformReason};
use team_model::lease::Anchor;
use team_platform::{FileState, Platform};

const BLOCK_BYTES: usize = 1 << 20;

#[derive(Debug)]
pub struct Held {
    path: PathBuf,
    kept: Mutex<Kept>,
}

#[derive(Debug)]
struct Kept {
    text: Text,
    state: Option<FileState>,
    known: bool,
    unproven: bool,
}

impl Held {
    #[must_use]
    pub fn new(path: PathBuf) -> Held {
        Held {
            path,
            kept: Mutex::new(Kept {
                text: Text::empty(0),
                state: None,
                known: false,
                unproven: false,
            }),
        }
    }

    #[must_use]
    pub fn path(&self) -> &Path {
        &self.path
    }

    pub fn look(&self, platform: &dyn Platform) -> Result<Text, Error> {
        self.looked(platform, true)
    }

    pub fn look_after_own_write(&self, platform: &dyn Platform) -> Result<Text, Error> {
        self.looked(platform, false)
    }

    fn looked(&self, platform: &dyn Platform, outside: bool) -> Result<Text, Error> {
        let mut kept = self.kept();
        let state = platform.file_state(&self.path)?;
        if kept.known && state == kept.state {
            return Ok(kept.text.clone());
        }
        if kept.grow(platform, &self.path, state)? {
            kept.unproven |= outside;
        } else {
            kept.read_whole(platform, &self.path)?;
        }
        Ok(kept.text.clone())
    }

    pub fn present(&self, platform: &dyn Platform) -> Result<Text, Error> {
        let text = self.look(platform)?;
        if text.missing {
            return Err(Error::from(PlatformReason::PathUnavailable {
                action: FileAction::Read,
                path: self.path.clone(),
                cause: "it does not exist".to_owned(),
            }));
        }
        Ok(text)
    }

    pub fn forget(&self) {
        self.kept().known = false;
    }

    pub fn forget_if_rewritten(&self, platform: &dyn Platform) -> Result<bool, Error> {
        let text = self.look(platform)?;
        if !self.kept().unproven {
            return Ok(false);
        }
        let mut held = text.chunks();
        let mut ahead: &[u8] = &[];
        let mut same = true;
        platform.read_from(&self.path, 0, &mut |part| {
            let mut part = part;
            while same && !part.is_empty() {
                if ahead.is_empty() {
                    match held.next() {
                        Some(chunk) => ahead = chunk,
                        None => return,
                    }
                }
                let both = ahead.len().min(part.len());
                let (seen, rest) = part.split_at(both);
                let (kept, next) = ahead.split_at(both);
                same = seen == kept;
                part = rest;
                ahead = next;
            }
        })?;
        let whole = same && ahead.is_empty() && held.all(<[u8]>::is_empty);
        let mut kept = self.kept();
        if !whole {
            kept.known = false;
        } else if kept.text.length == text.length && kept.text.generation == text.generation {
            kept.unproven = false;
        }
        Ok(!whole)
    }

    fn kept(&self) -> MutexGuard<'_, Kept> {
        self.kept.lock().unwrap_or_else(|poisoned| {
            self.kept.clear_poison();
            let mut kept = PoisonError::into_inner(poisoned);
            kept.known = false;
            kept
        })
    }
}

impl Kept {
    fn grow(
        &mut self,
        platform: &dyn Platform,
        path: &Path,
        found: Option<FileState>,
    ) -> Result<bool, Error> {
        let grew = |now: &FileState| {
            self.state.is_none_or(|was| {
                now.identity == was.identity && now.kind == was.kind && now.length > was.length
            })
        };
        if !self.known || !found.as_ref().is_some_and(grew) {
            return Ok(false);
        }
        let overlap = self.text.overlap();
        let mut part = Vec::new();
        let state =
            platform.read_from(path, self.text.length - overlap.len() as u64, &mut |read| {
                part.extend_from_slice(read);
            })?;
        let Some(added) = part.strip_prefix(overlap.as_slice()) else {
            return Ok(false);
        };
        if !state.as_ref().is_some_and(grew) {
            return Ok(false);
        }
        self.known = false;
        self.text.push(added);
        self.text.missing = false;
        self.state = state;
        self.known = true;
        Ok(true)
    }

    fn read_whole(&mut self, platform: &dyn Platform, path: &Path) -> Result<(), Error> {
        self.known = false;
        self.unproven = false;
        self.text = Text::empty(self.text.generation + 1);
        let state = platform.read_from(path, 0, &mut |part| self.text.push(part))?;
        self.text.missing = state.is_none();
        self.state = state;
        self.known = true;
        Ok(())
    }
}

#[derive(Debug, Clone)]
pub struct Text {
    blocks: Vec<Arc<Block>>,
    tail: Vec<u8>,
    lines: u64,
    length: u64,
    generation: u64,
    missing: bool,
}

#[derive(Debug, Clone)]
struct Block {
    before: u64,
    bytes: Vec<u8>,
    ends: Vec<usize>,
    tasks: HashMap<String, Vec<usize>>,
}

#[derive(Deserialize)]
struct Named {
    task: Option<String>,
}

impl Text {
    fn empty(generation: u64) -> Text {
        Text {
            blocks: Vec::new(),
            tail: Vec::new(),
            lines: 0,
            length: 0,
            generation,
            missing: false,
        }
    }

    #[must_use]
    pub fn of(ledger: &[u8]) -> Text {
        let mut text = Text::empty(0);
        text.push(ledger);
        text
    }

    #[must_use]
    pub fn lines(&self) -> u64 {
        self.lines
    }

    #[must_use]
    pub fn generation(&self) -> u64 {
        self.generation
    }

    pub fn whole(&self) -> Result<(), Error> {
        if self.tail.is_empty() {
            return Ok(());
        }
        let start = self.length - self.tail.len() as u64;
        Err(Error::from(LedgerReason::LedgerTorn(start)))
    }

    pub fn after(&self, number: u64) -> impl Iterator<Item = (u64, &[u8])> {
        let from = self.blocks.partition_point(|block| block.last() <= number);
        self.blocks
            .iter()
            .skip(from)
            .flat_map(|block| block.numbered())
            .skip_while(move |(at, _)| *at <= number)
    }

    pub fn all(&self) -> impl Iterator<Item = (u64, &[u8])> {
        self.after(0).chain(self.torn_line())
    }

    pub fn may_name(&self, task: &str) -> impl Iterator<Item = (u64, &[u8])> {
        self.blocks
            .iter()
            .flat_map(move |block| {
                block
                    .tasks
                    .get(task)
                    .into_iter()
                    .flatten()
                    .map(|at| (block.before + *at as u64 + 1, block.line(*at)))
            })
            .chain(self.torn_line())
    }

    #[must_use]
    pub fn tasks(&self) -> Vec<String> {
        let mut seen: HashSet<&str> = HashSet::new();
        let mut tasks = Vec::new();
        for block in &self.blocks {
            let mut first: Vec<(usize, &str)> = block
                .tasks
                .iter()
                .filter_map(|(task, at)| Some((*at.first()?, task.as_str())))
                .filter(|(_, task)| !seen.contains(task))
                .collect();
            first.sort_unstable();
            for (_, task) in first {
                seen.insert(task);
                tasks.push(task.to_owned());
            }
        }
        if let Some(task) = named(&self.tail)
            && !seen.contains(task.as_str())
        {
            tasks.push(task);
        }
        tasks
    }

    #[must_use]
    pub fn anchor(&self) -> Anchor {
        Anchor {
            lines: self.lines,
            head: self
                .line(self.lines)
                .map(chain::sha256_hex)
                .unwrap_or_default(),
        }
    }

    #[must_use]
    pub fn extends(&self, anchor: &Anchor) -> bool {
        anchor.lines == 0
            || self
                .line(anchor.lines)
                .is_some_and(|line| chain::sha256_hex(line) == anchor.head)
    }

    fn line(&self, number: u64) -> Option<&[u8]> {
        let (_, line) = self.after(number.checked_sub(1)?).next()?;
        Some(line)
    }

    fn torn_line(&self) -> Option<(u64, &[u8])> {
        (!self.tail.is_empty()).then_some((self.lines + 1, self.tail.as_slice()))
    }

    fn chunks(&self) -> impl Iterator<Item = &[u8]> {
        self.blocks
            .iter()
            .map(|block| block.bytes.as_slice())
            .chain(std::iter::once(self.tail.as_slice()))
    }

    fn overlap(&self) -> Vec<u8> {
        let mut overlap = Vec::new();
        if let Some(line) = self.line(self.lines) {
            overlap.extend_from_slice(line);
            overlap.push(b'\n');
        }
        overlap.extend_from_slice(&self.tail);
        overlap
    }

    fn push(&mut self, part: &[u8]) {
        self.length += part.len() as u64;
        let Some(last) = part.iter().rposition(|byte| *byte == b'\n') else {
            self.tail.extend_from_slice(part);
            return;
        };
        let (whole, rest) = part.split_at(last + 1);
        let mut lines = whole.split_inclusive(|byte| *byte == b'\n');
        if !self.tail.is_empty()
            && let Some(ending) = lines.next()
        {
            let mut line = std::mem::take(&mut self.tail);
            line.extend_from_slice(ending);
            self.add(&line);
        }
        for line in lines {
            self.add(line);
        }
        self.tail.extend_from_slice(rest);
    }

    fn add(&mut self, line: &[u8]) {
        let full = self
            .blocks
            .last()
            .is_none_or(|block| block.bytes.len() + line.len() > BLOCK_BYTES);
        if full {
            self.blocks.push(Arc::new(Block::after(self.lines)));
        }
        if let Some(block) = self.blocks.last_mut() {
            Arc::make_mut(block).add(line);
        }
        self.lines += 1;
    }
}

impl Block {
    fn after(before: u64) -> Block {
        Block {
            before,
            bytes: Vec::new(),
            ends: Vec::new(),
            tasks: HashMap::new(),
        }
    }

    fn last(&self) -> u64 {
        self.before + self.ends.len() as u64
    }

    fn line(&self, at: usize) -> &[u8] {
        let start = at
            .checked_sub(1)
            .and_then(|before| self.ends.get(before))
            .copied()
            .unwrap_or_default();
        self.ends
            .get(at)
            .and_then(|end| self.bytes.get(start..end - 1))
            .unwrap_or_default()
    }

    fn numbered(&self) -> impl Iterator<Item = (u64, &[u8])> {
        (0..self.ends.len()).map(|at| (self.before + at as u64 + 1, self.line(at)))
    }

    fn add(&mut self, line: &[u8]) {
        let room = BLOCK_BYTES.saturating_sub(self.bytes.len());
        self.bytes.reserve_exact(room.max(line.len()));
        self.bytes.extend_from_slice(line);
        let at = self.ends.len();
        self.ends.push(self.bytes.len());
        if let Some(task) = named(line) {
            self.tasks.entry(task).or_default().push(at);
        }
    }
}

fn named(line: &[u8]) -> Option<String> {
    if !line.trim_ascii_start().starts_with(b"{") {
        return None;
    }
    if let Ok(Named { task }) = serde_json::from_slice(line) {
        return task;
    }
    let value = serde_json::from_slice::<Value>(line).ok()?;
    value.get("task")?.as_str().map(str::to_owned)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn line(number: usize, task: &str) -> String {
        format!(
            "{{\"task\":\"{task}\",\"at\":{number},\"text\":\"{}\"}}\n",
            "x".repeat(400)
        )
    }

    #[test]
    fn a_text_pushed_in_parts_gives_the_lines_and_tasks_of_the_whole() {
        let mut ledger: String = (1..=6000)
            .map(|number| line(number, &format!("T{}", number % 7)))
            .collect();
        ledger.push_str("not json\n[\"T99\"]\n{\"task\":\"T50\",\"task\":\"T51\"}\n{\"task\":\"T5");
        let mut text = Text::empty(0);
        for part in ledger.as_bytes().chunks(4099) {
            text.push(part);
        }
        assert!(text.blocks.len() > 2);
        let expected: Vec<&[u8]> = chain::lines(ledger.as_bytes()).collect();
        assert_eq!(
            text.all().map(|(_, line)| line).collect::<Vec<_>>(),
            expected
        );
        assert!(text.all().map(|(at, _)| at).eq(1..=6004));
        assert_eq!(text.lines(), 6003);
        assert_eq!(
            text.tasks(),
            ["T1", "T2", "T3", "T4", "T5", "T6", "T0", "T51"]
        );
        assert_eq!(text.may_name("T3").count(), 858);
        assert!(text.after(5999).map(|(at, _)| at).eq(6000..=6003));
        assert_eq!(text.chunks().map(<[u8]>::len).sum::<usize>(), ledger.len());
        let torn = text.whole().expect_err("a torn tail");
        assert_eq!(
            torn.reason,
            LedgerReason::LedgerTorn((ledger.len() - "{\"task\":\"T5".len()) as u64).into()
        );
    }

    #[test]
    fn a_grown_text_shares_the_full_blocks_of_the_one_before_it() {
        let ledger: String = (1..=6000).map(|number| line(number, "T1")).collect();
        let mut text = Text::of(ledger.as_bytes());
        let before = text.clone();
        text.push(line(6001, "T1").as_bytes());
        let shared = before
            .blocks
            .iter()
            .zip(&text.blocks)
            .filter(|(old, new)| Arc::ptr_eq(old, new))
            .count();
        assert_eq!(shared, before.blocks.len() - 1);
        assert_eq!(before.lines(), 6000);
        assert_eq!(text.lines(), 6001);
    }

    #[test]
    fn a_text_anchors_and_extends_as_its_bytes_do() {
        let ledger = [line(1, "T1"), line(2, "T2"), line(3, "T3")].concat();
        let bytes = ledger.as_bytes();
        let text = Text::of(bytes);
        assert_eq!(text.anchor(), Anchor::of(bytes));
        assert_eq!(Text::of(b"").anchor(), Anchor::of(b""));
        for lines in 0..=4 {
            let anchor = Anchor {
                lines,
                head: chain::sha256_hex(line(2, "T2").trim_end().as_bytes()),
            };
            assert_eq!(text.extends(&anchor), anchor.extends(bytes));
        }
    }
}
