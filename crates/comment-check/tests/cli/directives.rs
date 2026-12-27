use crate::support::{Repository, Run};

#[test]
fn a_directive_is_exempt_only_when_the_comment_begins_with_it() {
    let repository = Repository::from_fixture("directives");

    let run = repository.run(&["list"]);

    assert_eq!(
        run,
        Run {
            code: 0,
            stdout: concat!(
                "src/directives.py:16-16: comment: # Run it by the #!/usr/bin/env line above.\n",
                "src/directives.py:17-17: comment: # The coding: line above is for old tools.\n",
                "src/directives.py:18-18: comment: # See the noqa above.\n",
                "src/directives.ts:28-28: comment: // The <reference types=\"node\" /> line above is needed.\n",
                "src/directives.ts:29-29: comment: // <reference types=\"two-slashes\" />\n",
                "src/directives.ts:30-30: comment: // Turn eslint-disable off again later.\n",
            )
            .to_owned(),
            stderr: String::new(),
        }
    );
}
