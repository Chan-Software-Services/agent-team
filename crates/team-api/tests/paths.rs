#![cfg(test)]

use std::path::Path;

use team_api::paths::code_dir;

#[test]
fn the_code_directory_is_the_checkout_the_crate_was_built_in() {
    let checkout = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../..")
        .canonicalize()
        .expect("the checkout");
    assert_eq!(code_dir(), checkout);
}
