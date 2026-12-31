use std::fmt;
use std::time::Duration;

macro_rules! reasons {
    ($(#[$meta:meta])* $name:ident {}) => {
        $(#[$meta])*
        #[derive(Debug, Clone, PartialEq, Eq)]
        pub enum $name {}

        impl $name {
            pub const ROWS: &[(&str, $crate::error::Class)] = &[];

            #[must_use]
            pub fn id(&self) -> &'static str {
                match *self {}
            }

            #[must_use]
            pub fn class(&self) -> $crate::error::Class {
                match *self {}
            }
        }

        impl ::std::fmt::Display for $name {
            fn fmt(&self, _formatter: &mut ::std::fmt::Formatter<'_>) -> ::std::fmt::Result {
                match *self {}
            }
        }
    };
    (
        $(#[$meta:meta])*
        $name:ident {
            $(
                $variant:ident
                $(($($tuple:ty),+))?
                $({ $($field:ident: $field_type:ty),+ })?
                $(as $bind:tt)?
                => $id:literal, $class:ident, |$out:ident| $say:expr;
            )+
        }
    ) => {
        $(#[$meta])*
        #[derive(Debug, Clone, PartialEq, Eq)]
        pub enum $name {
            $($variant $(($($tuple),+))? $({ $($field: $field_type),+ })?,)+
        }

        impl $name {
            pub const ROWS: &[(&str, $crate::error::Class)] = &[$(($id, $crate::error::Class::$class)),+];

            #[must_use]
            #[allow(unused_variables)]
            pub fn id(&self) -> &'static str {
                match self {
                    $(Self::$variant $($bind)? => $id,)+
                }
            }

            #[must_use]
            #[allow(unused_variables)]
            pub fn class(&self) -> $crate::error::Class {
                match self {
                    $(Self::$variant $($bind)? => $crate::error::Class::$class,)+
                }
            }
        }

        impl ::std::fmt::Display for $name {
            fn fmt(&self, formatter: &mut ::std::fmt::Formatter<'_>) -> ::std::fmt::Result {
                match self {
                    $(Self::$variant $($bind)? => {
                        let $out = &mut *formatter;
                        $say
                    })+
                }
            }
        }
    };
}

mod clock;
mod config;
mod door;
mod effect;
mod guard;
mod harness;
mod id;
mod item;
mod lease;
mod ledger;
mod machine;
mod platform;
mod report;
mod teamd;
mod vcs;
mod word;

pub use clock::ClockReason;
pub use config::ConfigReason;
pub use door::DoorReason;
pub use effect::EffectReason;
pub use guard::GuardReason;
pub use harness::HarnessReason;
pub use id::IdReason;
pub use item::ItemReason;
pub use lease::LeaseReason;
pub use ledger::LedgerReason;
pub use machine::MachineReason;
pub use platform::PlatformReason;
pub use report::ReportReason;
pub use teamd::TeamdReason;
pub use vcs::VcsReason;
pub use word::WordReason;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Class {
    Refused,
    Conflict,
    Unavailable,
    Bug,
}

impl Class {
    pub const ALL: &[Class] = &[
        Class::Refused,
        Class::Conflict,
        Class::Unavailable,
        Class::Bug,
    ];

    #[must_use]
    pub fn exit_code(self) -> u8 {
        match self {
            Class::Refused => 1,
            Class::Conflict | Class::Unavailable => 75,
            Class::Bug => 70,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum LastLook {
    NotRunning,
    Teamd(u32),
    Failed(String),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum FileAction {
    Lock,
    Append,
    Read,
    Replace,
    CreateDirectory,
    Listen,
    Remove,
}

impl fmt::Display for FileAction {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(match self {
            FileAction::Lock => "lock",
            FileAction::Append => "append to",
            FileAction::Read => "read",
            FileAction::Replace => "replace",
            FileAction::CreateDirectory => "create the directory",
            FileAction::Listen => "listen on",
            FileAction::Remove => "remove",
        })
    }
}

const TEAM_HOME_FIX: &str = "name its checkout there, relative to your home directory: echo agent-team-records > ~/.config/agent-team/home";
const MACHINE_FIX: &str = "write one with: echo <name> > ~/.config/agent-team/machine";
const STEAL_ACCEPTING: &str = "team lease take --steal --accept-ledger";

struct Wait(Duration);

impl fmt::Display for Wait {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        if self.0.subsec_nanos() == 0 {
            write!(formatter, "{}s", self.0.as_secs())
        } else {
            write!(formatter, "{}ms", self.0.as_millis())
        }
    }
}

struct Limit(Duration);

impl fmt::Display for Limit {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        let seconds = self.0.as_secs();
        if self.0.subsec_nanos() == 0 && seconds >= 120 && seconds.is_multiple_of(60) {
            write!(formatter, "{} minutes", seconds / 60)
        } else {
            Wait(self.0).fmt(formatter)
        }
    }
}

fn write_last_look(formatter: &mut fmt::Formatter<'_>, socket: &LastLook) -> fmt::Result {
    match socket {
        LastLook::NotRunning => Ok(()),
        LastLook::Teamd(pid) => write!(
            formatter,
            "; a teamd the service does not run answers there (pid {pid})"
        ),
        LastLook::Failed(why) => write!(formatter, "; the last look at its socket: {why}"),
    }
}

struct Short<'a>(&'a str);

impl fmt::Display for Short<'_> {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(self.0.get(..12).unwrap_or(self.0))
    }
}

