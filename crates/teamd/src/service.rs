use team_model::error::{Error, Reason};
use team_platform::Platform;

use crate::{ServiceCommand, Streams};

pub fn run(
    _platform: &dyn Platform,
    command: ServiceCommand,
    _streams: &mut Streams<'_>,
) -> Result<(), Error> {
    let verb = match command {
        ServiceCommand::Install => "install",
        ServiceCommand::Uninstall => "uninstall",
        ServiceCommand::Start => "start",
        ServiceCommand::Stop => "stop",
        ServiceCommand::Restart => "restart",
        ServiceCommand::Status { .. } => "status",
        ServiceCommand::Ensure => "ensure",
    };
    Err(Error::bug(Reason::NotBuiltYet(format!(
        "teamd service {verb}"
    ))))
}
