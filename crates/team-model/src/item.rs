use crate::error::{Error, ItemReason};
use crate::event::{Event, EventKind};
use crate::ids::{ItemId, TaskId};
use crate::lifecycle::named;
use crate::store::{Store, stepped};

named! {
    ItemState {
        Opened = "opened",
        Surfaced = "surfaced",
        Reminded = "reminded",
        Answered = "answered",
        Expired = "expired",
        Closed = "closed",
    },
    ItemInput {
        Open = "open",
        Surface = "surface",
        Remind = "remind",
        Answer = "answer",
        Expire = "expire",
        Close = "close",
    },
    ItemRefusal {
        NeverOpened = "never-opened",
        OpenedAlready = "opened-already",
        NotSurfaced = "not-surfaced",
        AnsweredAlready = "answered-already",
        ExpiredAlready = "expired-already",
        ClosedAlready = "closed-already",
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Transition {
    pub from: Option<ItemState>,
    pub input: ItemInput,
    pub to: Result<ItemState, ItemRefusal>,
}

const fn row(
    from: Option<ItemState>,
    input: ItemInput,
    to: Result<ItemState, ItemRefusal>,
) -> Transition {
    Transition { from, input, to }
}

const NONE: Option<ItemState> = None;
const OPENED: Option<ItemState> = Some(ItemState::Opened);
const SURFACED: Option<ItemState> = Some(ItemState::Surfaced);
const REMINDED: Option<ItemState> = Some(ItemState::Reminded);
const ANSWERED: Option<ItemState> = Some(ItemState::Answered);
const EXPIRED: Option<ItemState> = Some(ItemState::Expired);
const CLOSED: Option<ItemState> = Some(ItemState::Closed);

pub static TABLE: &[Transition] = &[
    row(NONE, ItemInput::Open, Ok(ItemState::Opened)),
    row(NONE, ItemInput::Surface, Err(ItemRefusal::NeverOpened)),
    row(NONE, ItemInput::Remind, Err(ItemRefusal::NeverOpened)),
    row(NONE, ItemInput::Answer, Err(ItemRefusal::NeverOpened)),
    row(NONE, ItemInput::Expire, Err(ItemRefusal::NeverOpened)),
    row(NONE, ItemInput::Close, Err(ItemRefusal::NeverOpened)),
    row(OPENED, ItemInput::Open, Err(ItemRefusal::OpenedAlready)),
    row(OPENED, ItemInput::Surface, Ok(ItemState::Surfaced)),
    row(OPENED, ItemInput::Remind, Err(ItemRefusal::NotSurfaced)),
    row(OPENED, ItemInput::Answer, Ok(ItemState::Answered)),
    row(OPENED, ItemInput::Expire, Ok(ItemState::Expired)),
    row(OPENED, ItemInput::Close, Ok(ItemState::Closed)),
    row(SURFACED, ItemInput::Open, Err(ItemRefusal::OpenedAlready)),
    row(SURFACED, ItemInput::Surface, Ok(ItemState::Surfaced)),
    row(SURFACED, ItemInput::Remind, Ok(ItemState::Reminded)),
    row(SURFACED, ItemInput::Answer, Ok(ItemState::Answered)),
    row(SURFACED, ItemInput::Expire, Ok(ItemState::Expired)),
    row(SURFACED, ItemInput::Close, Ok(ItemState::Closed)),
    row(REMINDED, ItemInput::Open, Err(ItemRefusal::OpenedAlready)),
    row(REMINDED, ItemInput::Surface, Ok(ItemState::Surfaced)),
    row(REMINDED, ItemInput::Remind, Ok(ItemState::Reminded)),
    row(REMINDED, ItemInput::Answer, Ok(ItemState::Answered)),
    row(REMINDED, ItemInput::Expire, Ok(ItemState::Expired)),
    row(REMINDED, ItemInput::Close, Ok(ItemState::Closed)),
    row(ANSWERED, ItemInput::Open, Err(ItemRefusal::OpenedAlready)),
    row(
        ANSWERED,
        ItemInput::Surface,
        Err(ItemRefusal::AnsweredAlready),
    ),
    row(
        ANSWERED,
        ItemInput::Remind,
        Err(ItemRefusal::AnsweredAlready),
    ),
    row(ANSWERED, ItemInput::Answer, Ok(ItemState::Answered)),
    row(
        ANSWERED,
        ItemInput::Expire,
        Err(ItemRefusal::AnsweredAlready),
    ),
    row(ANSWERED, ItemInput::Close, Ok(ItemState::Closed)),
    row(EXPIRED, ItemInput::Open, Err(ItemRefusal::OpenedAlready)),
    row(
        EXPIRED,
        ItemInput::Surface,
        Err(ItemRefusal::ExpiredAlready),
    ),
    row(EXPIRED, ItemInput::Remind, Err(ItemRefusal::ExpiredAlready)),
    row(EXPIRED, ItemInput::Answer, Err(ItemRefusal::ExpiredAlready)),
    row(EXPIRED, ItemInput::Expire, Err(ItemRefusal::ExpiredAlready)),
    row(EXPIRED, ItemInput::Close, Ok(ItemState::Closed)),
    row(CLOSED, ItemInput::Open, Err(ItemRefusal::OpenedAlready)),
    row(CLOSED, ItemInput::Surface, Err(ItemRefusal::ClosedAlready)),
    row(CLOSED, ItemInput::Remind, Err(ItemRefusal::ClosedAlready)),
    row(CLOSED, ItemInput::Answer, Err(ItemRefusal::ClosedAlready)),
    row(CLOSED, ItemInput::Expire, Err(ItemRefusal::ClosedAlready)),
    row(CLOSED, ItemInput::Close, Err(ItemRefusal::ClosedAlready)),
];

#[must_use]
pub fn transition(
    from: Option<ItemState>,
    input: ItemInput,
) -> Option<Result<ItemState, ItemRefusal>> {
    TABLE
        .iter()
        .find(|row| row.from == from && row.input == input)
        .map(|row| row.to)
}

impl ItemRefusal {
    #[must_use]
    pub fn error(self, item: &ItemId) -> Error {
        let item = item.to_string();
        Error::from(match self {
            ItemRefusal::NeverOpened => ItemReason::ItemNeverOpened(item),
            ItemRefusal::OpenedAlready => ItemReason::ItemOpenedAlready(item),
            ItemRefusal::NotSurfaced => ItemReason::ItemNotSurfaced(item),
            ItemRefusal::AnsweredAlready => ItemReason::ItemAnsweredAlready(item),
            ItemRefusal::ExpiredAlready => ItemReason::ItemExpiredAlready(item),
            ItemRefusal::ClosedAlready => ItemReason::ItemClosedAlready(item),
        })
    }
}

pub fn step(from: Option<ItemState>, item: &ItemId, input: ItemInput) -> Result<ItemState, Error> {
    stepped(
        "item",
        from.map(ItemState::name),
        input.name(),
        transition(from, input),
        |refusal| refusal.error(item),
    )
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Asked {
    latest: Store<(TaskId, String), ItemId>,
}

impl Asked {
    #[must_use]
    pub fn new() -> Asked {
        Asked::default()
    }

    #[must_use]
    pub fn input(&self, event: &Event) -> Option<(ItemId, ItemInput)> {
        let named = |item: &ItemId, input| Some((item.clone(), input));
        if let EventKind::ItemOpened(opened) = &event.kind {
            return named(&opened.item, ItemInput::Open);
        }
        if let EventKind::ItemSurfaced(surfaced) = &event.kind {
            return named(&surfaced.item, ItemInput::Surface);
        }
        if let EventKind::ItemReminded(reminded) = &event.kind {
            return named(&reminded.item, ItemInput::Remind);
        }
        if let EventKind::ItemExpired(expired) = &event.kind {
            return named(&expired.item, ItemInput::Expire);
        }
        if let EventKind::ItemClosed(closed) = &event.kind {
            return named(&closed.item, ItemInput::Close);
        }
        if let EventKind::Asked(asked) = &event.kind {
            return ItemId::ask(&event.task, &asked.id, &event.ts)
                .ok()
                .map(|item| (item, ItemInput::Open));
        }
        if let EventKind::Answered(answered) = &event.kind {
            return self
                .latest
                .get(&(event.task.clone(), answered.id.clone()))
                .map(|item| (item.clone(), ItemInput::Answer));
        }
        None
    }

    pub fn opened(&mut self, event: &Event, item: &ItemId) {
        if let EventKind::Asked(asked) = &event.kind {
            self.latest
                .put((event.task.clone(), asked.id.clone()), item.clone());
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Items {
    items: Store<ItemId, ItemState>,
    asked: Asked,
}

impl Items {
    #[must_use]
    pub fn new() -> Items {
        Items::default()
    }

    #[must_use]
    pub fn fold<'event>(events: impl IntoIterator<Item = &'event Event>) -> Items {
        let mut items = Items::new();
        for event in events {
            let _refused = items.apply(event);
        }
        items
    }

    #[must_use]
    pub fn state(&self, item: &ItemId) -> Option<ItemState> {
        self.items.get(item).copied()
    }

    pub fn step(&mut self, item: &ItemId, input: ItemInput) -> Result<ItemState, Error> {
        let to = step(self.state(item), item, input)?;
        match self.items.get_mut(item) {
            Some(state) => *state = to,
            None => self.items.put(item.clone(), to),
        }
        Ok(to)
    }

    #[must_use]
    pub fn input(&self, event: &Event) -> Option<(ItemId, ItemInput)> {
        self.asked.input(event)
    }

    pub fn apply(&mut self, event: &Event) -> Option<Result<ItemState, Error>> {
        let (item, input) = self.input(event)?;
        let stepped = self.step(&item, input);
        if stepped.is_ok() {
            self.asked.opened(event, &item);
        }
        Some(stepped)
    }

    pub fn items(&self) -> impl Iterator<Item = (&ItemId, &ItemState)> {
        self.items.iter()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum NoticePost {
    Coordinator,
    Digest,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum NoticeEnd {
    Edit,
    Post,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct NoticeSource {
    pub name: &'static str,
    pub post: NoticePost,
    pub retry_open: bool,
    pub end: Option<NoticeEnd>,
    pub unposted_end: bool,
    pub retry_end: bool,
    pub holding: bool,
    pub judged_by_teamd: bool,
}

const fn source(
    name: &'static str,
    post: NoticePost,
    retry_open: bool,
    end: Option<NoticeEnd>,
    (unposted_end, retry_end, holding): (bool, bool, bool),
) -> NoticeSource {
    NoticeSource {
        name,
        post,
        retry_open,
        end,
        unposted_end,
        retry_end,
        holding,
        judged_by_teamd: false,
    }
}

const fn teamds(row: NoticeSource) -> NoticeSource {
    NoticeSource {
        judged_by_teamd: true,
        ..row
    }
}

pub static NOTICE_SOURCES: &[NoticeSource] = &[
    source(
        "health",
        NoticePost::Coordinator,
        true,
        Some(NoticeEnd::Edit),
        (false, false, true),
    ),
    source(
        "offline",
        NoticePost::Coordinator,
        false,
        Some(NoticeEnd::Post),
        (true, false, true),
    ),
    source(
        "login-refused",
        NoticePost::Coordinator,
        true,
        None,
        (false, false, true),
    ),
    teamds(source(
        "uptime",
        NoticePost::Coordinator,
        true,
        Some(NoticeEnd::Post),
        (false, true, true),
    )),
    source(
        "quota",
        NoticePost::Digest,
        true,
        None,
        (false, false, false),
    ),
    source(
        "github",
        NoticePost::Digest,
        true,
        None,
        (false, false, false),
    ),
    source("tmp", NoticePost::Digest, true, None, (false, false, true)),
    teamds(source(
        "door",
        NoticePost::Coordinator,
        true,
        None,
        (false, false, false),
    )),
    teamds(source(
        "word",
        NoticePost::Coordinator,
        true,
        None,
        (false, false, false),
    )),
];

#[must_use]
pub fn notice_source(name: &str) -> Option<&'static NoticeSource> {
    NOTICE_SOURCES.iter().find(|row| row.name == name)
}

pub fn notice_id(source: &str, key: &str) -> Result<ItemId, Error> {
    if key == source {
        ItemId::new(format!("notice/{source}"))
    } else {
        ItemId::new(format!("notice/{source}/{key}"))
    }
}
