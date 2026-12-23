use std::path::PathBuf;
use std::time::Duration;

use super::FileAction;
use super::MACHINE_FIX;
use super::TEAM_HOME_FIX;
use super::Wait;

reasons! {
    PlatformReason {
        HomeUnset => "home_unset", Refused, |formatter| {
            formatter.write_str("HOME names no directory, so the team's paths have no home to start from")
        };
        RuntimeDirUnnamed => "runtime_dir_unnamed", Refused, |formatter| {
            formatter.write_str(
                "TEAM_RUNTIME_DIR names no absolute directory, so the door cannot find teamd; run teamd service ensure, which writes it into the door's unit",
            )
        };
        TeamHomeUnnamed => "team_home_unnamed", Refused, |formatter| {
            write!(
                formatter,
                "neither TEAM_HOME nor ~/.config/agent-team/home names the team home; {TEAM_HOME_FIX}"
            )
        };
        TeamHomeSettingEmpty => "team_home_setting_empty", Refused, |formatter| {
            write!(
                formatter,
                "the setting ~/.config/agent-team/home names no team home; {TEAM_HOME_FIX}"
            )
        };
        TeamHomeNotADirectory(PathBuf) as (path) => "team_home_not_a_directory", Refused, |formatter| {
            write!(
                formatter,
                "the team home {}, named by ~/.config/agent-team/home, is not a directory; {TEAM_HOME_FIX}",
                path.display()
            )
        };
        TeamHomeVariableNotADirectory(PathBuf) as (path)
            => "team_home_variable_not_a_directory", Refused, |formatter| {
            write!(formatter, "the team home {} is not a directory", path.display())
        };
        MachineUnnamed => "machine_unnamed", Refused, |formatter| {
            write!(formatter, "this machine has no team name; {MACHINE_FIX}")
        };
        LockWaitExpired { path: PathBuf, wait: Duration }
            as { path, wait }
            => "lock_wait_expired", Conflict, |formatter| {
            write!(
                formatter,
                "could not take the lock on {} within {}",
                path.display(),
                Wait(*wait)
            )
        };
        PathUnavailable { action: FileAction, path: PathBuf, cause: String }
            as { action, path, cause }
            => "path_unavailable", Unavailable, |formatter| {
            write!(formatter, "could not {action} {}: {cause}", path.display())
        };
        LineHoldsNewline(PathBuf) as (path) => "line_holds_newline", Bug, |formatter| {
            write!(
                formatter,
                "a line appended to {} must hold no newline",
                path.display()
            )
        };
        OutsideFakeRoot { path: PathBuf, root: PathBuf }
            as { path, root }
            => "outside_fake_root", Refused, |formatter| {
            write!(
                formatter,
                "the fake platform refuses {}, which is outside its root {}",
                path.display(),
                root.display()
            )
        };
        NoPlatformAdapter(String) as (os) => "no_platform_adapter", Unavailable, |formatter| {
            write!(formatter, "no platform adapter for {os}")
        };
        SocketPathTooLong { path: PathBuf, limit: usize }
            as { path, limit }
            => "socket_path_too_long", Unavailable, |formatter| {
            write!(
                formatter,
                "the socket path {} is longer than a Unix socket takes ({limit} bytes)",
                path.display()
            )
        };
        SocketServed(PathBuf) as (path) => "socket_served", Conflict, |formatter| {
            write!(
                formatter,
                "a process already answers on the socket {}",
                path.display()
            )
        };
        PeerUnreadable(String) as (cause) => "peer_unreadable", Unavailable, |formatter| {
            write!(formatter, "{cause}")
        };
        SpawnFailed { program: PathBuf, cause: String }
            as { program, cause }
            => "spawn_failed", Unavailable, |formatter| {
            write!(formatter, "could not start {}: {cause}", program.display())
        };
        SignalFailed { group: u32, signal: String, cause: String }
            as { group, signal, cause }
            => "signal_failed", Unavailable, |formatter| {
            write!(
                formatter,
                "could not send SIG{signal} to process group {group}: {cause}"
            )
        };
        WaitFailed { pid: u32, cause: String }
            as { pid, cause }
            => "wait_failed", Unavailable, |formatter| {
            write!(formatter, "could not wait for process {pid}: {cause}")
        };
        InvalidServiceName(String) as (name) => "invalid_service_name", Refused, |formatter| {
            write!(
                formatter,
                "'{name}' is not a service name, which is letters, digits, '-', '_' and '.', not starting with '.'"
            )
        };
        ServiceNotInstalled(String) as (name) => "service_not_installed", Refused, |formatter| {
            write!(formatter, "no service named {name} is installed")
        };
        ServiceCommandFailed { command: String, cause: String }
            as { command, cause }
            => "service_command_failed", Unavailable, |formatter| {
            write!(formatter, "{command} failed: {cause}")
        };
        ServiceNotifyFailed { cause: String }
            as { cause }
            => "service_notify_failed", Unavailable, |formatter| {
            write!(formatter, "could not notify the service manager: {cause}")
        };
        ServiceStillActive { name: String, pid: Option<u32> }
            as { name, pid }
            => "service_still_active", Unavailable, |formatter| {
            match pid {
                Some(pid) => write!(
                    formatter,
                    "{name} is still active after its stop (pid {pid})"
                ),
                None => write!(formatter, "{name} is still active after its stop"),
            }
        };
        UnitPathUnwritable(PathBuf) as (path) => "unit_path_unwritable", Refused, |formatter| {
            write!(
                formatter,
                "the path {} cannot go in a unit file, which takes an absolute UTF-8 path with no control character and no trailing space or backslash",
                path.display()
            )
        };
        PlistUnwritable(String) as (text) => "plist_unwritable", Refused, |formatter| {
            write!(
                formatter,
                "{text:?} cannot go in a launchd plist, which takes UTF-8 text with no control character but a tab or a newline, and an absolute path for the program and the working directory"
            )
        };
        InvalidVariableName(String) as (name) => "invalid_variable_name", Refused, |formatter| {
            write!(
                formatter,
                "'{name}' is not an environment variable name, which is letters, digits and '_', not starting with a digit"
            )
        };
        CommandTimedOut { command: String, limit: Duration }
            as { command, limit }
            => "command_timed_out", Unavailable, |formatter| {
            write!(formatter, "{command} did not end within {}", Wait(*limit))
        };
        ListenerNotAdopted { path: PathBuf, cause: String }
            as { path, cause }
            => "listener_not_adopted", Bug, |formatter| {
            write!(
                formatter,
                "could not hand the listener at {} to the runtime: {cause}",
                path.display()
            )
        };
        CurrentDirectoryUnreadable(String)
            as (cause)
            => "current_directory_unreadable", Bug, |formatter| {
            write!(formatter, "could not read the current directory: {cause}")
        };
        RandomBytesUnavailable { what: String, cause: String }
            as { what, cause }
            => "random_bytes_unavailable", Unavailable, |formatter| {
            write!(formatter, "no random bytes for {what}: {cause}")
        };
    }
}
