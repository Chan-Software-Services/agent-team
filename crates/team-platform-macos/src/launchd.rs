use std::ffi::OsString;
use std::fmt::Write;
use std::path::{Path, PathBuf};
use std::process::ExitStatus;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use team_model::chain::sha256_hex;
use team_model::error::{Error, PlatformReason};
use team_platform::service::check_name;
use team_platform::{FileIdentity, Platform, ProcessSpec, ServiceSpec, Stdio};

pub const LIMIT: Duration = Duration::from_secs(10);

const HEADER: &str = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n\
<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n\
<plist version=\"1.0\">\n<dict>\n";

const NOT_FOUND: u8 = 113;

const DEFINITION: &str = "AGENT_TEAM_DEFINITION";

#[must_use]
pub fn agents_directory(home: &Path) -> PathBuf {
    home.join("Library").join("LaunchAgents")
}

fn unwritable(text: &str) -> Error {
    Error::from(PlatformReason::PlistUnwritable(text.to_owned()))
}

fn escaped(text: &str) -> Result<String, Error> {
    let mut out = String::with_capacity(text.len());
    for character in text.chars() {
        match character {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&apos;"),
            '\t' | '\n' => out.push(character),
            control if control.is_control() => return Err(unwritable(text)),
            other => out.push(other),
        }
    }
    Ok(out)
}

fn unescaped(text: &str) -> String {
    text.replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&apos;", "'")
        .replace("&amp;", "&")
}

fn absolute(path: &Path) -> Result<&str, Error> {
    let text = path
        .to_str()
        .ok_or_else(|| unwritable(&path.to_string_lossy()))?;
    if path.is_absolute() {
        Ok(text)
    } else {
        Err(unwritable(text))
    }
}

fn check_variable(name: &str) -> Result<(), Error> {
    let mut characters = name.chars();
    let starts = characters
        .next()
        .is_some_and(|first| first.is_ascii_alphabetic() || first == '_');
    if starts && characters.all(|rest| rest.is_ascii_alphanumeric() || rest == '_') {
        Ok(())
    } else {
        Err(Error::from(PlatformReason::InvalidVariableName(
            name.to_owned(),
        )))
    }
}

fn string(out: &mut String, indent: &str, text: &str) -> Result<(), Error> {
    let _ = writeln!(out, "{indent}<string>{}</string>", escaped(text)?);
    Ok(())
}

fn key(out: &mut String, indent: &str, name: &str) -> Result<(), Error> {
    let _ = writeln!(out, "{indent}<key>{}</key>", escaped(name)?);
    Ok(())
}

pub fn plist(spec: &ServiceSpec, state_dir: &Path) -> Result<String, Error> {
    check_name(&spec.name)?;
    let mut out = String::from(HEADER);
    key(&mut out, "\t", "Label")?;
    string(&mut out, "\t", &spec.name)?;
    key(&mut out, "\t", "ProgramArguments")?;
    out.push_str("\t<array>\n");
    string(&mut out, "\t\t", absolute(&spec.program)?)?;
    for arg in &spec.args {
        string(&mut out, "\t\t", arg)?;
    }
    out.push_str("\t</array>\n");
    key(&mut out, "\t", "EnvironmentVariables")?;
    out.push_str("\t<dict>\n");
    for (name, value) in &spec.environment {
        check_variable(name)?;
        key(&mut out, "\t\t", name)?;
        string(&mut out, "\t\t", value)?;
    }
    let environment_end = out.len();
    out.push_str("\t</dict>\n");
    if let Some(directory) = &spec.working_directory {
        key(&mut out, "\t", "WorkingDirectory")?;
        string(&mut out, "\t", absolute(directory)?)?;
    }
    for (name, path) in ["StandardOutPath", "StandardErrorPath"]
        .into_iter()
        .zip(logs(state_dir, &spec.name))
    {
        key(&mut out, "\t", name)?;
        string(&mut out, "\t", absolute(&path)?)?;
    }
    for name in ["RunAtLoad", "KeepAlive", "AbandonProcessGroup"] {
        key(&mut out, "\t", name)?;
        out.push_str("\t<true/>\n");
    }
    if let Some(limit) = spec.stop_limit {
        key(&mut out, "\t", "ExitTimeOut")?;
        let _ = writeln!(out, "\t<integer>{}</integer>", whole_seconds(limit));
    }
    key(&mut out, "\t", "ThrottleInterval")?;
    out.push_str("\t<integer>2</integer>\n</dict>\n</plist>\n");
    let digest = sha256_hex(out.as_bytes());
    let mut marker = String::new();
    key(&mut marker, "\t\t", DEFINITION)?;
    string(&mut marker, "\t\t", &digest)?;
    out.insert_str(environment_end, &marker);
    Ok(out)
}

