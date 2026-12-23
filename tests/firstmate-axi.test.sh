#!/usr/bin/env bash
# Behavior tests for bin/firstmate-axi: AXI-standard read-only CLI over
# Firstmate's canonical fleet snapshot and backlog records.
#
# Covers:
#   - version fast path (-v, -V, --version) without runtime dependencies
#   - universal and per-command --help / -h paths
#   - fail-loud exit-2 validation for unknown commands, unknown/renamed flags,
#     missing arguments/values, invalid limits/states/fields (structured TOON
#     on stdout, silent stderr)
#   - definitive empty states for home, fleet, tasks, and filtered queries
#   - content-first home view with ~ executable path collapse, summary counts,
#     compact fleet/queued tables, and contextual suggestions
#   - fleet list over canonical fm-fleet-snapshot.sh --json (direct reports +
#     secondmates, minimal schema, --fields expansion, filters, --limit)
#   - tasks list over canonical backlog records (--state/--repo/--limit/--fields,
#     total counts, TOON quoting of special characters)
#   - task <id> detail view (backlog, live worker, scout report, secondmate,
#     multi-line truncation with total size and --full escape hatch, NOT_FOUND)
#   - cwd independence, symlink invocation, read-only behavior, and structured
#     dependency error handling without raw noise on stdout
set -u

# shellcheck source=tests/lib.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CLI="$ROOT/bin/firstmate-axi"
TMP_ROOT=$(fm_test_tmproot firstmate-axi)
BASE_PATH=${FM_TEST_BASE_PATH:-/usr/bin:/bin:/usr/sbin:/sbin}

unset FM_HOME FM_ROOT_OVERRIDE FM_DATA_OVERRIDE FM_STATE_OVERRIDE \
  FM_CONFIG_OVERRIDE FM_PROJECTS_OVERRIDE

command -v jq >/dev/null 2>&1 || { echo "skip: jq not found"; exit 0; }

# Run a command capturing stdout, stderr, and exit code separately so every
# test can assert both stdout TOON structure and silent stderr.
LAST_OUT=""
LAST_ERR=""
LAST_RC=0
run_capture() {
  local out_f="$TMP_ROOT/.out.$$" err_f="$TMP_ROOT/.err.$$"
  LAST_RC=0
  "$@" >"$out_f" 2>"$err_f" || LAST_RC=$?
  LAST_OUT=$(cat "$out_f")
  LAST_ERR=$(cat "$err_f")
  rm -f "$out_f" "$err_f"
}

