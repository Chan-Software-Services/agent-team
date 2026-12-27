#![cfg(test)]

mod support;

use std::os::unix::net::UnixStream;
use std::path::PathBuf;
use std::sync::{Arc, Mutex, PoisonError};

use support::Layout;
use team_api::wire::socket_path;
use team_platform::Platform;
use teamd::service::{self, Flow, Outside, Running};

struct Order {
    socket: PathBuf,
    steps: Arc<Mutex<Vec<String>>>,
}

impl Order {
    fn note(&self, step: String) {
        self.steps
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .push(step);
    }
}

impl Outside for Order {
    fn listening(&mut self) {
        let answers = UnixStream::connect(&self.socket).is_ok();
        self.note(format!("listening: the socket accepts {answers}"));
    }

    fn standing(&self) -> (team_api::wire::ScheduleStatus, Option<u32>) {
        self.note("standing".to_owned());
        (
            team_api::wire::ScheduleStatus {
                last_run: None,
                last_exit: None,
            },
            None,
        )
    }

    async fn next(&mut self, _running: &Running<'_>) -> Flow {
        Flow::Stop
    }
}

#[test]
fn what_the_process_starts_is_started_once_the_socket_answers_and_before_the_standing_is_read() {
    let layout = Layout::new(None).ledger("");
    let socket =
        socket_path(&layout.platform.runtime_dir(), &layout.home).expect("the socket's path");
    let steps = Arc::new(Mutex::new(Vec::new()));
    let outside = Order {
        socket,
        steps: Arc::clone(&steps),
    };
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .expect("a runtime");
    runtime
        .block_on(service::serve_on(layout.parts(), outside))
        .expect("teamd serves and stops");
    assert_eq!(
        *steps.lock().unwrap_or_else(PoisonError::into_inner),
        ["listening: the socket accepts true", "standing"]
    );
}
