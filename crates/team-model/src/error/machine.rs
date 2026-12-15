reasons! {
    MachineReason {
        NoTableRow { machine: &'static str, from: &'static str, input: &'static str } as { machine, from, input } => "no_table_row", Bug, |formatter| {
            write!(formatter, "the {machine} table has no row for {input} from {from}")
        };
    }
}
