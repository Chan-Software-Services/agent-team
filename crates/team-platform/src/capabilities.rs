#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Capabilities {
    pub advisory_locks: bool,
    pub durable_append: bool,
    pub atomic_replace: bool,
}

impl Capabilities {
    pub const ALL: Capabilities = Capabilities {
        advisory_locks: true,
        durable_append: true,
        atomic_replace: true,
    };
}
