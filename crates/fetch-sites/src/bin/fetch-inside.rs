use std::env;
use std::process;

fn main() {
    process::exit(fetch_sites::inside::run(env::args_os().skip(1)));
}
