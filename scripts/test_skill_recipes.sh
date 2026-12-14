#!/usr/bin/env bash
#
# Regression test for the recipes in skills/zentty-cli/SKILL.md. Every fenced
# block under a "###" heading of "## Recipes" runs in a throwaway git repo
# against a stub `zentty` that only records its arguments, one bracket per
# argument, and fails the call named in STUB_FAIL (for example "pane dock").
# A block runs like a pasted command in an agent's shell (plain
# `bash`, no -e) under `env -i` with a PATH holding the stub, git and bash,
# so it has no ZENTTY_* variable and no real zentty to reach.

set -euo pipefail

SKILL="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/skills/zentty-cli/SKILL.md"

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

TMP_DIR="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$TMP_DIR"' EXIT

fail() { echo "FAIL: $*"; exit 1; }

REPO="$TMP_DIR/repo"
WT="$TMP_DIR/work trees/fix-login"
STUB_BIN="$TMP_DIR/bin"
STATE="$TMP_DIR/state"
BLOCKS="$TMP_DIR/blocks"
mkdir -p "$STUB_BIN" "$STATE"

ln -s "$(command -v git)" "$STUB_BIN/git"
ln -s "$BASH" "$STUB_BIN/bash" # the stub's `#!/usr/bin/env bash` needs one on the PATH
cat >"$STUB_BIN/zentty" <<'STUB'
#!/usr/bin/env bash
{ printf '[%s]' "$@"; echo; } >>"$STUB_DIR/calls"
[[ "$1 $2" != "${STUB_FAIL:-}" ]] || { echo "stub: $1 $2 failed" >&2; exit 1; }
case "$1 $2" in
  "float new") echo pn_new ;;
esac
STUB
chmod +x "$STUB_BIN/zentty"

new_repo() {
  rm -rf "$REPO" "$TMP_DIR/work trees"
  : >"$STATE/calls"
  git init -q -b main "$REPO"
  git -C "$REPO" config user.name "Test"
  git -C "$REPO" config user.email "test@example.com"
  git -C "$REPO" commit -q --allow-empty -m base
}

