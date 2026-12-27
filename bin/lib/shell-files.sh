# Which files are shell files: the one rule that tests/run (shellcheck), the git pre-commit hook
# (the tests' checks on the staged tests) and tests/helpers/shell_source.py (the files those
# checks read) all read, so they judge the same files. Plain bash, sourced after nothing:
#
#   source "$(dirname "${BASH_SOURCE[0]}")/shell-files.sh"
#
# A shell file is a regular file (a link to one too) that is named *.sh, *.bash or *.bats or whose
# first line is a sh or bash shebang. The tests' source files are the shell files under tests/ but
# tests/vendor/ (the vendored bats) and tests/fixtures/ (the data a test reads or runs, whose lines
# may break the checks on purpose): the files the source checks read. tests/run's shellcheck is
# wider and its own: it lists the shell files of bin/, tests/ (tests/fixtures/ among them, since a
# fixture script runs in a test), servers/ and toolkits/ but tests/vendor/, servers/node_modules,
# servers/lsp/node_modules and servers/.*; the shape is the rule here and its scope is the run's.
#
# It provides:
#   shell_file_shape <file>
#                       succeeds when <file> is a shell file by the name or the first line, whatever
#                       its directory.
#   tests_source_paths  reads paths, NUL-terminated, relative to the repository's root, and writes
#                       those under tests/ but tests/vendor/ and tests/fixtures/, NUL-terminated,
#                       whatever the files are.
#   shell_files_among <root>
#                       reads paths, NUL-terminated, relative to <root> and writes those that are
#                       shell files by shell_file_shape, NUL-terminated, in the order read.
# The tests' source files, then, are tests_source_paths | shell_files_among <root>.
# shellcheck shell=bash

shell_file_shape() {
  local file=$1 first=''
  [[ -f $file ]] || return 1
  [[ $file == *.sh || $file == *.bash || $file == *.bats ]] && return 0
  # Read with no process of its own: tests/run asks this of over a thousand files.
  IFS= read -r first <"$file" || [[ -n $first ]] || return 1
  [[ $first =~ ^'#!'(.*[^[:alnum:]_])?(ba)?sh([^[:alnum:]_]|$) ]]
}

tests_source_paths() {
  local path
  while IFS= read -r -d '' path; do
    if [[ $path == tests/* && $path != tests/vendor/* && $path != tests/fixtures/* ]]; then
      printf '%s\0' "$path"
    fi
  done
}

shell_files_among() {
  local root=$1 path
  while IFS= read -r -d '' path; do
    if shell_file_shape "$root/$path"; then
      printf '%s\0' "$path"
    fi
  done
}
