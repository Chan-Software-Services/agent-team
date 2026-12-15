#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[allow(
    clippy::struct_excessive_bools,
    reason = "each entry says whether one operation group behaves as the contract says"
)]
pub struct Capabilities {
    pub service_lifecycle: bool,
    pub peer_credentials: bool,
    pub process_trees: bool,
    pub service_survives_logout: bool,
    pub service_watchdog: bool,
    pub service_command_goes_on: bool,
}

impl Capabilities {
    pub const ALL: Capabilities = Capabilities {
        service_lifecycle: true,
        peer_credentials: true,
        process_trees: true,
        service_survives_logout: true,
        service_watchdog: true,
        service_command_goes_on: true,
    };
}