# split_blocks <heading> <dir>: writes each fenced block under "### <heading>"
# of "## Recipes" to <dir>/1.sh, <dir>/2.sh, ... and prints how many it wrote.
split_blocks() {
  awk -v want="### $1" -v dir="$2" '
    /^```/  { fence = !fence; if (fence && in_h) { n++; file = dir "/" n ".sh" } next }
    fence   { if (in_h) print > file; next }
    /^## /  { in_recipes = ($0 == "## Recipes"); in_h = 0; next }
    /^### / { in_h = (in_recipes && $0 == want); next }
    END     { print n + 0 }
  ' "$SKILL"
}

load_recipe() {
  rm -rf "$BLOCKS"
  mkdir -p "$BLOCKS"
  [[ "$(split_blocks "$1" "$BLOCKS")" -gt 0 ]] ||
    fail "no '### $1' block under '## Recipes' in skills/zentty-cli/SKILL.md"
}

# run_recipe [NAME=value...]: runs each loaded block in its own clean shell, in
# order, from inside the repo. Stops at the first block whose exit status is not 0.
run_recipe() {
  local file
  for file in "$BLOCKS"/*.sh; do
    (cd "$REPO" && env -i HOME="$TMP_DIR" PATH="$STUB_BIN" \
      GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 STUB_DIR="$STATE" \
      "$@" "$BASH" "$file") || return
  done
}

assert_calls() {
  local expected actual
  expected="$(printf '%s\n' "$@")"
  actual="$(cat "$STATE/calls")"
  [[ "$actual" == "$expected" ]] ||
    fail "stub calls differ"$'\n'"expected:"$'\n'"$expected"$'\n'"actual:"$'\n'"$actual"
}

run_case() { echo "== $1"; "$1"; }

# --- Worktree per task ---------------------------------------------------------

FLOAT_NEW="[float][new][--cwd][$WT][--][claude]"
DOCK="[pane][dock][pn_new]"
RENAME="[pane][rename][fix-login][--pane-id][pn_new]"

assert_worktree_made() {
  git -C "$REPO" worktree list --porcelain | grep -qxF "worktree $WT" || fail "no worktree at $WT"
  git -C "$REPO" show-ref --verify --quiet refs/heads/fix-login || fail "branch fix-login was not created"
}

assert_printed() {
  [[ "$(cat "$TMP_DIR/out")" == "$1" ]] ||
    fail "the block should print '$1', it printed: $(cat "$TMP_DIR/out")"
}

git_state() {
  git -C "$REPO" for-each-ref --format='%(refname) %(objectname)' refs/heads
  git -C "$REPO" worktree list --porcelain
}

worktree_block_issues_calls_in_order() {
  new_repo
  # HEAD is on another commit, so the branch can only land on main through $BASE
  git -C "$REPO" checkout -q -b other
  git -C "$REPO" commit -q --allow-empty -m other
  load_recipe "Worktree per task"
  run_recipe TASK=fix-login WT="$WT" BASE=main >"$TMP_DIR/out" 2>"$TMP_DIR/err" ||
    fail "the block failed"$'\n'"$(cat "$TMP_DIR/err")"

  assert_worktree_made
  [[ "$(git -C "$REPO" rev-parse fix-login)" == "$(git -C "$REPO" rev-parse main)" ]] ||
    fail "fix-login does not start at main"
  assert_calls "$FLOAT_NEW" "$DOCK" "$RENAME"
  assert_printed pn_new
}

# assert_block_makes_nothing [path]: the block, given $WT or the path, must refuse before it
# makes anything: no zentty call, branches and worktrees unchanged.
assert_block_makes_nothing() {
  local before wt="${1-$WT}"
  before="$(git_state)"
  load_recipe "Worktree per task"
  if run_recipe TASK=fix-login WT="$wt" BASE=main >/dev/null 2>&1; then
    fail "the block succeeded although it should have refused"
  fi
  assert_calls
  [[ "$(git_state)" == "$before" ]] ||
    fail "the block changed branches or worktrees before it stopped"$'\n'"$(git_state)"
}

existing_branch_stops_before_anything() {
  new_repo
  git -C "$REPO" branch fix-login
  assert_block_makes_nothing
  [[ ! -e "$WT" ]] || fail "a folder was created at $WT"
}

# git alone refuses an existing folder only after it has made the new branch.
existing_worktree_stops_before_anything() {
  new_repo
  git -C "$REPO" worktree add -q -b mine "$WT" main
  assert_block_makes_nothing
}

existing_file_stops_before_anything() {
  new_repo
  mkdir -p "$(dirname "$WT")"
  echo file >"$WT"
  assert_block_makes_nothing
}

# `test -e` follows the link, and git refuses it only after making the branch.
broken_link_stops_before_anything() {
  new_repo
  mkdir -p "$(dirname "$WT")"
  ln -s "$TMP_DIR/nowhere" "$WT"
  assert_block_makes_nothing
}

# An empty path passes `test ! -e`, and git aborts only after making the branch.
empty_path_stops_before_anything() {
  new_repo
  assert_block_makes_nothing ""
}

# assert_stops_at <call> <printed> <calls...>: the stub fails <call>. The block must stop
# right there, keep the worktree and branch, and have printed the ID once the float existed.
assert_stops_at() {
  local call="$1" printed="$2"
  shift 2
  new_repo
  load_recipe "Worktree per task"
  if run_recipe TASK=fix-login WT="$WT" BASE=main STUB_FAIL="$call" >"$TMP_DIR/out" 2>"$TMP_DIR/err"; then
    fail "the block succeeded although $call failed"
  fi
  assert_calls "$@"
  assert_printed "$printed"
  assert_worktree_made
}

failed_float_new_stops_there() { assert_stops_at "float new" "" "$FLOAT_NEW"; }
failed_dock_stops_there() { assert_stops_at "pane dock" pn_new "$FLOAT_NEW" "$DOCK"; }
failed_rename_stops_there() { assert_stops_at "pane rename" pn_new "$FLOAT_NEW" "$DOCK" "$RENAME"; }

# The text's way to finish after a failed dock, in a fresh shell: the block's first line, then
# the block from the dock line on, with TASK, WT and the printed ID set.
finishing_after_failed_dock() {
  local id
  assert_stops_at "pane dock" pn_new "$FLOAT_NEW" "$DOCK"
  id="$(cat "$TMP_DIR/out")"
  { head -n 1 "$BLOCKS/1.sh"; sed -n '/ pane dock /,$p' "$BLOCKS/1.sh"; } >"$TMP_DIR/finish.sh"
  mv "$TMP_DIR/finish.sh" "$BLOCKS/1.sh"
  : >"$STATE/calls"
  run_recipe TASK=fix-login WT="$WT" ID="$id" >"$TMP_DIR/out" 2>"$TMP_DIR/err" ||
    fail "finishing from the dock line failed"$'\n'"$(cat "$TMP_DIR/err")"
  assert_calls "$DOCK" "$RENAME"
}

run_case worktree_block_issues_calls_in_order
run_case existing_branch_stops_before_anything
run_case existing_worktree_stops_before_anything
run_case existing_file_stops_before_anything
run_case broken_link_stops_before_anything
run_case empty_path_stops_before_anything
run_case failed_float_new_stops_there
run_case failed_dock_stops_there
run_case failed_rename_stops_there
run_case finishing_after_failed_dock

echo "skill recipes regression passed"
