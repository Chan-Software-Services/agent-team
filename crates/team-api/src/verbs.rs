pub use team_model::authority::Method;
use team_model::authority::Verb;
use team_model::ids::TaskId;
use team_model::report::is_report_id;

#[must_use]
pub fn route(verb: Verb) -> (Method, &'static str) {
    (verb.method(), verb.path())
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Target {
    Of(Verb),
    ReportShow { task: TaskId, id: String },
    DoorResult { id: String },
}

impl Target {
    #[must_use]
    pub fn verb(&self) -> Verb {
        match self {
            Target::Of(verb) => *verb,
            Target::ReportShow { .. } => Verb::ReportShow,
            Target::DoorResult { .. } => Verb::DoorResult,
        }
    }

    #[must_use]
    pub fn method(&self) -> Method {
        self.verb().method()
    }

    #[must_use]
    pub fn path(&self) -> String {
        let template = self.verb().path();
        match self {
            Target::Of(_) => template.to_owned(),
            Target::ReportShow { task, id } => filled(template, &[&task.to_string(), id]),
            Target::DoorResult { id } => filled(template, &[id]),
        }
    }

    #[must_use]
    pub fn parse(method: Method, path: &str) -> Option<Target> {
        let (verb, values) = Verb::ALL
            .iter()
            .copied()
            .filter(|verb| verb.method() == method)
            .find_map(|verb| Some((verb, held(verb.path(), path)?)))?;
        match values.as_slice() {
            [] => Some(Target::Of(verb)),
            [task, id] if verb == Verb::ReportShow => report_show(task, id),
            [id] if verb == Verb::DoorResult => door_result(id),
            [_, ..] => None,
        }
    }
}

fn named(segment: &str) -> bool {
    segment.starts_with('{')
}

fn held<'path>(template: &str, path: &'path str) -> Option<Vec<&'path str>> {
    let (mut wanted, mut given) = (template.split('/'), path.split('/'));
    let mut values = Vec::new();
    loop {
        match (wanted.next(), given.next()) {
            (None, None) => return Some(values),
            (Some(segment), Some(value)) if named(segment) => values.push(value),
            (Some(segment), Some(value)) if segment == value => {}
            (Some(_) | None, Some(_) | None) => return None,
        }
    }
}

fn filled(template: &str, values: &[&str]) -> String {
    let mut values = values.iter();
    template
        .split('/')
        .map(|segment| {
            if named(segment) {
                values.next().copied().unwrap_or(segment)
            } else {
                segment
            }
        })
        .collect::<Vec<_>>()
        .join("/")
}

fn report_show(task: &str, id: &str) -> Option<Target> {
    let task = TaskId::new(task).ok().filter(|task| !task.is_team())?;
    is_report_id(id).then(|| Target::ReportShow {
        task,
        id: id.to_owned(),
    })
}

fn door_result(id: &str) -> Option<Target> {
    (!id.is_empty()
        && id
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-'))
    .then(|| Target::DoorResult { id: id.to_owned() })
}