fn whole_seconds(span: Duration) -> u64 {
    let round_up = u64::from(span.subsec_nanos() > 0);
    span.as_secs().saturating_add(round_up).max(1)
}

fn element<'text>(text: &'text str, tag: &str) -> Option<(&'text str, &'text str)> {
    let open = format!("<{tag}>");
    let close = format!("</{tag}>");
    let start = text.find(&open)? + open.len();
    let length = text[start..].find(&close)?;
    Some((
        &text[start..start + length],
        &text[start + length + close.len()..],
    ))
}

#[must_use]
pub fn logs(state_dir: &Path, name: &str) -> [PathBuf; 2] {
    ["out", "err"].map(|extension| state_dir.join(format!("{name}.{extension}")))
}

#[must_use]
pub fn environment(plist: &str) -> Vec<(String, String)> {
    let mut variables = variables(plist);
    variables.retain(|(name, _)| name != DEFINITION);
    variables
}

#[must_use]
pub fn definition(plist: &str) -> Option<String> {
    variables(plist)
        .into_iter()
        .find_map(|(name, value)| (name == DEFINITION).then_some(value))
}

fn variables(plist: &str) -> Vec<(String, String)> {
    let Some((_, after)) = plist.split_once("<key>EnvironmentVariables</key>") else {
        return Vec::new();
    };
    let Some((_, after)) = after.split_once("<dict>") else {
        return Vec::new();
    };
    let Some((mut body, _)) = after.split_once("</dict>") else {
        return Vec::new();
    };
    let mut variables = Vec::new();
    while let Some((name, after)) = element(body, "key") {
        let Some((value, after)) = element(after, "string") else {
            break;
        };
        variables.push((unescaped(name), unescaped(value)));
        body = after;
    }
    variables
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Job {
    Loaded {
        pid: Option<u32>,
        definition: Option<String>,
    },
    NotLoaded,
}

#[must_use]
pub fn parse_print(text: &str) -> Job {
    let pid = text.lines().find_map(|line| {
        line.strip_prefix("\tpid = ")
            .and_then(|pid| pid.trim().parse().ok())
            .filter(|pid| *pid != 0)
    });
    let definition = text
        .lines()
        .skip_while(|line| *line != "\tenvironment = {")
        .take_while(|line| *line != "\t}")
        .find_map(|line| {
            line.strip_prefix("\t\t")?
                .strip_prefix(DEFINITION)?
                .strip_prefix(" => ")
        })
        .map(str::to_owned);
    Job::Loaded { pid, definition }
}

#[must_use]
pub fn not_found(code: Option<i32>, output: &str) -> bool {
    code == Some(i32::from(NOT_FOUND)) || output.contains("Could not find service")
}

const MONTHS: [&str; 12] = [
    "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
];

fn days_from_civil(year: i64, month: i64, day: i64) -> i64 {
    let year = if month <= 2 { year - 1 } else { year };
    let era = year.div_euclid(400);
    let of_era = year - era * 400;
    let of_year = (153 * (month + if month > 2 { -3 } else { 9 }) + 2) / 5 + day - 1;
    let of_cycle = of_era * 365 + of_era / 4 - of_era / 100 + of_year;
    era * 146_097 + of_cycle - 719_468
}

#[must_use]
pub fn parse_lstart(text: &str) -> Option<SystemTime> {
    let words: Vec<&str> = text.split_whitespace().collect();
    let [_, month, day, time, year] = words.as_slice() else {
        return None;
    };
    let month = MONTHS.iter().position(|name| name == month)?;
    let month = i64::try_from(month).ok()? + 1;
    let day: i64 = day.parse().ok().filter(|day| (1..=31).contains(day))?;
    let year: i64 = year.parse().ok()?;
    let mut clock = time.split(':').map(str::parse::<i64>);
    let (Some(Ok(hour)), Some(Ok(minute)), Some(Ok(second)), None) =
        (clock.next(), clock.next(), clock.next(), clock.next())
    else {
        return None;
    };
    if !(0..24).contains(&hour) || !(0..60).contains(&minute) || !(0..=60).contains(&second) {
        return None;
    }
    let seconds = days_from_civil(year, month, day) * 86_400 + hour * 3_600 + minute * 60 + second;
    Some(UNIX_EPOCH + Duration::from_secs(u64::try_from(seconds).ok()?))
}

#[must_use]
pub fn parse_lsof_program(text: &str) -> Option<FileIdentity> {
    let mut lines = text.lines().skip_while(|line| *line != "ftxt").skip(1);
    let (mut device, mut inode) = (None, None);
    for line in lines.by_ref().take_while(|line| !line.starts_with('f')) {
        match line.split_at_checked(1) {
            Some(("D", value)) => {
                device = u64::from_str_radix(value.strip_prefix("0x")?, 16).ok();
            }
            Some(("i", value)) => inode = value.parse().ok(),
            _ => {}
        }
    }
    Some(FileIdentity {
        device: device?,
        inode: inode?,
    })
}

#[must_use]
pub fn parse_lsof_sockets(text: &str) -> Vec<PathBuf> {
    let mut found: Vec<PathBuf> = text
        .lines()
        .filter_map(|line| line.strip_prefix('n'))
        .filter(|name| name.starts_with('/') && !name.contains("->"))
        .map(PathBuf::from)
        .collect();
    found.sort();
    found.dedup();
    found
}

pub struct Ran {
    pub command: String,
    pub status: ExitStatus,
    pub stdout: String,
    pub stderr: String,
}

impl Ran {
    #[must_use]
    pub fn failed(&self) -> Error {
        let cause = self
            .stderr
            .lines()
            .map(str::trim)
            .find(|line| !line.is_empty())
            .map_or_else(|| self.status.to_string(), str::to_owned);
        Error::from(PlatformReason::ServiceCommandFailed {
            command: self.command.clone(),
            cause,
        })
    }
}

pub fn run(
    platform: &dyn Platform,
    program: &Path,
    args: &[&str],
    environment: &[(&str, &str)],
    limit: Duration,
) -> Result<Ran, Error> {
    let name = program
        .file_name()
        .map_or_else(|| program.to_string_lossy(), |name| name.to_string_lossy());
    let command = format!("{name} {}", args.join(" "));
    let mut spec = ProcessSpec::new(program).args(args);
    spec.environment = environment
        .iter()
        .map(|(name, value)| (OsString::from(name), OsString::from(value)))
        .collect();
    spec.stdout = Stdio::Capture;
    spec.stderr = Stdio::Capture;
    let child = platform.spawn(&spec).map_err(|error| {
        Error::from(PlatformReason::ServiceCommandFailed {
            command: command.clone(),
            cause: error.to_string(),
        })
    })?;
    let finished = platform.finish(child, Some(limit))?;
    let Some(status) = finished.status else {
        return Err(Error::from(PlatformReason::CommandTimedOut {
            command,
            limit,
        }));
    };
    Ok(Ran {
        command,
        status,
        stdout: finished.stdout,
        stderr: finished.stderr,
    })
}

pub fn checked(ran: Ran) -> Result<String, Error> {
    if ran.status.success() {
        Ok(ran.stdout)
    } else {
        Err(ran.failed())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use team_model::error::Reason;

    fn spec() -> ServiceSpec {
        ServiceSpec {
            name: "agent-team-teamd".to_owned(),
            description: "teamd".to_owned(),
            program: PathBuf::from("/opt/team/teamd"),
            args: vec!["serve".to_owned(), "a & b".to_owned()],
            environment: vec![
                ("TEAM_HOME".to_owned(), "/Users/me/team".to_owned()),
                ("WORDS".to_owned(), "<a> & \"b\" 'c'\td\ne".to_owned()),
            ],
            working_directory: Some(PathBuf::from("/Users/me")),
            watchdog: None,
            stop_limit: None,
        }
    }

    const WRITTEN: &str = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>
<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">
<plist version=\"1.0\">
<dict>
\t<key>Label</key>
\t<string>agent-team-teamd</string>
\t<key>ProgramArguments</key>
\t<array>
\t\t<string>/opt/team/teamd</string>
\t\t<string>serve</string>
\t\t<string>a &amp; b</string>
\t</array>
\t<key>EnvironmentVariables</key>
\t<dict>
\t\t<key>TEAM_HOME</key>
\t\t<string>/Users/me/team</string>
\t\t<key>WORDS</key>
\t\t<string>&lt;a&gt; &amp; &quot;b&quot; &apos;c&apos;\td
e</string>
\t\t<key>AGENT_TEAM_DEFINITION</key>
\t\t<string>0dbb1bf96ff0187aa362492e1a3752e0312cdc212b16a64d6e4bd37643c12b9d</string>
\t</dict>
\t<key>WorkingDirectory</key>
\t<string>/Users/me</string>
\t<key>StandardOutPath</key>
\t<string>/Users/me/.local/state/agent-team/agent-team-teamd.out</string>
\t<key>StandardErrorPath</key>
\t<string>/Users/me/.local/state/agent-team/agent-team-teamd.err</string>
\t<key>RunAtLoad</key>
\t<true/>
\t<key>KeepAlive</key>
\t<true/>
\t<key>AbandonProcessGroup</key>
\t<true/>
\t<key>ThrottleInterval</key>
\t<integer>2</integer>
</dict>
</plist>
";

    fn state() -> PathBuf {
        PathBuf::from("/Users/me/.local/state/agent-team")
    }

    #[test]
    fn the_plist_holds_every_key_with_its_text_escaped() {
        assert_eq!(plist(&spec(), &state()).expect("the plist"), WRITTEN);
    }

    #[test]
    fn a_watchdog_changes_nothing_in_the_plist() {
        let watched = ServiceSpec {
            watchdog: Some(Duration::from_secs(900)),
            ..spec()
        };
        assert_eq!(plist(&watched, &state()).expect("the plist"), WRITTEN);
    }

    #[test]
    fn a_stop_limit_is_launchds_exit_time_out_in_whole_seconds_rounded_up() {
        for (limit, seconds) in [
            (team_platform::STOP_LIMIT, 330),
            (Duration::from_millis(1200), 2),
        ] {
            let limited = ServiceSpec {
                stop_limit: Some(limit),
                ..spec()
            };
            let text = plist(&limited, &state()).expect("the plist");
            let wanted = format!(
                "\t<key>AbandonProcessGroup</key>\n\t<true/>\n\t<key>ExitTimeOut</key>\n\t<integer>{seconds}</integer>\n\t<key>ThrottleInterval</key>\n"
            );
            assert!(text.contains(&wanted), "{text}");
            assert_ne!(definition(&text), definition(WRITTEN));
        }
        assert!(!WRITTEN.contains("ExitTimeOut"));
    }

    #[test]
    fn a_plist_without_a_working_directory_names_none() {
        let spec = ServiceSpec {
            working_directory: None,
            environment: Vec::new(),
            ..spec()
        };
        let text = plist(&spec, &state()).expect("the plist");
        assert!(!text.contains("WorkingDirectory"), "{text}");
        assert_eq!(environment(&text), Vec::new());
    }

    #[test]
    fn two_definitions_are_marked_apart() {
        let mark = |spec: &ServiceSpec| definition(&plist(spec, &state()).expect("the plist"));
        let other = ServiceSpec {
            args: vec!["serve".to_owned()],
            ..spec()
        };
        assert!(mark(&spec()).is_some());
        assert_ne!(mark(&spec()), mark(&other));
        assert_eq!(definition("<plist></plist>"), None);
    }

    #[test]
    fn the_environment_reads_back_unescaped() {
        let text = plist(&spec(), &state()).expect("the plist");
        assert_eq!(environment(&text), spec().environment);
        assert_eq!(environment("<plist></plist>"), Vec::new());
    }

    #[test]
    fn a_control_character_is_refused() {
        for (bad, text) in [
            (
                ServiceSpec {
                    args: vec!["a\rb".to_owned()],
                    ..spec()
                },
                "a\rb",
            ),
            (
                ServiceSpec {
                    environment: vec![("A".to_owned(), "x\u{1b}y".to_owned())],
                    ..spec()
                },
                "x\u{1b}y",
            ),
            (
                ServiceSpec {
                    working_directory: Some(PathBuf::from("/tmp/a\u{7}")),
                    ..spec()
                },
                "/tmp/a\u{7}",
            ),
        ] {
            let refused = plist(&bad, &state()).expect_err("a control character");
            assert_eq!(
                refused.reason,
                Reason::from(PlatformReason::PlistUnwritable(text.to_owned()))
            );
        }
    }

    #[test]
    fn a_relative_path_a_bad_name_or_variable_is_refused() {
        let relative = ServiceSpec {
            program: PathBuf::from("bin/teamd"),
            ..spec()
        };
        assert_eq!(
            plist(&relative, &state()).expect_err("relative").reason,
            Reason::from(PlatformReason::PlistUnwritable("bin/teamd".to_owned()))
        );
        let named = ServiceSpec {
            name: "a/b".to_owned(),
            ..spec()
        };
        assert_eq!(
            plist(&named, &state()).expect_err("a bad name").reason,
            Reason::from(PlatformReason::InvalidServiceName("a/b".to_owned()))
        );
        let variable = ServiceSpec {
            environment: vec![("TEAM-HOME".to_owned(), "x".to_owned())],
            ..spec()
        };
        assert_eq!(
            plist(&variable, &state())
                .expect_err("a bad variable")
                .reason,
            Reason::from(PlatformReason::InvalidVariableName("TEAM-HOME".to_owned()))
        );
    }

    const PRINTED_RUNNING: &str = "gui/501/agent-team-teamd = {
\tactive count = 1
\tpath = /Users/me/Library/LaunchAgents/agent-team-teamd.plist
\ttype = LaunchAgent
\tstate = running

\tprogram = /opt/team/teamd
\targuments = {
\t\t/opt/team/teamd
\t\tserve
\t}

\tinherited environment = {
\t\tAGENT_TEAM_DEFINITION => inherited
\t}

\tenvironment = {
\t\tpid => 7
\t\tAGENT_TEAM_DEFINITION => 0dbb1bf9
\t}

\tpid = 4242
\timmediate reason = speculative
\tlast exit code = (never exited)
}
";

    const PRINTED_WAITING: &str = "gui/501/agent-team-teamd = {
\tactive count = 0
\tpath = /Users/me/Library/LaunchAgents/agent-team-teamd.plist
\ttype = LaunchAgent
\tstate = not running

\tprogram = /opt/team/teamd
\tlast exit code = 1
}
";

    #[test]
    fn print_names_the_pid_and_the_definition_of_a_running_job() {
        assert_eq!(
            parse_print(PRINTED_RUNNING),
            Job::Loaded {
                pid: Some(4242),
                definition: Some("0dbb1bf9".to_owned()),
            }
        );
    }

    #[test]
    fn print_of_a_loaded_job_with_no_process_names_no_pid() {
        assert_eq!(
            parse_print(PRINTED_WAITING),
            Job::Loaded {
                pid: None,
                definition: None,
            }
        );
    }

    #[test]
    fn print_of_an_unloaded_job_is_not_found() {
        let said = "Bad request.\nCould not find service \"agent-team-teamd\" in domain for user gui: 501\n";
        assert!(not_found(Some(113), said));
        assert!(not_found(Some(113), ""));
        assert!(not_found(Some(1), said));
        assert!(!not_found(
            Some(5),
            "Bootstrap failed: 5: Input/output error\n"
        ));
        assert!(!not_found(None, ""));
    }

    #[test]
    fn lstart_reads_as_utc() {
        assert_eq!(
            parse_lstart("Thu Dec  4 10:22:33 2026\n"),
            Some(UNIX_EPOCH + Duration::from_secs(1_796_379_753))
        );
        assert_eq!(parse_lstart("Thu Jan  1 00:00:00 1970"), Some(UNIX_EPOCH));
        assert_eq!(
            parse_lstart("Tue Feb 29 23:59:59 2028"),
            Some(UNIX_EPOCH + Duration::from_secs(1_835_481_599))
        );
    }

    #[test]
    fn lstart_refuses_other_text() {
        for text in [
            "",
            "Thu Dec  4 10:22 2026",
            "Thu Foo  4 10:22:33 2026",
            "Thu Dec 32 10:22:33 2026",
            "Thu Dec  4 24:00:00 2026",
            "Wed Dec 31 23:59:59 1969",
            "Thu Dec  4 10:22:33 2026 extra",
        ] {
            assert_eq!(parse_lstart(text), None, "{text:?}");
        }
    }

    #[test]
    fn lsof_program_reads_the_first_txt_set() {
        let text = "p4242\nfcwd\nD0x1000004\ni2\nftxt\nD0x100000a\ni67890\nftxt\nD0x1\ni3\n";
        assert_eq!(
            parse_lsof_program(text),
            Some(FileIdentity {
                device: 0x0100_000a,
                inode: 67890
            })
        );
    }

    #[test]
    fn lsof_program_reads_a_txt_set_that_ends_the_text() {
        assert_eq!(
            parse_lsof_program("p1\nftxt\nD0xff\ni9"),
            Some(FileIdentity {
                device: 255,
                inode: 9
            })
        );
    }

    #[test]
    fn lsof_program_is_none_without_a_usable_txt_set() {
        for text in [
            "",
            "p4242\nfcwd\nD0x1000004\ni2\n",
            "p4242\nftxt\ni67890\n",
            "p4242\nftxt\nD0x1000004\n",
            "p4242\nftxt\nD0x1000004\nfcwd\ni2\n",
            "p4242\nftxt\nD1000004\ni2\n",
            "p4242\nftxt\nD0xzz\ni2\n",
            "p4242\nftxt\nD0x1\nixyz\n",
            "lsof: no such process\n",
            "\u{0}\u{1}garbage",
        ] {
            assert_eq!(parse_lsof_program(text), None, "{text:?}");
        }
    }
}
