reasons! {
    ReportReason {
        NoSuchReport { task: String, id: String }
            as { task, id }
            => "no_such_report", Refused, |formatter| {
            write!(
                formatter,
                "no report {id} is logged in {task}: teamd logs a report before its notice names it, and a refused report logs nothing"
            )
        };
        ReportFromNoLaunch(Option<u32>) as (pid) => "report_from_no_launch", Refused, |formatter| {
            let pid = pid.map_or_else(|| "unknown".to_owned(), |pid| pid.to_string());
            write!(
                formatter,
                "the report's sender (pid {pid}) runs in no launch's process tree, so teamd takes no report from it"
            )
        };
        ReportIdUnsafe(String) as (id) => "report_id_unsafe", Refused, |formatter| {
            write!(
                formatter,
                "{id:?} is no report id, which is the report's UTC second as YYYYMMDDTHHMMSSZ, '-' and six lowercase hex digits"
            )
        };
        ReportIdTaken(String) as (id) => "report_id_taken", Refused, |formatter| {
            write!(
                formatter,
                "report id {id} is another report's in the ledger"
            )
        };
        AppendedButMissing(String) as (id) => "appended_but_missing", Bug, |formatter| {
            write!(
                formatter,
                "the report {id} was appended, and the ledger holds none of it"
            )
        };
    }
}
