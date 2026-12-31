use std::collections::{BTreeMap, HashMap};
use std::fmt;

use jiff::Timestamp;

pub(super) mod evidence;

pub const SHARD_ROWS: usize = 25;
pub const SHARD_BYTES: u64 = 80_000;
const COLUMNS: [&str; 15] = [
    "item",
    "shard",
    "project",
    "readiness",
    "state",
    "kind",
    "priority",
    "size",
    "opened",
    "takes",
    "moved",
    "waits",
    "body",
    "before",
    "summary",
];
const LIST_LINE: &str = "# queue audit list ";
const EARLIER_LINE: &str = "# earlier audit ";
const ITEMS_LINE: &str = "# items ";
const COLUMNS_LINE: &str = "# columns";
const NOT_READ: &str = "its rows not read: ";
const NONE: &str = "-";
const ROW_COLUMNS: usize = 5;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Verdict {
    Ok,
    Fix,
    Met,
    Done,
    Moot,
    Stalled,
    Dup,
    Never,
    Unread,
}

impl Verdict {
    pub const ALL: [Verdict; 9] = [
        Verdict::Ok,
        Verdict::Fix,
        Verdict::Met,
        Verdict::Done,
        Verdict::Moot,
        Verdict::Stalled,
        Verdict::Dup,
        Verdict::Never,
        Verdict::Unread,
    ];

    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            Verdict::Ok => "OK",
            Verdict::Fix => "FIX",
            Verdict::Met => "MET",
            Verdict::Done => "DONE",
            Verdict::Moot => "MOOT",
            Verdict::Stalled => "STALLED",
            Verdict::Dup => "DUP",
            Verdict::Never => "NEVER",
            Verdict::Unread => "UNREAD",
        }
    }

    fn named(name: &str) -> Option<Verdict> {
        Verdict::ALL
            .into_iter()
            .find(|verdict| verdict.name() == name)
    }

    fn is_fault(self) -> bool {
        match self {
            Verdict::Ok | Verdict::Unread => false,
            Verdict::Fix
            | Verdict::Met
            | Verdict::Done
            | Verdict::Moot
            | Verdict::Stalled
            | Verdict::Dup
            | Verdict::Never => true,
        }
    }

    fn whose(self) -> &'static [&'static str] {
        match self {
            Verdict::Ok | Verdict::Unread => &[NONE],
            Verdict::Done | Verdict::Moot => &[DANIEL],
            Verdict::Fix | Verdict::Met | Verdict::Stalled | Verdict::Dup | Verdict::Never => {
                &[COORDINATOR, DANIEL]
            }
        }
    }
}

