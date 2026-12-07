use crate::error::{Error, Reason};
use crate::event::{Event, EventKind};
use crate::ids::{ItemId, Ts};
use crate::lifecycle::named;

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
        Error::refused(match self {
            ItemRefusal::NeverOpened => Reason::ItemNeverOpened(item),
            ItemRefusal::OpenedAlready => Reason::ItemOpenedAlready(item),
            ItemRefusal::NotSurfaced => Reason::ItemNotSurfaced(item),
            ItemRefusal::AnsweredAlready => Reason::ItemAnsweredAlready(item),
            ItemRefusal::ExpiredAlready => Reason::ItemExpiredAlready(item),
            ItemRefusal::ClosedAlready => Reason::ItemClosedAlready(item),
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Items {
    items: Vec<(ItemId, ItemState)>,
    asked: Vec<(String, String, Ts)>,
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
        self.items
            .iter()
            .find(|(known, _)| known == item)
            .map(|(_, state)| *state)
    }

    pub fn step(&mut self, item: &ItemId, input: ItemInput) -> Result<ItemState, Error> {
        let from = self.state(item);
        let to = transition(from, input)
            .unwrap_or(Err(ItemRefusal::NeverOpened))
            .map_err(|refusal| refusal.error(item))?;
        match self.items.iter_mut().find(|(known, _)| known == item) {
            Some(entry) => entry.1 = to,
            None => self.items.push((item.clone(), to)),
        }
        Ok(to)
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
                .asked
                .iter()
                .rev()
                .find(|(task, id, _)| task == event.task.as_str() && *id == answered.id)
                .and_then(|(_, _, at)| ItemId::ask(&event.task, &answered.id, at).ok())
                .map(|item| (item, ItemInput::Answer));
        }
        None
    }

    pub fn apply(&mut self, event: &Event) -> Option<Result<ItemState, Error>> {
        let (item, input) = self.input(event)?;
        let stepped = self.step(&item, input);
        if let (EventKind::Asked(asked), Ok(_)) = (&event.kind, &stepped) {
            self.asked.push((
                event.task.as_str().to_owned(),
                asked.id.clone(),
                event.ts.clone(),
            ));
        }
        Some(stepped)
    }

    #[must_use]
    pub fn items(&self) -> &[(ItemId, ItemState)] {
        &self.items
    }
}