make_fakebin() {  # <dir>
  local fb
  fb=$(fm_fakebin "$1")
  cat > "$fb/no-mistakes" <<'SH'
#!/usr/bin/env bash
exit 0
SH
  cat > "$fb/tmux" <<'SH'
#!/usr/bin/env bash
set -u
target=""
prev=""
for arg in "$@"; do
  if [ "$prev" = "-t" ]; then target=$arg; fi
  prev=$arg
done
case "${1:-}" in
  list-windows)
    sed -n 's/^window=[^:]*://p' "${FM_HOME:?}"/state/*.meta 2>/dev/null || true
    ;;
  display-message)
    case "$*" in
      *pane_current_command*) printf 'codex\n' ;;
      *) printf '%%1\n' ;;
    esac
    ;;
  capture-pane)
    printf 'all quiet\n> \n'
    ;;
esac
exit 0
SH
  chmod +x "$fb/no-mistakes" "$fb/tmux"
  printf '%s\n' "$fb"
}

make_home() {  # <name>
  local home="$TMP_ROOT/$1"
  mkdir -p "$home/state" "$home/data" "$home/projects" "$home/config"
  printf '%s\n' "$home"
}

record_claude_busy() {  # <state-dir> <id>
  local state=$1 id=$2 gen
  gen=$("$ROOT/bin/fm-busy-event.sh" arm "$state" "$id")
  "$ROOT/bin/fm-busy-event.sh" apply "$state" "$id" busy --gen "$gen" \
    --source claude-hook --event user-prompt-submit
}

record_claude_idle() {  # <state-dir> <id>
  local state=$1 id=$2 gen
  gen=$("$ROOT/bin/fm-busy-event.sh" arm "$state" "$id")
  "$ROOT/bin/fm-busy-event.sh" apply "$state" "$id" idle --gen "$gen" \
    --source claude-hook --event stop
}

write_rich_fixture() {  # <home>
  local home=$1 mate="$1-mate" i
  mkdir -p "$home/projects/alpha-wt" "$home/data/scout-1" \
    "$mate/data" "$mate/state" "$mate/config" "$mate/projects" "$mate/bin"

  printf '# Firstmate fixture\n' > "$mate/AGENTS.md"
  printf 'mate-1\n' > "$mate/.fm-secondmate-home"
  printf -- '- mate-1 - fixture domain (home: %s; scope: domain work; projects: alpha, beta; added 2026-07-01)\n' \
    "$mate" > "$home/data/secondmates.md"

  {
    cat <<'EOF'
## In flight
- [ ] ship-1 - Ship CLI https://github.com/o/r/pull/42 (repo: alpha) (kind: ship) (priority: 1) (since 2026-07-01)
  Implementing canonical AXI output.
- [ ] scout-1 - Audit TOON quoting data/scout-1/report.md (repo: alpha) (kind: scout) (since 2026-07-02)

## Queued
- [ ] hold-1 - Pick output schema blocked-by: ship-1 (repo: alpha) (kind: ship) (hold: captain review needed) (hold-kind: captain) (hold-until: 2026-09-01) (since 2026-07-03)
  Captain hold set: 2026-07-03
  Short context note for captain review.
- [ ] special-1 - Handle: commas, "quotes", and -dash (repo: beta) (kind: ship) (since 2026-07-04)
- [ ] long-1 - Deep investigation notes (repo: beta) (kind: scout) (since 2026-07-05)
EOF
    for i in 01 02 03 04 05 06 07 08 09 10; do
      printf '  Line %s: Detailed multi-line investigation context explaining tradeoffs, invariants, and verification evidence across modules.\n' "$i"
    done
    cat <<'EOF'

## Done
- [x] done-1 - Landed parser fix https://github.com/o/r/pull/10 (repo: alpha) (kind: ship) (merged 2026-06-30)
EOF
  } > "$home/data/backlog.md"

  printf '# Scout 1 Report\n' > "$home/data/scout-1/report.md"

  fm_write_meta "$home/state/ship-1.meta" \
    "window=firstmate:fm-ship-1" \
    "worktree=$home/projects/alpha-wt" \
    "project=alpha" \
    "harness=claude" \
    "kind=ship" \
    "mode=direct-PR" \
    "branch=fm/ship-1" \
    "pr=https://github.com/o/r/pull/42"
  record_claude_busy "$home/state" ship-1
  printf 'working: writing CLI tests\n' > "$home/state/ship-1.status"

  fm_write_meta "$home/state/scout-1.meta" \
    "window=firstmate:fm-scout-1" \
    "worktree=$home/projects/alpha-wt" \
    "project=alpha" \
    "harness=claude" \
    "kind=scout" \
    "mode=scout"
  record_claude_idle "$home/state" scout-1
  printf 'done: report ready\n' > "$home/state/scout-1.status"

  fm_write_meta "$home/state/mate-1.meta" \
    "window=firstmate:fm-mate-1" \
    "worktree=$mate" \
    "project=$mate" \
    "harness=codex" \
    "kind=secondmate" \
    "mode=secondmate" \
    "home=$mate" \
    "projects=alpha, beta"
  printf 'working: supervising alpha\n' > "$home/state/mate-1.status"

  # Write a valid local secondmate ledger matching fm-fleet-snapshot's schema.
  cat > "$mate/data/backlog.md" <<'EOF'
## In flight
- [ ] child-1 - Child task (repo: alpha) (kind: ship) (since 2026-07-02)

## Queued

## Done
EOF
  mkdir -p "$mate/projects/child-1"
  fm_write_meta "$mate/state/child-1.meta" \
    "window=firstmate:fm-child-1" \
    "worktree=$mate/projects/child-1" \
    "project=alpha" \
    "harness=claude" \
    "kind=ship" \
    "mode=direct-PR"
  record_claude_busy "$mate/state" child-1
  printf 'working: active child\n' > "$mate/state/child-1.status"

  local fb
  fb=$(make_fakebin "$home")
  PATH="$fb:$PATH" FM_HOME="$mate" FM_ROOT_OVERRIDE="$mate" \
    "$ROOT/bin/fm-fleet-snapshot.sh" --secondmate-home-summary \
    > "$mate/state/home-summary.json" || fail "failed to build secondmate ledger"
  printf '%s\n' "$fb"
}

test_version_fast_path() {
  local flag
  for flag in -v -V --version; do
    # Strip PATH so neither jq nor tasks-axi is required on the version fast path.
    run_capture env PATH="$BASE_PATH" FM_HOME="/nonexistent/home" "$CLI" "$flag"
    expect_code 0 "$LAST_RC" "version flag $flag"
    assert_equals "0.1.0" "$LAST_OUT" "bare version output for $flag"
    assert_equals "" "$LAST_ERR" "version stderr must be empty for $flag"
  done

  run_capture env PATH="$BASE_PATH" "$CLI" --version --bogus
  expect_code 2 "$LAST_RC" "extra flag after --version"
  assert_contains "$LAST_OUT" "code: VALIDATION_ERROR" "extra arg after --version error code"
  assert_contains "$LAST_OUT" "error:" "extra arg after --version structured error"
  assert_equals "" "$LAST_ERR" "validation error must stay on stdout"
  pass "version fast path (-v, -V, --version) runs dependency-free and rejects trailing args"
}

test_help_paths() {
  local cmd
  for cmd in "--help" "-h"; do
    run_capture env PATH="$BASE_PATH" "$CLI" "$cmd"
    expect_code 0 "$LAST_RC" "top-level $cmd"
    assert_contains "$LAST_OUT" "usage: firstmate-axi" "top-level help usage"
    assert_contains "$LAST_OUT" "examples:" "top-level help examples"
    assert_equals "" "$LAST_ERR" "top-level help stderr empty"
  done

  for cmd in home fleet tasks task; do
    run_capture env PATH="$BASE_PATH" "$CLI" "$cmd" --help
    expect_code 0 "$LAST_RC" "$cmd --help"
    assert_contains "$LAST_OUT" "usage: firstmate-axi" "$cmd help usage"
    assert_contains "$LAST_OUT" "examples:" "$cmd help examples"
    assert_equals "" "$LAST_ERR" "$cmd help stderr empty"
  done

  run_capture env PATH="$BASE_PATH" "$CLI" task any-id --help
  expect_code 0 "$LAST_RC" "task <id> --help"
  assert_contains "$LAST_OUT" "usage: firstmate-axi task <id>" "task <id> --help usage"

  run_capture env PATH="$BASE_PATH" "$CLI" --help --bogus
  expect_code 2 "$LAST_RC" "--help with trailing unknown flag"
  assert_contains "$LAST_OUT" "code: VALIDATION_ERROR" "trailing flag after --help rejected"
  pass "universal and per-command --help/-h paths work dependency-free with examples"
}

test_unknown_commands_and_flags() {
  run_capture "$CLI" bogus
  expect_code 2 "$LAST_RC" "unknown command"
  assert_contains "$LAST_OUT" "Unknown command" "unknown command message"
  assert_contains "$LAST_OUT" "code: VALIDATION_ERROR" "unknown command code"
  assert_contains "$LAST_OUT" "valid_commands:" "unknown command lists valid commands"
  assert_contains "$LAST_OUT" "firstmate-axi --help" "unknown command suggests --help"
  assert_equals "" "$LAST_ERR" "unknown command stderr empty"

  run_capture "$CLI" list
  expect_code 2 "$LAST_RC" "alias hint for list"
  assert_contains "$LAST_OUT" "use \`tasks\` instead" "targeted hint for list"

  run_capture "$CLI" show ship-1
  expect_code 2 "$LAST_RC" "alias hint for show"
  assert_contains "$LAST_OUT" "use \`task <id>\` instead" "targeted hint for show"

  run_capture "$CLI" --bogus
  expect_code 2 "$LAST_RC" "unknown top-level flag"
  assert_contains "$LAST_OUT" "code: VALIDATION_ERROR" "top-level unknown flag error"

  run_capture "$CLI" home --bogus
  expect_code 2 "$LAST_RC" "unknown flag on home"
  assert_contains "$LAST_OUT" "valid_flags: \"--help\"" "home valid_flags listed"
  assert_equals "" "$LAST_ERR" "home unknown flag stderr empty"

  run_capture "$CLI" fleet --bogus
  expect_code 2 "$LAST_RC" "unknown flag on fleet"
  assert_contains "$LAST_OUT" "Unknown flag \`--bogus\` for \`fleet\`" "fleet unknown flag message"
  assert_contains "$LAST_OUT" "valid_flags: \"--kind, --state, --repo, --limit, --fields, --help\"" "fleet valid_flags listed"

  run_capture "$CLI" fleet --status working
  expect_code 2 "$LAST_RC" "renamed flag --status on fleet"
  assert_contains "$LAST_OUT" "use --state instead" "fleet targeted hint for --status"

  run_capture "$CLI" tasks --status queued
  expect_code 2 "$LAST_RC" "renamed flag --status on tasks"
  assert_contains "$LAST_OUT" "use --state instead" "tasks targeted hint for --status"
  assert_contains "$LAST_OUT" "valid_flags: \"--state, --repo, --limit, --fields, --help\"" "tasks valid_flags listed"

  run_capture "$CLI" tasks --project alpha
  expect_code 2 "$LAST_RC" "renamed flag --project on tasks"
  assert_contains "$LAST_OUT" "use --repo instead" "tasks targeted hint for --project"

  run_capture "$CLI" tasks --state invalid_state
  expect_code 2 "$LAST_RC" "invalid state value on tasks"
  assert_contains "$LAST_OUT" "valid_states: \"in_flight, queued, done, held\"" "tasks valid_states listed"

  run_capture "$CLI" tasks --limit 0
  expect_code 2 "$LAST_RC" "zero limit on tasks"
  assert_contains "$LAST_OUT" "positive integer" "zero limit message"

  run_capture "$CLI" tasks --limit=abc
  expect_code 2 "$LAST_RC" "non-numeric limit on tasks"
  assert_contains "$LAST_OUT" "positive integer" "non-numeric limit message"

  run_capture "$CLI" tasks --repo --state queued
  expect_code 2 "$LAST_RC" "missing value before next flag"
  assert_contains "$LAST_OUT" "Missing value for --repo" "missing --repo value message"

  run_capture "$CLI" tasks --fields nope
  expect_code 2 "$LAST_RC" "unknown field on tasks"
  assert_contains "$LAST_OUT" "Unknown field \`nope\` for \`tasks\`" "unknown field message"
  assert_contains "$LAST_OUT" "valid_fields:" "valid_fields listed"

  run_capture "$CLI" fleet --fields harness,nope
  expect_code 2 "$LAST_RC" "unknown field on fleet"
  assert_contains "$LAST_OUT" "Unknown field \`nope\` for \`fleet\`" "fleet unknown field message"
  assert_contains "$LAST_OUT" "valid_fields:" "fleet valid_fields listed"

  run_capture "$CLI" task
  expect_code 2 "$LAST_RC" "missing task id"
  assert_contains "$LAST_OUT" "Missing required argument <id>" "missing task id message"
  assert_contains "$LAST_OUT" "valid_flags: \"--full, --help\"" "task valid_flags listed"

  run_capture "$CLI" task ship-1 --all
  expect_code 2 "$LAST_RC" "renamed flag --all on task"
  assert_contains "$LAST_OUT" "use --full instead" "targeted hint for --all"

  run_capture "$CLI" task ship-1 extra-arg
  expect_code 2 "$LAST_RC" "extra positional arg on task"
  assert_contains "$LAST_OUT" "Unexpected argument \`extra-arg\`" "extra arg on task rejected"
  pass "unknown commands, unknown/renamed flags, and invalid inputs fail loud with exit 2 and self-correcting TOON"
}

test_empty_states() {
  local home fake_home fake_bin
  home=$(make_home empty-home)
  fake_home="$TMP_ROOT/fake-user-home"
  mkdir -p "$fake_home/bin"
  ln -s "$CLI" "$fake_home/bin/firstmate-axi"
  fake_bin="$fake_home/bin/firstmate-axi"

  run_capture env HOME="$fake_home" FM_HOME="$home" "$fake_bin"
  expect_code 0 "$LAST_RC" "no-args empty home"
  assert_contains "$LAST_OUT" "bin: ~/bin/firstmate-axi" "bin path collapses HOME to ~"
  assert_contains "$LAST_OUT" "description:" "home includes description"
  assert_contains "$LAST_OUT" "version: 0.1.0" "home includes version"
  assert_contains "$LAST_OUT" "live_workers: 0" "empty home live_workers 0"
  assert_contains "$LAST_OUT" "queued: 0 queued tasks in this home" "definitive empty queued state"
  assert_contains "$LAST_OUT" "fleet: 0 live workers or secondmates in this home" "definitive empty fleet state"
  assert_equals "" "$LAST_ERR" "empty home stderr empty"

  run_capture env FM_HOME="$home" "$CLI" fleet
  expect_code 0 "$LAST_RC" "empty fleet"
  assert_contains "$LAST_OUT" "count: 0" "empty fleet count 0"
  assert_contains "$LAST_OUT" "fleet: 0 live workers or secondmates in this home" "empty fleet explicit zero"
  assert_equals "" "$LAST_ERR" "empty fleet stderr empty"

  run_capture env FM_HOME="$home" "$CLI" tasks
  expect_code 0 "$LAST_RC" "absent backlog tasks"
  assert_contains "$LAST_OUT" "count: 0" "absent backlog count 0"
  assert_contains "$LAST_OUT" "0 tasks found (no backlog file at data/backlog.md)" "absent backlog explicit message"

  printf '## In flight\n\n## Queued\n\n## Done\n' > "$home/data/backlog.md"
  run_capture env FM_HOME="$home" "$CLI" tasks
  expect_code 0 "$LAST_RC" "empty present backlog tasks"
  assert_contains "$LAST_OUT" "tasks: 0 tasks found in this home" "empty backlog explicit zero"
  pass "definitive empty states render cleanly for home, fleet, and tasks"
}

test_home_and_fleet_canonical_data() {
  local home fb
  home=$(make_home rich-fleet)
  fb=$(write_rich_fixture "$home")

  run_capture env PATH="$fb:$PATH" FM_HOME="$home" "$CLI" home
  expect_code 0 "$LAST_RC" "home with live fleet"
  assert_contains "$LAST_OUT" "version: 0.1.0" "home version"
  assert_contains "$LAST_OUT" "live_workers: 2" "home counts 2 live workers"
  assert_contains "$LAST_OUT" "secondmates: 1" "home counts 1 secondmate"
  assert_contains "$LAST_OUT" "in_flight: 2" "home counts 2 in_flight"
  assert_contains "$LAST_OUT" "queued: 3" "home counts 3 queued"
  assert_contains "$LAST_OUT" "held: 1" "home counts 1 held"
  assert_contains "$LAST_OUT" "done: 1" "home counts 1 done"
  assert_contains "$LAST_OUT" "fleet[3]{id,kind,state,repo}:" "home tabular fleet header"
  assert_contains "$LAST_OUT" "ship-1,ship,working,alpha" "home ship worker row"
  assert_contains "$LAST_OUT" "scout-1,scout,done,alpha" "home scout worker row"
  assert_contains "$LAST_OUT" "mate-1,secondmate,active_child_work,\"alpha,beta\"" "home secondmate row from canonical ledger"
  assert_contains "$LAST_OUT" "queued[3]{id,repo,title}:" "home tabular queued header"
  assert_equals "" "$LAST_ERR" "home stderr empty"

  run_capture env PATH="$fb:$PATH" FM_HOME="$home" "$CLI" fleet
  expect_code 0 "$LAST_RC" "fleet default"
  assert_contains "$LAST_OUT" "count: 3" "fleet total count"
  assert_contains "$LAST_OUT" "workers: 2" "fleet workers aggregate"
  assert_contains "$LAST_OUT" "secondmates: 1" "fleet secondmates aggregate"
  assert_contains "$LAST_OUT" "fleet[3]{id,kind,state,repo}:" "fleet minimal default schema"
  assert_equals "" "$LAST_ERR" "fleet stderr empty"

  run_capture env PATH="$fb:$PATH" FM_HOME="$home" "$CLI" fleet --kind secondmate --fields id,harness,backend,detail
  expect_code 0 "$LAST_RC" "fleet filtered with --fields"
  assert_contains "$LAST_OUT" "count: 1 of 3 total" "fleet filtered count shows total"
  assert_contains "$LAST_OUT" "fleet[1]{id,kind,state,repo,harness,backend,detail}:" "fleet --fields expands without duplicating id"
  assert_contains "$LAST_OUT" "1 active child(ren)" "fleet secondmate detail from canonical ledger"

  run_capture env PATH="$fb:$PATH" FM_HOME="$home" "$CLI" fleet --limit 2
  expect_code 0 "$LAST_RC" "fleet with --limit"
  assert_contains "$LAST_OUT" "count: 2 of 3 total" "fleet limited count"
  assert_contains "$LAST_OUT" "fleet[2]{id,kind,state,repo}:" "fleet limited rows"
  assert_contains "$LAST_OUT" "firstmate-axi fleet --limit 3" "fleet limit reveal hint"

  run_capture env PATH="$fb:$PATH" FM_HOME="$home" "$CLI" fleet --repo nonexistent
  expect_code 0 "$LAST_RC" "fleet filtered empty"
  assert_contains "$LAST_OUT" "count: 0 of 3 total" "fleet empty filter keeps total"
  assert_contains "$LAST_OUT" "0 fleet entries matching repo=nonexistent" "fleet empty filter message"
  assert_contains "$LAST_OUT" "Run \`firstmate-axi fleet\` to see all 3 fleet entries" "fleet empty filter reveal hint"
  pass "home and fleet read canonical fm-fleet-snapshot.sh data with minimal schemas, counts, filters, and --fields"
}

test_tasks_list_filters_limit_fields_and_toon_quoting() {
  local home fb
  home=$(make_home rich-tasks)
  fb=$(write_rich_fixture "$home")

  run_capture env PATH="$fb:$PATH" FM_HOME="$home" "$CLI" tasks
  expect_code 0 "$LAST_RC" "tasks default"
  assert_contains "$LAST_OUT" "count: 6" "tasks total count"
  assert_contains "$LAST_OUT" "tasks[6]{id,state,repo,title}:" "tasks minimal default schema"
  assert_contains "$LAST_OUT" "special-1,queued,beta,\"Handle: commas, \\\"quotes\\\", and -dash\"" "TOON quotes special chars in tabular cell"
  assert_equals "" "$LAST_ERR" "tasks stderr empty"

  run_capture env PATH="$fb:$PATH" FM_HOME="$home" "$CLI" tasks --state held --fields kind,blocked_by,hold_kind,hold_reason
  expect_code 0 "$LAST_RC" "tasks --state held with --fields"
  assert_contains "$LAST_OUT" "count: 1 of 6 total" "held filter count shows total"
  assert_contains "$LAST_OUT" "tasks[1]{id,state,repo,title,kind,blocked_by,hold_kind,hold_reason}:" "tasks --fields header"
  assert_contains "$LAST_OUT" "hold-1,queued,alpha,Pick output schema,ship,ship-1,captain,captain review needed" "held task row"

  run_capture env PATH="$fb:$PATH" FM_HOME="$home" "$CLI" tasks --repo beta --limit 1
  expect_code 0 "$LAST_RC" "tasks --repo --limit"
  assert_contains "$LAST_OUT" "count: 1 of 2 matching (6 total)" "filtered and limited total count"
  assert_contains "$LAST_OUT" "tasks[1]{id,state,repo,title}:" "limited to 1 row"
  assert_contains "$LAST_OUT" "firstmate-axi tasks --repo beta --limit 2" "reveal hint carries --repo forward"

  run_capture env PATH="$fb:$PATH" FM_HOME="$home" "$CLI" tasks --state "done" --repo beta
  expect_code 0 "$LAST_RC" "tasks filtered empty"
  assert_contains "$LAST_OUT" "count: 0 of 6 total" "empty filter shows total"
  assert_contains "$LAST_OUT" "tasks: 0 done tasks matching repo=beta in this home" "empty filter explicit zero"
  assert_contains "$LAST_OUT" "Run \`firstmate-axi tasks\` to see all 6 tasks" "empty filter reveal hint"
  pass "tasks list supports --state/--repo/--limit/--fields, total counts, empty states, and TOON quoting"
}

test_task_detail_truncation_full_and_not_found() {
  local home fb
  home=$(make_home rich-detail)
  fb=$(write_rich_fixture "$home")

  # Held queued task (short detail -> no truncation, no --full hint)
  run_capture env PATH="$fb:$PATH" FM_HOME="$home" "$CLI" task hold-1
  expect_code 0 "$LAST_RC" "task hold-1"
  assert_contains "$LAST_OUT" "id: hold-1" "task id"
  assert_contains "$LAST_OUT" "title: Pick output schema" "task title"
  assert_contains "$LAST_OUT" "state: queued" "task state"
  assert_contains "$LAST_OUT" "repo: alpha" "task repo"
  assert_contains "$LAST_OUT" "kind: ship" "task kind"
  assert_contains "$LAST_OUT" "blocked_by: ship-1" "task blocker"
  assert_contains "$LAST_OUT" "hold: \"captain: captain review needed\"" "task hold"
  assert_contains "$LAST_OUT" "hold_until: 2026-09-01" "task hold_until"
  assert_contains "$LAST_OUT" "pr: none" "task pr none"
  assert_contains "$LAST_OUT" "report: none" "task report none"
  assert_contains "$LAST_OUT" "Short context note for captain review." "task short detail"
  assert_not_contains "$LAST_OUT" "truncated" "short detail must not truncate"
  assert_not_contains "$LAST_OUT" "--full" "short detail must not suggest --full"
  assert_equals "" "$LAST_ERR" "task detail stderr empty"

  # Live ship task (merges backlog + live state + PR)
  run_capture env PATH="$fb:$PATH" FM_HOME="$home" "$CLI" task ship-1
  expect_code 0 "$LAST_RC" "task ship-1"
  assert_contains "$LAST_OUT" "live_state: working" "live worker state merged"
  assert_contains "$LAST_OUT" "harness: claude" "live worker harness merged"
  assert_contains "$LAST_OUT" "pr: \"https://github.com/o/r/pull/42\"" "ship PR link present"

  # Scout task with report link
  run_capture env PATH="$fb:$PATH" FM_HOME="$home" "$CLI" task scout-1
  expect_code 0 "$LAST_RC" "task scout-1"
  assert_contains "$LAST_OUT" "report: data/scout-1/report.md" "scout report link present"

  # Secondmate (live-only, not in backlog)
  run_capture env PATH="$fb:$PATH" FM_HOME="$home" "$CLI" task mate-1
  expect_code 0 "$LAST_RC" "task mate-1"
  assert_contains "$LAST_OUT" "kind: secondmate" "secondmate kind"
  assert_contains "$LAST_OUT" "state: active_child_work" "secondmate canonical state"
  assert_contains "$LAST_OUT" "repo: \"alpha,beta\"" "secondmate projects as repo"

  # Long multi-line detail -> truncated by default with total char count and --full hint
  run_capture env PATH="$fb:$PATH" FM_HOME="$home" "$CLI" task long-1
  expect_code 0 "$LAST_RC" "task long-1 truncated"
  assert_contains "$LAST_OUT" "... (truncated, " "long detail includes truncation marker"
  assert_contains "$LAST_OUT" "chars total)" "long detail includes total size"
  assert_not_contains "$LAST_OUT" "Line 10:" "long detail omits tail when truncated"
  assert_contains "$LAST_OUT" "help[1]: Run \`firstmate-axi task long-1 --full\` to see complete detail" "truncated detail suggests --full"

  # --full (both trailing and leading flag positions)
  run_capture env PATH="$fb:$PATH" FM_HOME="$home" "$CLI" task long-1 --full
  expect_code 0 "$LAST_RC" "task long-1 --full"
  assert_contains "$LAST_OUT" "Line 10:" "--full shows complete tail"
  assert_not_contains "$LAST_OUT" "... (truncated," "--full removes truncation marker"
  assert_not_contains "$LAST_OUT" "help[" "--full detail omits redundant help"

  run_capture env PATH="$fb:$PATH" FM_HOME="$home" "$CLI" task --full long-1
  expect_code 0 "$LAST_RC" "task --full long-1"
  assert_contains "$LAST_OUT" "Line 10:" "leading --full shows complete tail"

  # Missing task -> exit 1 structured NOT_FOUND on stdout
  run_capture env PATH="$fb:$PATH" FM_HOME="$home" "$CLI" task missing-xyz
  expect_code 1 "$LAST_RC" "missing task exits 1"
  assert_contains "$LAST_OUT" "code: NOT_FOUND" "missing task NOT_FOUND code"
  assert_contains "$LAST_OUT" "Task \`missing-xyz\` not found" "missing task error message"
  assert_contains "$LAST_OUT" "firstmate-axi tasks" "missing task suggests tasks"
  assert_equals "" "$LAST_ERR" "missing task stderr empty"
  pass "task <id> shows merged detail, blockers/holds, PR/report links, truncation with --full, and NOT_FOUND"
}

test_cwd_independence_readonly_and_dependency_errors() {
  local home fb decoy_cwd before_backlog after_backlog no_jq_bin
  home=$(make_home cwd-home)
  fb=$(write_rich_fixture "$home")

  decoy_cwd="$TMP_ROOT/decoy-cwd"
  mkdir -p "$decoy_cwd/data"
  cat > "$decoy_cwd/data/backlog.md" <<'EOF'
## Queued
- [ ] decoy-1 - Wrong backlog from caller cwd (repo: decoy) (kind: ship)
EOF

  before_backlog=$(cat "$home/data/backlog.md")
  # shellcheck disable=SC2016 # Positional parameters expand inside the child bash, not here.
  run_capture bash -c 'cd "$1" && PATH="$2" FM_HOME="$3" "$4" tasks' _ \
    "$decoy_cwd" "$fb:$PATH" "$home" "$CLI"
  expect_code 0 "$LAST_RC" "tasks from unrelated cwd"
  assert_contains "$LAST_OUT" "ship-1" "reads FM_HOME backlog from unrelated cwd"
  assert_not_contains "$LAST_OUT" "decoy-1" "must ignore caller cwd decoy backlog"
  after_backlog=$(cat "$home/data/backlog.md")
  assert_equals "$before_backlog" "$after_backlog" "CLI must remain read-only on backlog"

  # Missing jq produces structured stdout TOON error with exit 1 and no raw noise.
  no_jq_bin="$TMP_ROOT/no-jq-bin"
  mkdir -p "$no_jq_bin"
  for tool in bash env cat grep cut tr dirname basename readlink; do
    local p
    p=$(command -v "$tool" 2>/dev/null || true)
    [ -n "$p" ] && ln -s "$p" "$no_jq_bin/$tool"
  done
  run_capture env PATH="$no_jq_bin" FM_HOME="$home" "$CLI" tasks
  expect_code 1 "$LAST_RC" "missing jq exits 1"
  assert_contains "$LAST_OUT" "code: DEPENDENCY_ERROR" "missing jq structured code"
  assert_contains "$LAST_OUT" "error:" "missing jq structured error"
  assert_equals "" "$LAST_ERR" "missing jq must not leak raw stderr noise"
  pass "firstmate-axi is cwd-independent, read-only, and translates missing dependencies cleanly"
}

test_version_fast_path
test_help_paths
test_unknown_commands_and_flags
test_empty_states
test_home_and_fleet_canonical_data
test_tasks_list_filters_limit_fields_and_toon_quoting
test_task_detail_truncation_full_and_not_found
test_cwd_independence_readonly_and_dependency_errors
