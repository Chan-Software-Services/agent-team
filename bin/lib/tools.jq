# bin/lib/tools.lock, resolved for one machine: include "tools"; tools_for($os; $machine).
# $os is arch or macos (team-doctor's os line), $machine what `uname -m` prints.
# Each result is {name, version_cmd, version_pattern, pin, min, pin_mismatch, show_path, source},
# source being the exact install command for this machine; a tool whose lock entry does not name $os
# is left out. tool_dirs($os; $home; $nvm; $brew; $root) gives the directories the tools are
# installed into on $os, and tool_dir_lines the text of bin/lib/tool-dirs, from which the library
# puts them on PATH; for CI, download_install($name; $os; $machine) or release_install($name; $os;
# $machine) gives one tool's install command alone.
#
# A tool the lock installs from GitHub or a publisher's archive has no pin or source of its own:
# `from` picks "release", "fork" or "download", and the pin and the command come from that object.
#   release  {repo, tag, sha256: {<os>-<arch>: hash}}: the archive
#            <name>-<version>-<os>-<arch>.tar.gz of the GitHub release, its binary <name> at the
#            archive's root, downloaded with a failure retried (curl --retry), a transfer stalled
#            under 1 byte a second for 60 s among them, and checked against the recorded SHA-256
#            before it is unpacked.
#            <version> is the tag (v3.1.5) without any <name>- before it, as a repository that
#            releases more than one thing tags (comment-check-v0.1.0); the pin is it without the v.
#   fork     {repo, commit, version}: a build of that commit (make build, then bin/<name>); version
#            is what the build reports, `git describe` of the commit.
#   download {version, index, archives: {<os>-<arch>: {url, sha256, member}}}: a publisher's
#            archive (MongoDB's Database Tools, a GitHub release whose archives are not named as
#            release's are), a .tgz, .tar.gz or .zip whose member is the binary's path inside it;
#            it is downloaded to a mktemp file with a failure or a stall retried as release's is,
#            checked against the recorded SHA-256, only the member unpacked into a mktemp -d
#            directory and installed as <name> with mode 755, and both removed. index is the
#            publisher's release index, which a platform with no recorded archive is pointed at.
#   dir      {<os>: directory}: where the binary goes on each OS, which also says which OSes check
#            it.

