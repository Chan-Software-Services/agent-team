reasons! {
    ClockReason {
        UnknownTimeZone(String) as (name) => "unknown_time_zone", Refused, |formatter| {
            write!(
                formatter,
                "'{name}' is not an IANA time zone like Europe/London"
            )
        };
        InvalidScheduleTime(String) as (text) => "invalid_schedule_time", Refused, |formatter| {
            write!(formatter, "'{text}' is not a time of day like 09:30")
        };
        EmptySchedule => "empty_schedule", Refused, |formatter| {
            formatter.write_str("a schedule needs at least one time of day")
        };
        NoDate(String) as (at) => "no_date", Bug, |formatter| {
            write!(formatter, "{at} has no date")
        };
        DateOutOfRange(String) as (cause) => "date_out_of_range", Bug, |formatter| {
            formatter.write_str(cause)
        };
    }
}
