use super::MACHINE_FIX;
use crate::ids::Adapter;

reasons! {
    IdReason {
        InvalidTaskId(String) as (text) => "invalid_task_id", Refused, |formatter| {
            write!(
                formatter,
                "'{text}' is not a task id, which looks like T<n>"
            )
        };
        InvalidTicketNumber(String) as (text) => "invalid_ticket_number", Refused, |formatter| {
            write!(
                formatter,
                "'{text}' is not a ticket number, which is two digits"
            )
        };
        InvalidAskId(String) as (id) => "invalid_ask_id", Refused, |formatter| {
            write!(
                formatter,
                "'{id}' is not an ask's id, which is a letter or digit, then letters, digits, dots, dashes and underscores, or the lone - some old lines carry"
            )
        };
        InvalidParkId(String) as (text) => "invalid_park_id", Refused, |formatter| {
            write!(
                formatter,
                "'{text}' is not a park id, which looks like <kind>-<n>, kind held, blocked, waiting, paused or asked"
            )
        };
        InvalidHandoffId(String) as (text) => "invalid_handoff_id", Refused, |formatter| {
            write!(
                formatter,
                "'{text}' is not a hand-off id, which looks like H<n>"
            )
        };
        InvalidTs(String) as (text) => "invalid_ts", Refused, |formatter| {
            write!(
                formatter,
                "'{text}' is not a UTC time like 2026-10-22T01:00:00Z"
            )
        };
        UnknownAdapter(String) as (text) => "unknown_adapter", Refused, |formatter| {
            write!(
                formatter,
                "'{text}' is not an adapter: door-discord, harness-claude-code or vcs-github"
            )
        };
        InvalidExternalId { adapter: Adapter, id: String }
            as { adapter, id }
            => "invalid_external_id", Refused, |formatter| {
            match adapter {
                Adapter::DoorDiscord => write!(
                    formatter,
                    "'{id}' is not a {adapter} id, which is a string of digits"
                ),
                Adapter::HarnessClaudeCode | Adapter::VcsGithub => {
                    write!(formatter, "a {adapter} id must not be empty")
                }
            }
        };
        NotADoor(Adapter) as (adapter) => "not_a_door", Refused, |formatter| {
            write!(
                formatter,
                "a door's reference needs a door's adapter, not {adapter}"
            )
        };
        InvalidMachineName(String) as (name) => "invalid_machine_name", Refused, |formatter| {
            write!(
                formatter,
                "~/.config/agent-team/machine names '{name}', not a lower-case kebab-case name like home-pc; {MACHINE_FIX}"
            )
        };
        InvalidProposalId(String) as (text) => "invalid_proposal_id", Refused, |formatter| {
            write!(
                formatter,
                "'{text}' is not a proposal id, which is letters, digits, dots, underscores and dashes, starts with a letter or digit and does not end in .md"
            )
        };
        InvalidFindingId(String) as (text) => "invalid_finding_id", Refused, |formatter| {
            write!(
                formatter,
                "'{text}' is not a finding id, which looks like <task>/<its review's time>/<its number>"
            )
        };
        InvalidBodyHash(String) as (text) => "invalid_body_hash", Refused, |formatter| {
            write!(
                formatter,
                "'{text}' is not a body's sha256, which is 64 lowercase hex digits"
            )
        };
        InvalidCallId(String) as (text) => "invalid_call_id", Refused, |formatter| {
            write!(
                formatter,
                "'{text}' is not a call id: a call id is 32 lowercase hex digits"
            )
        };
        InvalidItemId(String) as (id) => "invalid_item_id", Refused, |formatter| {
            write!(
                formatter,
                "'{id}' is not an item id, which looks like request/<task>/<ask id>/<asked's time>, request/<task or team>/<6 hex>, request/pr/<PR url>, request/interview/<task>/<conversation>, request/topic/<task>/<conversation>, request/walk/<task>/<walk's start>, any of the last four followed by /<time it opened again>, notice/<source>, notice/<source>/<key> or todo/<day and time>-<6 hex>"
            )
        };
        InvalidWordId(String) as (id) => "invalid_word_id", Refused, |formatter| {
            write!(
                formatter,
                "'{id}' is not a word id, which looks like <the word's kind>/<task>/<its message id>"
            )
        };
    }
}