pub(crate) struct Age(pub(crate) Option<i64>);

impl fmt::Display for Age {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self.0 {
            Some(minutes) if minutes < 0 => write!(
                formatter,
                "{} minutes ahead of this machine's clock",
                minutes.saturating_neg()
            ),
            Some(minutes) => write!(formatter, "{minutes} minutes ago"),
            None => formatter.write_str(" minutes ago"),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Reason {
    Id(IdReason),
    Clock(ClockReason),
    Ledger(LedgerReason),
    Effect(EffectReason),
    Platform(PlatformReason),
    Teamd(TeamdReason),
    Harness(HarnessReason),
    Report(ReportReason),
    Vcs(VcsReason),
    Lease(LeaseReason),
    Guard(GuardReason),
    Item(ItemReason),
    Word(WordReason),
    Door(DoorReason),
    Config(ConfigReason),
    Machine(MachineReason),
}

pub const TABLES: &[(&str, &[(&str, Class)])] = &[
    ("id", IdReason::ROWS),
    ("clock", ClockReason::ROWS),
    ("ledger", LedgerReason::ROWS),
    ("effect", EffectReason::ROWS),
    ("platform", PlatformReason::ROWS),
    ("teamd", TeamdReason::ROWS),
    ("harness", HarnessReason::ROWS),
    ("report", ReportReason::ROWS),
    ("vcs", VcsReason::ROWS),
    ("lease", LeaseReason::ROWS),
    ("guard", GuardReason::ROWS),
    ("item", ItemReason::ROWS),
    ("word", WordReason::ROWS),
    ("door", DoorReason::ROWS),
    ("config", ConfigReason::ROWS),
    ("machine", MachineReason::ROWS),
];

impl Reason {
    #[must_use]
    pub fn id(&self) -> &str {
        match self {
            Reason::Id(reason) => reason.id(),
            Reason::Clock(reason) => reason.id(),
            Reason::Ledger(reason) => reason.id(),
            Reason::Effect(reason) => reason.id(),
            Reason::Platform(reason) => reason.id(),
            Reason::Teamd(reason) => reason.id(),
            Reason::Harness(reason) => reason.id(),
            Reason::Report(reason) => reason.id(),
            Reason::Vcs(reason) => reason.id(),
            Reason::Lease(reason) => reason.id(),
            Reason::Guard(reason) => reason.id(),
            Reason::Item(reason) => reason.id(),
            Reason::Word(reason) => reason.id(),
            Reason::Machine(reason) => reason.id(),
            Reason::Door(reason) => reason.id(),
            Reason::Config(reason) => reason.id(),
        }
    }