const COORDINATOR: &str = "coordinator";
const DANIEL: &str = "daniel";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub item: String,
    pub project: String,
    pub readiness: String,
    pub state: String,
    pub kind: String,
    pub priority: String,
    pub size: String,
    pub opened: Option<String>,
    pub takes: Vec<String>,
    pub moved: Option<String>,
    pub waits: Vec<String>,
    pub body: String,
    pub bytes: u64,
    pub summary: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Earlier {
    None,
    Unread {
        task: String,
        opened: String,
        why: String,
    },
    Read {
        task: String,
        opened: String,
        verdicts: BTreeMap<String, Verdict>,
    },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Problem {
    Empty,
    Row { line: usize, fault: Fault },
    Missing { item: String },
}

impl std::error::Error for Problem {}

impl fmt::Display for Problem {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Problem::Empty => write!(f, "it holds no row"),
            Problem::Row { line, fault } => write!(f, "line {line}: {fault}"),
            Problem::Missing { item } => write!(f, "{item}: on the list, with no row"),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Fault {
    Shape {
        columns: usize,
    },
    Blank,
    Verdict {
        given: String,
    },
    Who {
        verdict: Verdict,
        given: String,
    },
    Action {
        verdict: Verdict,
    },
    Second {
        item: String,
        first: usize,
    },
    Unlisted {
        item: String,
    },
    Unsaid,
    Evidence,
    Unnamed,
    Drop,
    Fold {
        item: String,
        other: String,
        why: Unfoldable,
    },
    Amend {
        task: String,
        item: String,
    },
    Mutual {
        item: String,
        other: String,
    },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Unfoldable {
    Opened { task: String, item: String },
    Taken { carrier: String },
    States { item: String, other: String },
    Takes,
}

impl fmt::Display for Fault {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Fault::Shape { columns } => write!(f, "{columns} columns, not {ROW_COLUMNS}"),
            Fault::Blank => write!(f, "a column is empty"),
            Fault::Verdict { given } => write!(f, "no verdict is `{given}`"),
            Fault::Who { verdict, given } => write!(
                f,
                "{} takes the who `{}`, not `{given}`",
                verdict.name(),
                verdict.whose().join("` or `")
            ),
            Fault::Action { verdict } if verdict.is_fault() => {
                write!(f, "{} needs an action", verdict.name())
            }
            Fault::Action { verdict } => write!(f, "{} takes the action `-`", verdict.name()),
            Fault::Second { item, first } => {
                write!(f, "a second row for {item}, after line {first}")
            }
            Fault::Unlisted { item } => write!(f, "{item} is not on the list"),
            Fault::Unsaid => write!(f, "UNREAD says why in its evidence"),
            Fault::Evidence => write!(f, "the evidence names nothing a reader can check"),
            Fault::Unnamed => write!(f, "a DUP names the item it repeats"),
            Fault::Drop => write!(f, "a DUP whose action is a drop takes the who `{DANIEL}`"),
            Fault::Fold { item, other, why } => {
                write!(f, "the fold of {item} into {other} is Daniel's: ")?;
                match why {
                    Unfoldable::Opened { task, item } => write!(f, "{task} opened {item}"),
                    Unfoldable::Taken { carrier } => write!(f, "{carrier} takes {item}"),
                    Unfoldable::States {
                        item: held,
                        other: into,
                    } => write!(f, "{item} is {held} and {other} is {into}"),
                    Unfoldable::Takes => write!(f, "{item} takes others"),
                }
            }
            Fault::Amend { task, item } => write!(
                f,
                "{task} opened {item}, so its fault is a note to that task, never an amend"
            ),
            Fault::Mutual { item, other } => {
                write!(f, "{item} and {other} are each a DUP of the other")
            }
        }
    }
}

struct Row<'a> {
    item: &'a str,
    verdict: &'a str,
    who: &'a str,
    evidence: &'a str,
    action: &'a str,
}

pub(super) fn lines(text: &str) -> impl Iterator<Item = (usize, &str)> {
    text.lines()
        .enumerate()
        .map(|(at, line)| (at + 1, line))
        .filter(|(_, line)| !line.trim().is_empty() && !line.starts_with('#'))
}

fn row(line: &str) -> Result<Row<'_>, Fault> {
    let columns: Vec<&str> = line.split('\t').collect();
    let [item, verdict, who, evidence, action] = columns.as_slice() else {
        return Err(Fault::Shape {
            columns: columns.len(),
        });
    };
    if [item, verdict, who, evidence, action]
        .iter()
        .any(|column| column.trim().is_empty())
    {
        return Err(Fault::Blank);
    }
    Ok(Row {
        item,
        verdict,
        who,
        evidence,
        action,
    })
}

fn form(row: &Row<'_>) -> Result<Verdict, Fault> {
    let verdict = Verdict::named(row.verdict).ok_or_else(|| Fault::Verdict {
        given: row.verdict.to_owned(),
    })?;
    if !verdict.whose().contains(&row.who) {
        return Err(Fault::Who {
            verdict,
            given: row.who.to_owned(),
        });
    }
    if verdict.is_fault() == (row.action == NONE) {
        return Err(Fault::Action { verdict });
    }
    Ok(verdict)
}

pub fn verdicts(text: &str) -> Result<BTreeMap<String, Verdict>, Problem> {
    let mut seen = HashMap::new();
    let mut read = BTreeMap::new();
    for (line, text) in lines(text) {
        let at = |fault| Problem::Row { line, fault };
        let row = row(text).map_err(at)?;
        if let Some(first) = seen.insert(row.item, line) {
            return Err(at(Fault::Second {
                item: row.item.to_owned(),
                first,
            }));
        }
        read.insert(row.item.to_owned(), form(&row).map_err(at)?);
    }
    if read.is_empty() {
        return Err(Problem::Empty);
    }
    Ok(read)
}

pub(super) fn cell(value: &str) -> String {
    value.replace("\r\n", " ").replace(['\t', '\n', '\r'], " ")
}

