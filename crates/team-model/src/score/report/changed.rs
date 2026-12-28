use std::collections::{BTreeMap, BTreeSet};

use super::table;

pub(super) const ROUTE_TABLE: &str = "Where each case went";

pub(in super::super) type Routes = BTreeMap<String, String>;

pub(in super::super) fn routes<'a>(report: impl IntoIterator<Item = &'a str>) -> Option<Routes> {
    let title = format!("## {ROUTE_TABLE}");
    let mut lines = report.into_iter().skip_while(|line| *line != title);
    lines.next()?;
    Some(
        lines
            .skip(1)
            .take_while(|line| !line.is_empty())
            .skip(2)
            .filter_map(route)
            .collect(),
    )
}

fn route(row: &str) -> Option<(String, String)> {
    let mut cells = row.strip_prefix("| ")?.split(" | ");
    let id = cells.next()?.replace("\\|", "|");
    let to = cells.next()?;
    let rule = cells.next()?;
    let route = if to == "daniel" {
        format!("daniel, rule {rule}")
    } else {
        to.to_owned()
    };
    Some((id, route))
}

pub(super) fn changed(earlier: &Routes, now: &Routes, lines: &mut Vec<String>) {
    let ids: BTreeSet<&String> = earlier.keys().chain(now.keys()).collect();
    let was = |routes: &Routes, id: &String| {
        routes
            .get(id)
            .map_or_else(|| "not in it".to_owned(), Clone::clone)
    };
    table(
        lines,
        "Cases whose route changed",
        ["case", "earlier", "now"],
        ids.into_iter()
            .filter(|id| earlier.get(*id) != now.get(*id))
            .map(|id| [id.clone(), was(earlier, id), was(now, id)]),
    );
}