    #[must_use]
    pub fn class(&self) -> Class {
        match self {
            Reason::Id(reason) => reason.class(),
            Reason::Clock(reason) => reason.class(),
            Reason::Ledger(reason) => reason.class(),
            Reason::Effect(reason) => reason.class(),
            Reason::Platform(reason) => reason.class(),
            Reason::Teamd(reason) => reason.class(),
            Reason::Harness(reason) => reason.class(),
            Reason::Report(reason) => reason.class(),
            Reason::Vcs(reason) => reason.class(),
            Reason::Lease(reason) => reason.class(),
            Reason::Guard(reason) => reason.class(),
            Reason::Item(reason) => reason.class(),
            Reason::Word(reason) => reason.class(),
            Reason::Machine(reason) => reason.class(),
            Reason::Door(reason) => reason.class(),
            Reason::Config(reason) => reason.class(),
        }
    }
}

impl fmt::Display for Reason {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Reason::Id(reason) => reason.fmt(formatter),
            Reason::Clock(reason) => reason.fmt(formatter),
            Reason::Ledger(reason) => reason.fmt(formatter),
            Reason::Effect(reason) => reason.fmt(formatter),
            Reason::Platform(reason) => reason.fmt(formatter),
            Reason::Teamd(reason) => reason.fmt(formatter),
            Reason::Harness(reason) => reason.fmt(formatter),
            Reason::Report(reason) => reason.fmt(formatter),
            Reason::Vcs(reason) => reason.fmt(formatter),
            Reason::Lease(reason) => reason.fmt(formatter),
            Reason::Guard(reason) => reason.fmt(formatter),
            Reason::Item(reason) => reason.fmt(formatter),
            Reason::Word(reason) => reason.fmt(formatter),
            Reason::Machine(reason) => reason.fmt(formatter),
            Reason::Door(reason) => reason.fmt(formatter),
            Reason::Config(reason) => reason.fmt(formatter),
        }
    }
}

impl From<IdReason> for Reason {
    fn from(reason: IdReason) -> Self {
        Reason::Id(reason)
    }
}

impl From<ClockReason> for Reason {
    fn from(reason: ClockReason) -> Self {
        Reason::Clock(reason)
    }
}

impl From<LedgerReason> for Reason {
    fn from(reason: LedgerReason) -> Self {
        Reason::Ledger(reason)
    }
}

impl From<EffectReason> for Reason {
    fn from(reason: EffectReason) -> Self {
        Reason::Effect(reason)
    }
}

impl From<PlatformReason> for Reason {
    fn from(reason: PlatformReason) -> Self {
        Reason::Platform(reason)
    }
}

impl From<TeamdReason> for Reason {
    fn from(reason: TeamdReason) -> Self {
        Reason::Teamd(reason)
    }
}

impl From<HarnessReason> for Reason {
    fn from(reason: HarnessReason) -> Self {
        Reason::Harness(reason)
    }
}

impl From<ReportReason> for Reason {
    fn from(reason: ReportReason) -> Self {
        Reason::Report(reason)
    }
}

impl From<VcsReason> for Reason {
    fn from(reason: VcsReason) -> Self {
        Reason::Vcs(reason)
    }
}

impl From<LeaseReason> for Reason {
    fn from(reason: LeaseReason) -> Self {
        Reason::Lease(reason)
    }
}

impl From<GuardReason> for Reason {
    fn from(reason: GuardReason) -> Self {
        Reason::Guard(reason)
    }
}

impl From<ItemReason> for Reason {
    fn from(reason: ItemReason) -> Self {
        Reason::Item(reason)
    }
}

impl From<WordReason> for Reason {
    fn from(reason: WordReason) -> Self {
        Reason::Word(reason)
    }
}

impl From<MachineReason> for Reason {
    fn from(reason: MachineReason) -> Self {
        Reason::Machine(reason)
    }
}

impl From<DoorReason> for Reason {
    fn from(reason: DoorReason) -> Self {
        Reason::Door(reason)
    }
}

impl From<ConfigReason> for Reason {
    fn from(reason: ConfigReason) -> Self {
        Reason::Config(reason)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
#[non_exhaustive]
pub struct Error {
    pub class: Class,
    pub reason: Reason,
}

impl<R: Into<Reason>> From<R> for Error {
    fn from(reason: R) -> Self {
        let reason = reason.into();
        Self {
            class: reason.class(),
            reason,
        }
    }
}

impl Error {
    #[must_use]
    pub fn exit_code(&self) -> u8 {
        self.class.exit_code()
    }
}

impl fmt::Display for Error {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        self.reason.fmt(formatter)
    }
}

impl std::error::Error for Error {}