fn joined(values: &[String], by: &str) -> String {
    if values.is_empty() {
        return NONE.to_owned();
    }
    cell(&values.join(by))
}

pub(super) fn shards(sizes: impl Iterator<Item = u64>) -> Vec<usize> {
    let mut shard = 0;
    let mut rows = 0;
    let mut bytes = 0_u64;
    sizes
        .map(|size| {
            bytes = bytes.saturating_add(size);
            rows += 1;
            if shard == 0 || rows > SHARD_ROWS || (rows > 1 && bytes > SHARD_BYTES) {
                shard += 1;
                rows = 1;
                bytes = size;
            }
            shard
        })
        .collect()
}

#[must_use]
pub fn list(at: &str, earlier: &Earlier, entries: Vec<Entry>) -> String {
    let mut entries: Vec<(String, Entry)> = entries
        .into_iter()
        .map(|entry| (joined(&entry.waits, "; "), entry))
        .collect();
    entries.sort_by(|(left_waits, left), (right_waits, right)| {
        (&left.project, left_waits, &left.item).cmp(&(&right.project, right_waits, &right.item))
    });
    let shards = shards(entries.iter().map(|(_, entry)| entry.bytes));
    let none = BTreeMap::new();
    let (named, before) = match earlier {
        Earlier::None => ("none".to_owned(), &none),
        Earlier::Unread { task, opened, why } => (
            format!("{task}, opened {opened}, {NOT_READ}{}", cell(why)),
            &none,
        ),
        Earlier::Read {
            task,
            opened,
            verdicts,
        } => (format!("{task}, opened {opened}"), verdicts),
    };
    let mut text = format!(
        "{LIST_LINE}{at}\n{EARLIER_LINE}{named}\n{ITEMS_LINE}{}, shards {}\n{COLUMNS_LINE}\t{}\n",
        entries.len(),
        shards.last().unwrap_or(&0),
        COLUMNS.join("\t")
    );
    for ((waits, entry), shard) in entries.iter().zip(shards) {
        let verdict = before
            .get(&entry.item)
            .map_or(NONE, |verdict| verdict.name());
        let cells = [
            cell(&entry.item),
            shard.to_string(),
            cell(&entry.project),
            cell(&entry.readiness),
            cell(&entry.state),
            cell(&entry.kind),
            cell(&entry.priority),
            cell(&entry.size),
            cell(entry.opened.as_deref().unwrap_or(NONE)),
            joined(&entry.takes, ","),
            cell(entry.moved.as_deref().unwrap_or(NONE)),
            waits.clone(),
            cell(&entry.body),
            verdict.to_owned(),
            cell(&entry.summary),
        ];
        text.push_str(&cells.join("\t"));
        text.push('\n');
    }
    text
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ListFault {
    Head { line: usize },
    Columns { line: usize, columns: usize },
    Twice { line: usize, item: String },
    Short { said: usize, held: usize },
}

impl std::error::Error for ListFault {}

impl fmt::Display for ListFault {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            ListFault::Head { line } => {
                write!(
                    f,
                    "line {line} is not the one `team queue audit --list` prints"
                )
            }
            ListFault::Columns { line, columns } => {
                write!(f, "line {line}: {columns} columns, not {}", COLUMNS.len())
            }
            ListFault::Twice { line, item } => write!(f, "line {line}: {item} a second time"),
            ListFault::Short { said, held } => {
                write!(f, "it says {said} items and holds {held}")
            }
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct Listed {
    item: String,
    state: String,
    opened: Option<String>,
    takes: Vec<String>,
    moved: Option<Timestamp>,
    before: Option<Verdict>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct List {
    earlier: Option<(String, Timestamp)>,
    items: Vec<Listed>,
}

fn earlier(said: &str) -> Option<Option<(String, Timestamp)>> {
    if said == "none" {
        return Some(None);
    }
    let (task, rest) = said.split_once(", opened ")?;
    match rest.split_once(", ") {
        Some((_, why)) => why.starts_with(NOT_READ).then_some(None),
        None => Some(Some((task.to_owned(), rest.parse().ok()?))),
    }
}

fn held(value: &str) -> Option<&str> {
    (value != NONE).then_some(value)
}

impl List {
    pub fn read(text: &str) -> Result<List, ListFault> {
        let mut head = text.lines();
        let mut next = |line, start: &str| {
            head.next()
                .and_then(|text| text.strip_prefix(start))
                .ok_or(ListFault::Head { line })
        };
        next(1, LIST_LINE)?;
        let earlier = earlier(next(2, EARLIER_LINE)?).ok_or(ListFault::Head { line: 2 })?;
        let said = next(3, ITEMS_LINE)?
            .split_once(',')
            .and_then(|(items, _)| items.parse().ok())
            .ok_or(ListFault::Head { line: 3 })?;
        if next(4, COLUMNS_LINE)?.trim_start() != COLUMNS.join("\t") {
            return Err(ListFault::Head { line: 4 });
        }
        let mut items: Vec<Listed> = Vec::new();
        for (line, text) in lines(text) {
            let columns: Vec<&str> = text.split('\t').collect();
            let [
                item,
                _shard,
                _project,
                _readiness,
                state,
                _kind,
                _priority,
                _size,
                opened,
                takes,
                moved,
                _waits,
                _body,
                before,
                _summary,
            ] = columns.as_slice()
            else {
                return Err(ListFault::Columns {
                    line,
                    columns: columns.len(),
                });
            };
            if items.iter().any(|held| held.item == *item) {
                return Err(ListFault::Twice {
                    line,
                    item: (*item).to_owned(),
                });
            }
            items.push(Listed {
                item: (*item).to_owned(),
                state: (*state).to_owned(),
                opened: held(opened).map(str::to_owned),
                takes: held(takes)
                    .map(|takes| takes.split(',').map(str::to_owned).collect())
                    .unwrap_or_default(),
                moved: moved.parse().ok(),
                before: Verdict::named(before),
            });
        }
        if items.len() != said {
            return Err(ListFault::Short {
                said,
                held: items.len(),
            });
        }
        Ok(List { earlier, items })
    }

    fn find(&self, item: &str) -> Option<&Listed> {
        self.items.iter().find(|listed| listed.item == item)
    }

    fn carrier(&self, item: &str) -> Option<&Listed> {
        self.items
            .iter()
            .find(|listed| listed.takes.iter().any(|taken| taken == item))
    }

    fn first_other(&self, item: &str, evidence: &str) -> Option<&Listed> {
        evidence::items(evidence)
            .filter(|named| *named != item)
            .find_map(|named| self.find(named))
    }
}

fn is_drop(action: &str) -> bool {
    action.contains("team queue drop")
        || action
            .split(|c: char| !c.is_ascii_alphabetic())
            .find(|word| !word.is_empty())
            .is_some_and(|word| word.eq_ignore_ascii_case("drop"))
}

fn fold(list: &List, item: &Listed, named: &Listed) -> Option<Fault> {
    let other = list
        .carrier(&named.item)
        .filter(|carrier| carrier.item != item.item)
        .unwrap_or(named);
    let opened = |listed: &Listed| {
        listed.opened.as_ref().map(|task| Unfoldable::Opened {
            task: task.clone(),
            item: listed.item.clone(),
        })
    };
    let why = opened(item)
        .or_else(|| {
            list.carrier(&item.item).map(|carrier| Unfoldable::Taken {
                carrier: carrier.item.clone(),
            })
        })
        .or_else(|| opened(other))
        .or_else(|| {
            (item.state != other.state).then(|| Unfoldable::States {
                item: item.state.clone(),
                other: other.state.clone(),
            })
        })
        .or_else(|| (!item.takes.is_empty()).then_some(Unfoldable::Takes))?;
    Some(Fault::Fold {
        item: item.item.clone(),
        other: other.item.clone(),
        why,
    })
}

fn judged(
    list: &List,
    item: &Listed,
    row: &Row<'_>,
    verdict: Verdict,
    dups: &mut HashMap<String, String>,
) -> Vec<Fault> {
    if verdict == Verdict::Unread {
        return if row.evidence == NONE {
            vec![Fault::Unsaid]
        } else {
            Vec::new()
        };
    }
    let mut faults = Vec::new();
    let other = list.first_other(&item.item, row.evidence);
    if other.is_none() && !evidence::holds_reference(row.evidence) {
        faults.push(Fault::Evidence);
    }
    if verdict == Verdict::Dup {
        match other {
            None => faults.push(Fault::Unnamed),
            Some(other) => {
                if row.who == COORDINATOR {
                    if is_drop(row.action) {
                        faults.push(Fault::Drop);
                    }
                    faults.extend(fold(list, item, other));
                }
                if dups.get(&other.item) == Some(&item.item) {
                    faults.push(Fault::Mutual {
                        item: item.item.clone(),
                        other: other.item.clone(),
                    });
                }
                dups.insert(item.item.clone(), other.item.clone());
            }
        }
    }
    if let Some(task) = &item.opened
        && row.action.contains("team queue amend")
    {
        faults.push(Fault::Amend {
            task: task.clone(),
            item: item.item.clone(),
        });
    }
    faults
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Counts {
    items: usize,
    verdicts: BTreeMap<Verdict, usize>,
    faults: usize,
    earlier: Option<String>,
    left_over: usize,
    coordinator: usize,
    daniel: usize,
    unread: Vec<(String, String)>,
}

impl Counts {
    fn add(&mut self, list: &List, item: &Listed, row: &Row<'_>, verdict: Verdict) {
        self.items += 1;
        *self.verdicts.entry(verdict).or_default() += 1;
        if verdict == Verdict::Unread {
            self.unread
                .push((item.item.clone(), row.evidence.to_owned()));
        }
        if !verdict.is_fault() {
            return;
        }
        self.faults += 1;
        if row.who == COORDINATOR {
            self.coordinator += 1;
        } else {
            self.daniel += 1;
        }
        let unmoved = list
            .earlier
            .as_ref()
            .zip(item.moved)
            .is_some_and(|((_, opened), moved)| moved <= *opened);
        if unmoved && item.before == Some(verdict) {
            self.left_over += 1;
        }
    }
}

impl fmt::Display for Counts {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{} items", self.items)?;
        for (at, (verdict, count)) in self.verdicts.iter().enumerate() {
            let by = if at == 0 { ':' } else { ',' };
            let name = match verdict {
                Verdict::Unread => "not read",
                Verdict::Ok
                | Verdict::Fix
                | Verdict::Met
                | Verdict::Done
                | Verdict::Moot
                | Verdict::Stalled
                | Verdict::Dup
                | Verdict::Never => verdict.name(),
            };
            write!(f, "{by} {count} {name}")?;
        }
        match &self.earlier {
            Some(task) => write!(
                f,
                "\n{} faults: {} new since {task}, {} left over",
                self.faults,
                self.faults - self.left_over,
                self.left_over
            )?,
            None => write!(
                f,
                "\n{} faults, with no earlier audit to compare with",
                self.faults
            )?,
        }
        write!(
            f,
            "\n{} for the coordinator, {} for Daniel",
            self.coordinator, self.daniel
        )?;
        for (item, why) in &self.unread {
            write!(f, "\nnot read: {item}: {why}")?;
        }
        Ok(())
    }
}

pub fn check(list: &List, text: &str) -> Result<Counts, Vec<Problem>> {
    let mut problems = Vec::new();
    let mut seen: HashMap<&str, usize> = HashMap::new();
    let mut dups = HashMap::new();
    let mut counts = Counts {
        earlier: list.earlier.as_ref().map(|(task, _)| task.clone()),
        ..Counts::default()
    };
    for (line, text) in lines(text) {
        let mut refuse = |fault| problems.push(Problem::Row { line, fault });
        let item = text.split('\t').next().unwrap_or(text);
        let first = seen.get(item).copied();
        seen.entry(item).or_insert(line);
        let row = match row(text) {
            Ok(row) => row,
            Err(fault) => {
                refuse(fault);
                continue;
            }
        };
        if let Some(first) = first {
            refuse(Fault::Second {
                item: item.to_owned(),
                first,
            });
            continue;
        }
        let verdict = form(&row).map_err(&mut refuse).ok();
        let Some(listed) = list.find(item) else {
            refuse(Fault::Unlisted {
                item: item.to_owned(),
            });
            continue;
        };
        let Some(verdict) = verdict else {
            continue;
        };
        judged(list, listed, &row, verdict, &mut dups)
            .into_iter()
            .for_each(refuse);
        counts.add(list, listed, &row, verdict);
    }
    problems.extend(
        list.items
            .iter()
            .filter(|listed| !seen.contains_key(listed.item.as_str()))
            .map(|listed| Problem::Missing {
                item: listed.item.clone(),
            }),
    );
    if problems.is_empty() {
        Ok(counts)
    } else {
        Err(problems)
    }
}