# The release's platform name for this machine: linux or darwin, then amd64 or arm64.
def platform($os; $machine):
  (if $os == "macos" then "darwin" else "linux" end) + "-"
  + ({"x86_64": "amd64", "amd64": "amd64", "arm64": "arm64", "aarch64": "arm64"}[$machine] // $machine);

# A directory under ~ is the user's own; any other needs sudo to write.
def sudo_for($dir): if $dir | startswith("~") then "" else "sudo " end;

# A release tool's tag without any <name>- before it.
def release_version: .name as $name | .release.tag | ltrimstr("\($name)-");

def release_source($os; $machine):
  .name as $name | .release as $r | .dir[$os] as $dir | platform($os; $machine) as $p
  | "\($name)-\(release_version)-\($p).tar.gz" as $archive
  | if $r.sha256[$p] == null then
      "bin/lib/tools.lock records no \($p) archive of \($name) \($r.tag); see https://github.com/\($r.repo)/releases/tag/\($r.tag)"
    else
      (if $os == "macos" then "shasum -a 256 -c" else "sha256sum -c -" end) as $check
      | "f=$(mktemp) && curl --retry 5 --retry-all-errors --speed-limit 1 --speed-time 60 -fsSLo \"$f\" https://github.com/\($r.repo)/releases/download/\($r.tag)/\($archive)"
        + " && echo \"\($r.sha256[$p])  $f\" | \($check)"
        + " && \(sudo_for($dir))mkdir -p \($dir) && \(sudo_for($dir))tar -xzf \"$f\" -C \($dir) \($name) && rm -f \"$f\""
    end;

# The install command of the release tool $name on $os and $machine: what CI runs for the one it
# needs.
def release_install($name; $os; $machine):
  .tools[] | select(.name == $name and .from == "release" and .dir[$os]) | release_source($os; $machine);

def download_source($os; $machine):
  .name as $name | .download as $d | .dir[$os] as $dir | platform($os; $machine) as $p
  | $d.archives[$p] as $a
  | if $a == null then
      "bin/lib/tools.lock records no \($p) archive of \($name) \($d.version); see \($d.index)"
    else
      (if $os == "macos" then "shasum -a 256 -c" else "sha256sum -c -" end) as $check
      | (if $a.url | endswith(".zip") then "unzip -q \"$f\" \($a.member) -d \"$d\""
         else "tar -xzf \"$f\" -C \"$d\" \($a.member)" end) as $unpack
      | "f=$(mktemp) && d=$(mktemp -d) && curl --retry 5 --retry-all-errors --speed-limit 1 --speed-time 60 -fsSLo \"$f\" \($a.url)"
        + " && echo \"\($a.sha256)  $f\" | \($check) && \($unpack)"
        + " && \(sudo_for($dir))mkdir -p \($dir) && \(sudo_for($dir))install -m 755 \"$d/\($a.member)\" \($dir)/\($name)"
        + " && rm -rf \"$f\" \"$d\""
    end;

# The install command of the download tool $name on $os and $machine: what CI runs for the one it
# needs.
def download_install($name; $os; $machine):
  .tools[] | select(.name == $name and .from == "download" and .dir[$os]) | download_source($os; $machine);

# The clone's core.abbrev is the 7 digits the lock's version ends in: git's own default grows with
# the repository, and the build's git describe with it.
def fork_source($os):
  .name as $name | .fork as $f | .dir[$os] as $dir
  | "d=$(mktemp -d) && git clone -q -c core.abbrev=7 https://github.com/\($f.repo) \"$d\" && git -C \"$d\" checkout -q \($f.commit)"
    + " && make -C \"$d\" build && \(sudo_for($dir))mkdir -p \($dir)"
    + " && \(sudo_for($dir))install -m 755 \"$d/bin/\($name)\" \($dir)/\($name) && rm -rf \"$d\"";

def tools_for($os; $machine):
  .tools[]
  | if has("from") then
      select(.dir[$os])
      | . + (if .from == "fork" then {pin: .fork.version, source: fork_source($os)}
             elif .from == "download" then {pin: .download.version, source: download_source($os; $machine)}
             else {pin: (release_version | ltrimstr("v")), source: release_source($os; $machine)} end)
    else
      select(.source[$os]) | .source = .source[$os]
    end
  | {name, version_cmd, version_pattern, pin: (.pin // ""), min: (.min // ""),
     pin_mismatch: (.pin_mismatch // "FAIL"), show_path: (.show_path // false), source};

# The directories the tools are installed into on $os, in the lock's order, each once: a GitHub
# build's dir, any other tool's path. ~ is $home, @NVM_DIR@ $nvm and @HOMEBREW_PREFIX@ $brew; a
# directory under a prefix that is "" (no Homebrew) is left out; an absolute one (a system
# directory) goes under $root, "" but in the test sandbox.
def tool_dirs($os; $home; $nvm; $brew; $root):
  [.tools[] | (if has("from") then .dir else .path end) // {} | .[$os] // empty
   | select(contains("@HOMEBREW_PREFIX@") and $brew == "" | not)
   | if startswith("/") then $root + . else . end
   | sub("^~"; $home) | sub("@NVM_DIR@"; $nvm) | sub("@HOMEBREW_PREFIX@"; $brew)]
  | reduce .[] as $dir ([]; if index([$dir]) then . else . + [$dir] end) | .[];

# The lines of bin/lib/tool-dirs, "<os> <directory>" for each OS's tool directories in order, ~,
# @NVM_DIR@ and @HOMEBREW_PREFIX@ as the lock writes them, which the library's tool_dir_list
# resolves at each script's start with no jq. tests/repo.bats holds the file to them and names the
# command that writes it.
def tool_dir_lines:
  ("arch", "macos") as $os
  | "\($os) \(tool_dirs($os; "~"; "@NVM_DIR@"; "@HOMEBREW_PREFIX@"; ""))";
