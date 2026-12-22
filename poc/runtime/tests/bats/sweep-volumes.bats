#!/usr/bin/env bats
# bin/sweep-volumes and its wiring into the measuring scripts, behind a stand-in docker. No real container or volume is touched.
#   bats poc/runtime/tests/bats/sweep-volumes.bats

setup() {
  repo="$(cd "$BATS_TEST_DIRNAME/../../../.." && pwd)"
  sweep="$repo/poc/runtime/bin/sweep-volumes"
  w="$BATS_TEST_TMPDIR"
  fake="$w/fake"
  mkdir -p "$fake" "$w/bin" "$w/home" "$w/rec"
  : >"$fake/volumes"
  : >"$fake/containers" # name<TAB>project<TAB>1 if running
  : >"$fake/calls"
  : >"$fake/fail" # names whose removal fails
  cat >"$w/bin/docker" <<'SH'
#!/usr/bin/env bash
f="$FAKE"
printf '%s\n' "$*" >>"$f/calls"
project_of() { sed -n 's/.*label=com\.docker\.compose\.project=\([^ ]*\).*/\1/p' <<<"$1"; }
drop() { awk -F'\t' -v n="$2" '$1 != n' "$1" >"$1.new"; cat "$1.new" >"$1"; }
case "$1 ${2:-}" in
  "volume ls")
    # the list of the volumes fails once (a read of Docker that fails alone: the others answer)
    if [ -f "$f/volume_ls_fails_once" ]; then mv "$f/volume_ls_fails_once" "$f/volume_ls_failed"; echo "Error: daemon not answering" >&2; exit 1; fi
    # or it answers, and says a word on standard error as well (a name of something that is not in the answer)
    [ ! -f "$f/volume_ls_says" ] || cat "$f/volume_ls_says" >&2
    cat "$f/volumes" ;;
  "volume inspect")
    # when the volume was made: one read fails
    if [ -f "$f/volume_inspect_fails_once" ]; then mv "$f/volume_inspect_fails_once" "$f/volume_inspect_failed"; echo "Error: daemon not answering" >&2; exit 1; fi
    if [ -f "$f/created" ]; then cat "$f/created"; else date -Iseconds; fi ;;
  "volume rm")
    grep -qxF -- "$3" "$f/fail" && { echo "Error response from daemon: volume is in use" >&2; exit 1; }
    drop "$f/volumes" "$3"; echo "$3" ;;
  "system df") awk '{ print $1 " 1.5GB" }' "$f/volumes" ;;
  "ps -a")
    # one listing of a project's containers fails, then the daemon answers again (the listing of every container is left alone)
    if [ -f "$f/ps_a_fails_once" ] && [[ "$*" == *label=* ]]; then mv "$f/ps_a_fails_once" "$f/ps_a_failed"; echo "Error: daemon not answering" >&2; exit 1; fi
    # or the Nth listing of a project's containers fails (ps_a_fail_on holds N): the first is the sweep's wait, the second its removal
    if [[ "$*" == *label=* ]]; then
      n=$(( $(cat "$f/ps_a_n" 2>/dev/null || echo 0) + 1 )); echo "$n" >"$f/ps_a_n"
      if [ -f "$f/ps_a_fail_on" ] && [ "$n" = "$(cat "$f/ps_a_fail_on")" ]; then : >"$f/ps_a_failed"; echo "Error: daemon not answering" >&2; exit 1; fi
    fi
    # or a listing of a project's containers answers, and says a word on standard error as well
    if [ -f "$f/ps_a_says" ] && [[ "$*" == *label=* ]]; then cat "$f/ps_a_says" >&2; fi
    p="$(project_of "$*")"; awk -F'\t' -v p="$p" 'p == "" || $2 == p { print $1 }' "$f/containers" ;;
  "ps --filter")
    # the list of the running containers fails once
    if [ -f "$f/ps_running_fails_once" ]; then mv "$f/ps_running_fails_once" "$f/ps_running_failed"; echo "Error: daemon not answering" >&2; exit 1; fi
    awk -F'\t' -v p="$(project_of "$*")" '$2 == p && $3 == 1 { print $1 }' "$f/containers" ;;
  "stop "*) awk -F'\t' -v OFS='\t' -v n="$2" '$1 == n { $3 = 0 } 1' "$f/containers" >"$f/c.new"; cat "$f/c.new" >"$f/containers"; echo "$2" ;;
  "rm "*)
    grep -qxF -- "$2" "$f/fail" && { echo "Error response from daemon: cannot remove" >&2; exit 1; }
    drop "$f/containers" "$2"; echo "$2" ;;
  "inspect -f") echo PEAK_LAB_SCALE=10000 ;;
  "inspect --format")
    # the start and the end of each container named: $f/times has name<TAB>started<TAB>finished; any other container never ran
    [ ! -f "$f/inspect_fails" ] || { echo "Error: daemon" >&2; exit 1; }
    # when the containers ran: one read fails
    if [ -f "$f/inspect_fails_once" ]; then mv "$f/inspect_fails_once" "$f/inspect_failed"; echo "Error: daemon" >&2; exit 1; fi
    shift 3
    for n in "$@"; do
      awk -F'\t' -v n="$n" '$1 == n { print $2; print $3; found = 1 } END { if (!found) { print "0001-01-01T00:00:00Z"; print "0001-01-01T00:00:00Z" } }' "$f/times" 2>/dev/null \
        || { echo "0001-01-01T00:00:00Z"; echo "0001-01-01T00:00:00Z"; }
    done ;;
  "exec -i")
    case "$*" in
      *"ladder.php scenario"*) echo "10000 odd80" ;;
      *"ladder.php rungs"*) echo 1 ;;
    esac ;;
  "network ls") echo net1 ;;
  "network inspect") case "$*" in *Internal*) echo true ;; *) echo net ;; esac ;;
  "compose -p")
    p="$3"
    case "$*" in
      *" up "*)
        printf '%s_measure-dbdata\n' "$p" >>"$f/volumes"
        printf '%s-measure-db-1\t%s\t1\n' "$p" "$p" >>"$f/containers" ;;
      *" down "*) awk -F'\t' -v p="$p" '$2 != p' "$f/containers" >"$f/c.new"; cat "$f/c.new" >"$f/containers" ;;
      *"/bin/inner/measure.php"*)
        [ -z "${FAKE_RECORD:-}" ] || printf '{\n    "exit": %s,\n    "scales": []\n}\n' "${FAKE_SUMMARY_EXIT:-0}" >"$PEAK_OUT_DIR/summary.json"
        exit "${FAKE_MEASURE_EXIT:-0}" ;;
      *"/bin/inner/explain-at-scale.php"*)
        case "$*" in
          *--step=plan*) echo none >"$PEAK_OUT_DIR/plan.profile"; echo 0 >"$PEAK_OUT_DIR/plan.groups" ;;
          *--step=finalize*) [ -z "${FAKE_RECORD:-}" ] || echo '{}' >"$PEAK_OUT_DIR/explain.json" ;;
        esac ;;
      *"/bin/inner/variance-plan.php"*)
        echo 0 >"$PEAK_OUT_DIR/plan.groups"
        [ -z "${FAKE_RECORD:-}" ] || echo row >"$PEAK_OUT_DIR/index.tsv" ;;
      *"/bin/inner/capture-build.php"*) [ -z "${FAKE_RECORD:-}" ] || echo '{}' >"$PEAK_OUT_DIR/capture.json" ;;
    esac ;;
esac
exit 0
SH
  chmod +x "$w/bin/docker"
  export FAKE="$fake" PATH="$w/bin:$PATH" HOME="$w/home" PEAK_SIM_STATE_DIR="$w/state" PEAK_SIM_LOG_DIR="$w/logs"
  unset PEAK_KEEP_VOLUMES PEAK_ORPHAN_MIN_AGE_HOURS PEAK_COMPOSE_PROJECT PEAK_OUT_DIR PEAK_PHP_IMAGE PEAK_APP_ROOT PEAK_MEASURE_RUN_ID
  [ "$(command -v docker)" = "$w/bin/docker" ] # never the real one
  vol=peak-measure-t1_measure-dbdata
  proj=peak-measure-t1
}

add_volume() { echo "$1" >>"$fake/volumes"; }
add_container() { printf '%s\t%s\t%s\n' "$1" "$2" "${3:-0}" >>"$fake/containers"; }
# The script compares whole seconds, and the file system stamps a record with a clock that can lag by a few milliseconds behind `date`:
# a record written in the same second as the note could look a second older than it. So the note is written one second earlier.
note() {
  "$sweep" register --project="$proj" --volume="$vol" --record="$w/rec/summary.json" --end-line="$w/rec/summary.json::\"exit\": 0" "$@" || return
  [ ! -f "$PEAK_SIM_STATE_DIR/$vol" ] || sed -i "s/^since=\(.*\)/since=$(( $(sed -n 's/^since=//p' "$PEAK_SIM_STATE_DIR/$vol") - 1 ))/" "$PEAK_SIM_STATE_DIR/$vol"
}
a_measured_stack() { add_volume "$vol"; add_container "$proj-measure-db-1" "$proj"; add_container "$proj-measure-php-1" "$proj"; }
write_record() { echo '{ "exit": 0 }' >"$w/rec/summary.json"; }
removals() { grep -E '^(volume rm|rm|stop) ' "$fake/calls" || true; }
table_has() { grep -q -P "$1" "$w/logs/volume-sweep.tsv"; } # a row: time, name, size, action, reason
# the note says it is $1 seconds old: begun, last used and (for the sweeps) first seen stopped that long ago
set_idle() { sed -i '/^idle=/d' "$PEAK_SIM_STATE_DIR/$vol"; echo "idle=$(($(date +%s) - $1))" >>"$PEAK_SIM_STATE_DIR/$vol"; } # $1 seconds ago
age_note() { sed -i "s/^since=.*/since=$(($(date +%s) - $1))/; s/^used=.*/used=$(($(date +%s) - $1))/" "$PEAK_SIM_STATE_DIR/$vol"; set_idle "$1"; date -d "@$(($(date +%s) - $1))" -Iseconds >"$fake/created"; }

# --- the record is there: removed, by name -------------------------------------------------------------------------------

@test "record complete: the containers and the volume are removed by name" {
  a_measured_stack
  note
  write_record
  run "$sweep" after --volume="$vol" --code=0
  [ "$status" -eq 0 ]
  [ ! -s "$fake/volumes" ]
  [ ! -s "$fake/containers" ]
  grep -qxF "rm $proj-measure-db-1" "$fake/calls"
  grep -qxF "rm $proj-measure-php-1" "$fake/calls"
  grep -qxF "volume rm $vol" "$fake/calls"
  ! grep -q -E 'prune| -f| -v( |$)|--volumes|--force' <(removals)
  table_has "\t$vol\t1.5GB\tremoved\t"
}

# --- no record: kept ------------------------------------------------------------------------------------------------------

kept_after() { # $1 exit code of the run; nothing may be removed
  run "$sweep" after --volume="$vol" --code="$1"
  [ "$status" -eq 0 ]
  [ -z "$(removals)" ]
  grep -qxF "$vol" "$fake/volumes"
  [[ "$output" == *"KEPT $vol"* ]]
  table_has "\t$vol\t1.5GB\tkept\t"
}

@test "no record: nothing is removed and it says so" { a_measured_stack; note; kept_after 0; }
@test "an empty record: nothing is removed" { a_measured_stack; note; : >"$w/rec/summary.json"; kept_after 0; }
@test "a record without its end mark: nothing is removed" { a_measured_stack; note; echo '{ "exit": 13 }' >"$w/rec/summary.json"; kept_after 0; }
@test "a record older than the run: nothing is removed" { a_measured_stack; write_record; touch -d '2 hours ago' "$w/rec/summary.json"; note; kept_after 0; }
@test "a run that failed: nothing is removed even with a record" { a_measured_stack; note; write_record; kept_after 1; }
@test "a run with no note: nothing is removed" { a_measured_stack; write_record; kept_after 0; }
@test "PEAK_KEEP_VOLUMES=1: nothing is removed, also later" {
  a_measured_stack; note; write_record
  PEAK_KEEP_VOLUMES=1 kept_after 0
  sed -i 's/\t1$/\t0/' "$fake/containers"
  run "$sweep" orphans
  [ -z "$(removals)" ]
  table_has "\t$vol\t1.5GB\tneeds-decision\tkept on purpose"
}

# --- it cannot be removed: loud -------------------------------------------------------------------------------------------

@test "the volume cannot be removed: exit 1, a line on standard error and a row with name, size, action, reason" {
  a_measured_stack; note; write_record
  echo "$vol" >"$fake/fail"
  run "$sweep" after --volume="$vol" --code=0
  [ "$status" -eq 1 ]
  [[ "$output" == *"!!! COULD NOT REMOVE $vol (1.5GB)"* ]]
  table_has "\t$vol\t1.5GB\tfailed\tError response from daemon: volume is in use"
  grep -qxF "$vol" "$fake/volumes"
}

@test "a container cannot be removed: exit 1, loud, and the volume is not tried" {
  a_measured_stack; note; write_record
  echo "$proj-measure-db-1" >"$fake/fail"
  run "$sweep" after --volume="$vol" --code=0
  [ "$status" -eq 1 ]
  [[ "$output" == *"COULD NOT REMOVE $proj-measure-db-1"* ]]
  table_has "\t$proj-measure-db-1\t-\tfailed\t"
  ! grep -q '^volume rm' "$fake/calls"
}

@test "the daemon does not answer: exit 1 and loud, not a silent nothing" {
  a_measured_stack; note; write_record
  printf '#!/usr/bin/env bash\nexit 1\n' >"$w/bin/docker"
  run "$sweep" after --volume="$vol" --code=0
  [ "$status" -eq 1 ]
  [[ "$output" == *"COULD NOT REMOVE $vol"* ]]
  run "$sweep" orphans
  [ "$status" -eq 1 ]
  [[ "$output" == *"could not be listed"* ]]
}

# --- names that do not fit ------------------------------------------------------------------------------------------------

@test "names that do not fit the pattern are never touched" {
  local v
  for v in dryrun25eas-n30000_measure-dbdata scratch_data other-app_mysql-data peak-dev2_mysql-data \
    41f7c28bd17e45ac334af295c979aa6a1b4402785ce5025f0ab74793c1263b0d; do
    add_volume "$v"
    run "$sweep" register --project=x --volume="$v" --record="$w/rec/summary.json"
    write_record
    run "$sweep" after --volume="$v" --code=0
    [ "$status" -eq 0 ]
  done
  run "$sweep" orphans
  [ "$status" -eq 0 ]
  [ -z "$(removals)" ]
  [ "$(wc -l <"$fake/volumes")" -eq 5 ]
  table_has "\tdryrun25eas-n30000_measure-dbdata\t1.5GB\tneeds-decision\tshaped like a measurement volume"
  table_has "\tscratch_data\t-\tnot-measurement\t"
  [[ "$output" == *"1 volume(s) need a decision"* ]]
}

@test "a container of the project whose name does not start with peak- is left, and it is loud" {
  a_measured_stack; add_container beautiful_knuth "$proj"; note; write_record
  run "$sweep" after --volume="$vol" --code=0
  [ "$status" -eq 1 ]
  ! grep -qE '^(rm|stop) beautiful_knuth' "$fake/calls"
  ! grep -q '^volume rm' "$fake/calls"
}

# --- leftovers ------------------------------------------------------------------------------------------------------------

@test "orphans: no note links the volume to a record: listed, not removed, however old" {
  add_volume "$vol"
  run "$sweep" orphans
  [ -z "$(removals)" ]
  table_has "\t$vol\t1.5GB\tneeds-decision\tno note"
}

@test "orphans: a run that stopped half way is listed first and removed only after 24 hours without a record" {
  a_measured_stack; sed -i 's/\t1$/\t0/' "$fake/containers"; note
  run "$sweep" orphans
  [ -z "$(removals)" ]
  table_has "\t$vol\t1.5GB\tkept\tno record yet"
  age_note 90000
  run "$sweep" orphans
  [ "$status" -eq 0 ]
  grep -qxF "volume rm $vol" "$fake/calls"
  [ ! -s "$fake/containers" ]
  table_has "\t$vol\t1.5GB\tremoved\ta run that stopped half way"
}

# the 24 hours are counted from the end of the run: a note made 30 hours ago says when the run began, not when it ended
age_used() { sed -i "s/^used=.*/used=$(($(date +%s) - $1))/" "$PEAK_SIM_STATE_DIR/$vol"; set_idle "$1"; }

@test "orphans: a run that began 30 hours ago and has just ended is left, and removed 24 hours after its end" {
  a_measured_stack; note; age_note "$((30 * 3600))" # the run has ended: its containers are stopped, it left no record
  run "$sweep" after --volume="$vol" --code=1
  [ "$status" -eq 0 ]
  [ -z "$(removals)" ]
  run "$sweep" orphans
  [ "$status" -eq 0 ]
  [ -z "$(removals)" ]
  table_has "\t$vol\t1.5GB\tkept\tno record yet; left for 24 hours from the end of the run"
  age_used "$((23 * 3600))"
  run "$sweep" orphans
  [ -z "$(removals)" ]
  age_used "$((25 * 3600))"
  run "$sweep" orphans
  [ "$status" -eq 0 ]
  grep -qxF "volume rm $vol" "$fake/calls"
  [ ! -s "$fake/containers" ]
  table_has "\t$vol\t1.5GB\tremoved\ta run that stopped half way: no record 24 hours after its end"
}

@test "orphans: a run that exited 0 and left no record is counted the same way" {
  a_measured_stack; note; age_note "$((30 * 3600))"
  run "$sweep" after --volume="$vol" --code=0
  run "$sweep" orphans
  [ -z "$(removals)" ]
  table_has "\t$vol\t1.5GB\tkept\tno record yet"
}

@test "orphans: a sweep that sees a container of the run running counts the 24 hours from that sweep" {
  a_measured_stack; sed -i 's/\t0$/\t1/' "$fake/containers"; note; age_note "$((30 * 3600))" # the containers are running
  run "$sweep" orphans
  [ -z "$(removals)" ]
  table_has "\t$vol\t-\tin-use\t"
  sed -i 's/\t1$/\t0/' "$fake/containers"
  run "$sweep" orphans
  [ -z "$(removals)" ]
  table_has "\t$vol\t1.5GB\tkept\tno record yet"
  age_used "$((25 * 3600))"
  run "$sweep" orphans
  grep -qxF "volume rm $vol" "$fake/calls"
}

@test "orphans: a note with no time of use (made before it was kept) is counted from the note or the first sweep that sees it stopped, whichever is later" {
  a_measured_stack; sed -i 's/\t1$/\t0/' "$fake/containers"; note; age_note "$((30 * 3600))"
  sed -i '/^used=/d; /^idle=/d' "$PEAK_SIM_STATE_DIR/$vol"
  run "$sweep" orphans
  [ -z "$(removals)" ]
  set_idle "$((25 * 3600))"
  run "$sweep" orphans
  grep -qxF "volume rm $vol" "$fake/calls"
}

# a run that stopped without its `after` (the machine went down, the process was killed) leaves the note as it was when the run
# began or when a sweep last saw it running: the wait is counted from the first sweep that sees it stopped, never from that older time
@test "orphans: a run that stopped without its after is left for 24 hours from the first sweep that sees it stopped" {
  a_measured_stack; note; age_note "$((30 * 3600))" # begun 30 hours ago and its last sign of life is as old; nobody called `after`
  sed -i '/^idle=/d' "$PEAK_SIM_STATE_DIR/$vol"
  stop_all # the containers are stopped, and no sweep has seen them running since
  run "$sweep" orphans
  [ "$status" -eq 0 ]
  [ -z "$(removals)" ]
  table_has "\t$vol\t1.5GB\tkept\tno record yet"
  grep -q '^idle=[0-9]' "$PEAK_SIM_STATE_DIR/$vol"
  set_idle "$((23 * 3600))"
  run "$sweep" orphans
  [ -z "$(removals)" ]
  set_idle "$((25 * 3600))"
  run "$sweep" orphans
  [ "$status" -eq 0 ]
  grep -qxF "volume rm $vol" "$fake/calls"
  [ ! -s "$fake/containers" ]
  table_has "\t$vol\t1.5GB\tremoved\ta run that stopped half way"
}

@test "orphans: a container seen running again takes the idle mark away, and the wait starts from the stop after that" {
  a_measured_stack; note; age_note "$((30 * 3600))"; stop_all
  set_idle "$((25 * 3600))" # it had been seen stopped for 25 hours ...
  sed -i 's/\t0$/\t1/' "$fake/containers" # ... and now it runs again
  run "$sweep" orphans
  [ -z "$(removals)" ]
  ! grep -q '^idle=' "$PEAK_SIM_STATE_DIR/$vol"
  stop_all
  run "$sweep" orphans
  [ -z "$(removals)" ]
  table_has "\t$vol\t1.5GB\tkept\tno record yet"
}

@test "reuse: a lab run that stopped without its after is left for 72 hours from the first sweep that sees it stopped" {
  a_measured_stack; lab_note; age_note "$(hours 100)"; stop_all
  sed -i '/^idle=/d' "$PEAK_SIM_STATE_DIR/$vol"
  run "$sweep" orphans
  [ -z "$(removals)" ]
  table_has "\t$vol\t1.5GB\tkept\tused by a calibration; left for 72 hours"
  set_idle "$(hours 71)"
  run "$sweep" orphans
  [ -z "$(removals)" ]
  set_idle "$(hours 73)"
  run "$sweep" orphans
  grep -qxF "volume rm $vol" "$fake/calls"
}

@test "orphans: PEAK_ORPHAN_MIN_AGE_HOURS makes the wait longer and never shorter than 24 hours" {
  a_measured_stack; sed -i 's/\t1$/\t0/' "$fake/containers"; note; age_note "$((23 * 3600))"
  PEAK_ORPHAN_MIN_AGE_HOURS=0 run "$sweep" orphans
  [ -z "$(removals)" ]
  table_has "\t$vol\t1.5GB\tkept\tno record yet; left for 24 hours"
  age_note "$((25 * 3600))"
  PEAK_ORPHAN_MIN_AGE_HOURS=48 run "$sweep" orphans
  [ -z "$(removals)" ]
  run "$sweep" orphans
  grep -qxF "volume rm $vol" "$fake/calls"
}

@test "orphans: a complete record left behind is removed at once" {
  add_volume "$vol"; note; write_record
  run "$sweep" orphans
  grep -qxF "volume rm $vol" "$fake/calls"
}

@test "orphans: a running container means a run is using it" {
  a_measured_stack; sed -i 's/\t0$/\t1/' "$fake/containers"; note; age_note 90000
  run "$sweep" orphans
  [ -z "$(removals)" ]
  table_has "\t$vol\t-\tin-use\t"
}

@test "orphans: a volume made long after the note is another one: listed, not removed" {
  add_volume "$vol"; note; age_note 90000; date -Iseconds >"$fake/created"
  run "$sweep" orphans
  [ -z "$(removals)" ]
  table_has "\t$vol\t1.5GB\tneeds-decision\tthe note is not of this volume"
}

@test "hold keeps a paused run for a decision, and forget drops the note" {
  add_volume "$vol"; note; age_note 90000
  run "$sweep" hold --volume="$vol" --reason="paused at the mark"
  run "$sweep" orphans
  [ -z "$(removals)" ]
  "$sweep" forget --volume="$vol"
  run "$sweep" orphans
  [ -z "$(removals)" ]
  table_has "\t$vol\t1.5GB\tneeds-decision\tno note"
}

# --- wiring: the real measuring scripts ------------------------------------------------------------------------------------

an_app() { mkdir -p "$w/app/vendor"; : >"$w/app/vendor/autoload.php"; echo '{}' >"$w/static.json"; }
run_script() { run bash "$repo/poc/runtime/bin/$1" --app="$w/app" --static="$w/static.json" --out="$w/rec" "${@:2}"; }
the_project() { sed -n 's/^compose -p \([^ ]*\) .* up .*/\1/p' "$fake/calls" | head -1; }

@test "wiring measure: with the record, the run's volume is removed; the project is peak-measure-<run id>" {
  an_app
  FAKE_RECORD=1 run_script measure
  [ "$status" -eq 0 ]
  p="$(the_project)"
  [[ "$p" =~ ^peak-measure-[0-9a-f]{12}$ ]]
  grep -qxF "volume rm ${p}_measure-dbdata" "$fake/calls"
  [ ! -s "$fake/volumes" ]
}

@test "wiring measure: without the record the volume stays and it says so" {
  an_app
  run_script measure
  [ "$status" -eq 0 ]
  p="$(the_project)"
  grep -qxF "${p}_measure-dbdata" "$fake/volumes"
  ! grep -q '^volume rm' "$fake/calls"
  [[ "$output" == *"KEPT ${p}_measure-dbdata"* ]]
}

@test "wiring measure: a failed run keeps the volume" {
  an_app
  FAKE_RECORD=1 FAKE_MEASURE_EXIT=13 FAKE_SUMMARY_EXIT=13 run_script measure
  [ "$status" -eq 13 ]
  ! grep -q '^volume rm' "$fake/calls"
}

@test "wiring capture: removed only when capture.json and summary.json are there" {
  an_app
  FAKE_RECORD=1 run_script capture
  [ "$status" -eq 0 ]
  p="$(the_project)"
  [[ "$p" =~ ^peak-capture-[0-9a-f]{12}$ ]]
  grep -qxF "volume rm ${p}_measure-dbdata" "$fake/calls"
}

explain() { echo '{}' >"$w/c.json"; run bash "$repo/poc/runtime/bin/explain-at-scale" --capture="$w/c.json" --tasks="$w/c.json" --app="$w/app" --scale=100 --small-scale=10 --out="$w/rec" --label=n30000 "$@"; }
variance() { echo '[]' >"$w/c.json"; run bash "$repo/poc/runtime/bin/variance-run" --app="$w/app" --tasks="$w/c.json" --scale=100 --out="$w/rec" --label=n1 --source-commit=abc --dbs=1; }

@test "wiring explain-at-scale: named peak-eas-<label>, removed with its record, kept without" {
  an_app
  FAKE_RECORD=1 explain
  [ "$status" -eq 0 ]
  p="$(the_project)"
  [ "$p" = peak-eas-n30000 ]
  grep -qxF "volume rm ${p}_measure-dbdata" "$fake/calls"
  : >"$fake/calls"; rm -rf "${w:?}/rec"
  explain
  [ "$status" -eq 0 ]
  ! grep -q '^volume rm' "$fake/calls"
}

@test "wiring explain-at-scale: --keep-db keeps the volume even with the record" {
  an_app
  FAKE_RECORD=1 explain --keep-db
  [ "$status" -eq 0 ]
  ! grep -q '^volume rm' "$fake/calls"
  [[ "$output$(cat "$w/rec/n30000/run.log")" == *"asked to keep its databases"* ]]
}

@test "wiring variance-run: named peak-var-<label>-db<n>, removed with its record, kept without" {
  an_app
  FAKE_RECORD=1 variance
  [ "$status" -eq 0 ]
  p="$(the_project)"
  [ "$p" = peak-var-n1-db1 ]
  grep -qxF "volume rm ${p}_measure-dbdata" "$fake/calls"
  : >"$fake/calls"; rm -rf "${w:?}/rec"
  variance
  [ "$status" -eq 0 ]
  ! grep -q '^volume rm' "$fake/calls"
}

@test "wiring: --keep-stack removes nothing" {
  an_app
  FAKE_RECORD=1 run_script measure --keep-stack
  [ "$status" -eq 0 ]
  [ -z "$(removals)" ]
}

@test "names: a project that does not start with peak- is not started" {
  an_app
  PEAK_COMPOSE_PROJECT=dryrun25eas-n30000 run_script measure
  [ "$status" -ne 0 ]
  ! grep -q ' up ' "$fake/calls"
  [[ "$output" == *"must start with peak-"* ]]
}

@test "names: explain-at-scale and variance-run refuse a prefix without peak-" {
  an_app; echo '{}' >"$w/c.json"
  run bash "$repo/poc/runtime/bin/explain-at-scale" --capture="$w/c.json" --tasks="$w/c.json" --app="$w/app" --scale=100 --small-scale=10 --out="$w/rec" --label=n1 --project-prefix=dryrun25eas
  [ "$status" -eq 2 ]
  [[ "$output" == *"starting with peak-"* ]]
  run bash "$repo/poc/runtime/bin/variance-run" --app="$w/app" --tasks="$w/c.json" --scale=100 --out="$w/rec" --label=n1 --source-commit=abc --project-prefix=dryrun25eas
  [ "$status" -eq 2 ]
  [[ "$output" == *"starting with peak-"* ]]
  ! grep -q ' up ' "$fake/calls"
}

# --- wiring: the ladder chain ---------------------------------------------------------------------------------------------

a_chain() { # the real chain and clean-up; every other tool it calls is a recorder
  lab="$w/chain/lab"; out="$w/labout"
  mkdir -p "$lab/bin" "$w/chain/runtime/bin" "$out/run" "$w/repo"
  cp "$repo/poc/lab/bin/measure-ladder-chain" "$repo/poc/lab/bin/_lab.sh" "$lab/bin/"
  cp "$sweep" "$w/chain/runtime/bin/"
  local t
  for t in use-db check-limits check-oom read-memory read-table-stats; do printf '#!/usr/bin/env bash\nexit 0\n' >"$lab/bin/$t"; done
  cat >"$lab/bin/measure-ladder" <<'SH'
#!/usr/bin/env bash
for a in "$@"; do case "$a" in --scenario=*) s="${a#*=}" ;; --scale=*) n="${a#*=}" ;; esac; done
[ "${FAKE_LADDER_FAIL:-}" = "$s" ] && exit 13
mkdir -p "$PEAK_LAB_OUT_DIR/ladder/$s-$n"
echo '{}' >"$PEAK_LAB_OUT_DIR/ladder/$s-$n/ladder.json"
SH
  chmod +x "$lab/bin/"*
  git -C "$w/repo" init -q
  add_volume peak-lab-dbdata
  add_container peak-lab-db peak-lab 1
  add_container peak-lab-app peak-lab 1
}
chain() {
  PEAK_REPO_ROOT="$w/repo" PEAK_LAB_STATE_DIR="$w/labstate" PEAK_LAB_OUT_DIR="$out" \
    run bash "$lab/bin/measure-ladder-chain" --scale=1000 --predictions=p.json --statement-record=c.json --out-dir="$out/run" --scenarios="s-1 s-2" "$@"
}

@test "wiring chain: every scenario recorded: the lab's containers and data volume are removed by name" {
  a_chain
  chain
  [ "$status" -eq 0 ]
  grep -qxF "rm peak-lab-db" "$fake/calls"
  grep -qxF "rm peak-lab-app" "$fake/calls"
  grep -qxF "volume rm peak-lab-dbdata" "$fake/calls"
}

@test "wiring chain: a scenario that fails keeps everything and says so" {
  a_chain
  FAKE_LADDER_FAIL=s-2 chain
  [ "$status" -eq 13 ]
  [ -z "$(removals)" ]
  [[ "$output" == *"KEPT peak-lab-dbdata"* ]]
}

@test "wiring chain: a rehearsal (--max-steps) keeps everything" {
  a_chain
  chain --max-steps=2
  [ "$status" -eq 0 ]
  [ -z "$(removals)" ]
}

@test "wiring chain: a stop at the mark keeps everything" {
  a_chain
  : >"$out/run/STOP"
  chain
  [ "$status" -eq 0 ]
  [ -z "$(removals)" ]
}

# --- a lab's database that is used again and again: calibration and a single ladder -----------------------------------------

lab_note() { "$sweep" register --kind="${1:-calibration}" --project="$proj" --volume="$vol"; }
stop_all() { sed -i 's/\t1$/\t0/' "$fake/containers"; }
hours() { echo $(($1 * 3600)); }

@test "reuse: the end of a calibration removes nothing, with or without a failure, and notes it" {
  a_measured_stack; lab_note
  for code in 0 13; do
    run "$sweep" after --volume="$vol" --code="$code"
    [ "$status" -eq 0 ]
    [[ "$output" == *"KEPT $vol"* ]]
    table_has "\t$vol\t1.5GB\tkept\tused by a calibration \\(exit $code\\)"
  done
  [ -z "$(removals)" ]
}

@test "reuse: without a container for 72 hours the volume and the stopped containers are removed, not before" {
  a_measured_stack; lab_note; stop_all
  age_note "$(hours 71)"
  run "$sweep" orphans
  [ -z "$(removals)" ]
  table_has "\t$vol\t1.5GB\tkept\tused by a calibration; left for 72 hours"
  age_note "$(hours 73)"
  run "$sweep" orphans
  [ "$status" -eq 0 ]
  grep -qxF "volume rm $vol" "$fake/calls"
  [ ! -s "$fake/containers" ]
  table_has "\t$vol\t1.5GB\tremoved\tno container has used it for 72 hours"
}

@test "reuse: a next run within 72 hours starts the count again, so the volume stays past 72 hours from the first" {
  a_measured_stack; lab_note; stop_all
  age_note "$(hours 71)"
  lab_note ladder
  run "$sweep" after --volume="$vol" --code=0
  [ "$status" -eq 0 ]
  # 71 hours after the second run, 142 after the first: the count is from the second
  sed -i "s/^used=.*/used=$(($(date +%s) - $(hours 71)))/" "$PEAK_SIM_STATE_DIR/$vol"
  date -d "@$(($(date +%s) - $(hours 142)))" -Iseconds >"$fake/created"
  run "$sweep" orphans
  [ -z "$(removals)" ]
  grep -qxF "$vol" "$fake/volumes"
}

@test "reuse: a running container is use, and the count starts from the last sweep that saw it" {
  a_measured_stack; sed -i 's/\t0$/\t1/' "$fake/containers"; lab_note; age_note "$(hours 100)"
  run "$sweep" orphans
  [ -z "$(removals)" ]
  table_has "\t$vol\t-\tin-use\t"
  stop_all
  run "$sweep" orphans
  [ -z "$(removals)" ]
  table_has "\t$vol\t1.5GB\tkept\tused by a calibration"
}

@test "reuse: PEAK_ORPHAN_MIN_AGE_HOURS longer than 72 makes the wait longer" {
  add_volume "$vol"; lab_note; age_note "$(hours 100)"
  PEAK_ORPHAN_MIN_AGE_HOURS=120 run "$sweep" orphans
  [ -z "$(removals)" ]
  PEAK_ORPHAN_MIN_AGE_HOURS=090 run "$sweep" orphans
  grep -qxF "volume rm $vol" "$fake/calls"
}

@test "reuse: PEAK_KEEP_VOLUMES=1 is noted before the run, so a killed run keeps its database too" {
  add_volume "$vol"
  PEAK_KEEP_VOLUMES=1 lab_note
  age_note "$(hours 500)"
  run "$sweep" orphans
  [ -z "$(removals)" ]
  table_has "\t$vol\t1.5GB\tneeds-decision\tkept on purpose \\(keep\\)"
}

@test "reuse: a chain paused at the mark stays paused after a calibration on the same database" {
  add_volume "$vol"; note
  "$sweep" hold --volume="$vol" --reason="paused at the mark"
  lab_note
  run "$sweep" after --volume="$vol" --code=0
  age_note "$(hours 500)"
  run "$sweep" orphans
  [ -z "$(removals)" ]
  table_has "\t$vol\t1.5GB\tneeds-decision\tkept on purpose \\(paused\\)"
}

@test "reuse: an unknown kind is refused" {
  run "$sweep" register --kind=other --project="$proj" --volume="$vol"
  [ "$status" -eq 2 ]
}

# --- a row that asks for a person is closed when the thing is gone --------------------------------------------------------

rows_of() { awk -F'\t' -v n="$1" -v a="$2" '$2 == n && $4 == a' "$w/logs/volume-sweep.tsv" | wc -l; }

@test "gone: a volume that could not be removed and was then removed by hand gets one gone row" {
  a_measured_stack; note; write_record
  echo "$vol" >"$fake/fail"
  run "$sweep" after --volume="$vol" --code=0
  [ "$status" -eq 1 ]
  run "$sweep" orphans # still there: no gone row
  [ "$(rows_of "$vol" gone)" -eq 0 ]
  : >"$fake/volumes"
  run "$sweep" orphans
  run "$sweep" orphans
  [ "$status" -eq 0 ]
  [ "$(rows_of "$vol" gone)" -eq 1 ]
  [ "$(awk -F'\t' -v n="$vol" '$2 == n { a = $4 } END { print a }' "$w/logs/volume-sweep.tsv")" = gone ]
}

@test "gone: needs-decision rows and a failed container row are closed the same way" {
  add_volume "$vol"; add_volume dryrun25eas-n30000_measure-dbdata
  add_container beautiful_knuth "$proj"
  printf 't\tbeautiful_knuth\t-\tfailed\tx\n' >"$w/table.seed"
  mkdir -p "$w/logs"; cp "$w/table.seed" "$w/logs/volume-sweep.tsv"
  run "$sweep" orphans
  [ "$(rows_of "$vol" needs-decision)" -eq 1 ]
  [ "$(rows_of beautiful_knuth gone)" -eq 0 ]
  : >"$fake/volumes"; : >"$fake/containers"
  run "$sweep" orphans
  [ "$(rows_of "$vol" gone)" -eq 1 ]
  [ "$(rows_of dryrun25eas-n30000_measure-dbdata gone)" -eq 1 ]
  [ "$(rows_of beautiful_knuth gone)" -eq 1 ]
}

@test "gone: a failed listing of all volumes is closed once the listing works, and not while docker is down" {
  cp "$w/bin/docker" "$w/docker.ok"
  printf '#!/usr/bin/env bash\nexit 1\n' >"$w/bin/docker"
  run "$sweep" orphans
  [ "$status" -eq 1 ]
  [ "$(rows_of '(all volumes)' gone)" -eq 0 ]
  cp "$w/docker.ok" "$w/bin/docker"
  run "$sweep" orphans
  [ "$status" -eq 0 ]
  [ "$(rows_of '(all volumes)' gone)" -eq 1 ]
}

# --- wiring: calibration, a single ladder, the chain's own note -----------------------------------------------------------

a_lab() { # the real calibration and ladder scripts and clean-up; every other tool they call is a recorder
  lab="$w/reuse/lab"; out="$w/labout"
  mkdir -p "$lab/bin" "$lab/scenarios" "$w/reuse/runtime/bin" "$out/calibration/c1" "$out/trial/trial-cal-2-10000/rung-01-1"
  cp "$repo/poc/lab/bin/measure-calibration" "$repo/poc/lab/bin/measure-ladder" "$repo/poc/lab/bin/_lab.sh" "$lab/bin/"
  cp "$sweep" "$w/reuse/runtime/bin/"
  local t
  for t in bin/preflight bin/check-writes bin/check-tables bin/check-limits bin/check-oom bin/read-memory scenarios/calibration-gate; do
    printf '#!/usr/bin/env bash\nexit 0\n' >"$lab/$t"; chmod +x "$lab/$t"
  done
  chmod +x "$lab/bin/"*
  echo '{ "duration_sec": 1, "warmup_sec": 1 }' >"$w/plan.json"
  echo '{}' >"$out/calibration/c1/record.json"
  echo '{}' >"$out/trial/trial-cal-2-10000/rung-01-1/record.json"
  echo '{}' >"$out/targets-10000.json"
  add_volume peak-lab-dbdata
  add_container peak-lab-db peak-lab 1
}
calibration() { PEAK_REPO_ROOT="$w/reuse" PEAK_LAB_STATE_DIR="$w/labstate" PEAK_LAB_OUT_DIR="$out" run bash "$lab/bin/measure-calibration" --estimate="$w/plan.json" --run="c1:$w/plan.json" --request-timeout=600s --statement-record="$w/plan.json" "$@"; }
ladder() { PEAK_REPO_ROOT="$w/reuse" PEAK_LAB_STATE_DIR="$w/labstate" PEAK_LAB_OUT_DIR="$out" run bash "$lab/bin/measure-ladder" --trial=cal-2 --statement-record="$w/plan.json" "$@"; }

@test "wiring calibration: it notes the volume as a calibration and removes nothing" {
  a_lab
  calibration --measure=c1
  [ "$status" -eq 0 ]
  grep -qx 'kind=calibration' "$PEAK_SIM_STATE_DIR/peak-lab-dbdata"
  [ -z "$(removals)" ]
  table_has "\tpeak-lab-dbdata\t1.5GB\tkept\tused by a calibration \\(exit 0\\)"
}

@test "wiring calibration: a run that fails keeps the volume and still notes its use" {
  a_lab; rm "$out/calibration/c1/record.json" "$out/targets-10000.json"
  calibration --measure=c1
  [ "$status" -eq 2 ]
  table_has "\tpeak-lab-dbdata\t1.5GB\tkept\tused by a calibration \\(exit 2\\)"
  [ -z "$(removals)" ]
}

@test "wiring calibration: --gate-only takes no note" {
  a_lab
  calibration --gate-only
  [ "$status" -eq 0 ]
  [ ! -e "$PEAK_SIM_STATE_DIR/peak-lab-dbdata" ]
}

@test "wiring ladder: a single ladder notes the volume as a ladder and removes nothing" {
  a_lab
  ladder
  [ "$status" -eq 0 ]
  grep -qx 'kind=ladder' "$PEAK_SIM_STATE_DIR/peak-lab-dbdata"
  [ -z "$(removals)" ]
  table_has "\tpeak-lab-dbdata\t1.5GB\tkept\tused by a ladder \\(exit 0\\)"
}

@test "wiring ladder: inside a chain it takes no note" {
  a_lab
  PEAK_LAB_NOTE_HELD=1 ladder
  [ "$status" -eq 0 ]
  [ ! -e "$PEAK_SIM_STATE_DIR/peak-lab-dbdata" ]
}

@test "wiring chain: its steps are told that the chain holds the note" {
  a_chain
  cat >>"$lab/bin/measure-ladder" <<'SH'
echo "${PEAK_LAB_NOTE_HELD:-unset}" >>"$PEAK_LAB_OUT_DIR/held"
SH
  chain
  [ "$status" -eq 0 ]
  [ "$(sort -u "$out/held")" = 1 ]
}

@test "wiring chain: an old note of the same database, containers stopped, does not remove it before the chain measures" {
  a_chain; stop_all
  vol=peak-lab-dbdata proj=peak-lab note
  vol=peak-lab-dbdata age_note "$(hours 500)"
  FAKE_LADDER_FAIL=s-1 chain
  [ "$status" -eq 13 ]
  [ -z "$(removals)" ]
  grep -qxF peak-lab-dbdata "$fake/volumes"
}

@test "wiring selfcheck: the default project is peak-selfcheck-<6 hex>, fits the 21 characters --project allows, and is the one its steps are given" {
  mkdir -p "$w/app/vendor" "$w/tools"
  : >"$w/app/vendor/autoload.php"
  echo '{}' >"$w/static.json"
  # a stand-in for the first step: it writes down the project it was given and fails, so that nothing else runs (no PHP, no Docker)
  printf '#!/usr/bin/env bash\nprintf "%%s" "$PEAK_COMPOSE_PROJECT" >"$STEP_PROJECT"\nexit 3\n' >"$w/tools/capture"
  chmod +x "$w/tools/capture"
  PEAK_SELFCHECK_TOOLS="$w/tools" STEP_PROJECT="$w/step-project" run "$repo/poc/runtime/bin/selfcheck" \
    --app="$w/app" --static="$w/static.json" --scale=20000 --out="$w/out"
  [ "$status" -eq 15 ]
  [ -f "$w/step-project" ]
  project="$(cat "$w/step-project")"
  [[ "$project" =~ ^peak-selfcheck-[0-9a-f]{6}$ ]]
  [ "${#project}" -le 21 ]
  [[ "$project" =~ ^peak-[a-z0-9_-]{0,16}$ ]] # the pattern the --project option itself checks
}

# --- the wait is counted from the last time a container of the project ran ------------------------------------------------

ran() { # $1 container, $2 and $3 how many hours ago it started and ended; docker says the time with nanoseconds
  printf '%s\t%s\t%s\n' "$1" "$(date -u -d "@$(($(date +%s) - $2 * 3600))" +%Y-%m-%dT%H:%M:%S.123456789Z)" "$(date -u -d "@$(($(date +%s) - $3 * 3600))" +%Y-%m-%dT%H:%M:%S.987654321Z)" >>"$fake/times"
}

@test "last run: a stopped container of a lab database that ended 10 hours ago holds the 72 hours, whatever the note says" {
  a_measured_stack; lab_note; stop_all
  age_note "$(hours 100)" # the note and the sweep that saw it stopped are 100 hours old
  ran "$proj-measure-db-1" 12 10
  run "$sweep" orphans
  [ -z "$(removals)" ]
  grep -qxF "$vol" "$fake/volumes"
  table_has "\t$vol\t1.5GB\tkept\tused by a calibration; left for 72 hours"
}

@test "last run: when the stopped containers ended more than 72 hours ago the lab database is removed" {
  a_measured_stack; lab_note; stop_all
  age_note "$(hours 100)"
  ran "$proj-measure-db-1" 90 80
  ran "$proj-measure-php-1" 80 73
  run "$sweep" orphans
  [ "$status" -eq 0 ]
  grep -qxF "volume rm $vol" "$fake/calls"
}

@test "last run: it holds the 24 hours of a run with no record too" {
  a_measured_stack; note; stop_all
  age_note "$(hours 30)"
  ran "$proj-measure-php-1" 40 2
  run "$sweep" orphans
  [ -z "$(removals)" ]
  table_has "\t$vol\t1.5GB\tkept\tno record yet"
}

# --- a read of Docker that fails stands for nothing: the volume is kept, the read is named, the next sweep decides again ------
# Six reads stand between the sweep and a removal. In each test below ONE of them fails, once, while the others answer; the volume of a
# calibration's lab that nobody has used for 100 hours (due for removal after 72) must then stay, with the table and standard error
# naming the read, and the next sweep, in which the read works, removes the very same volume.
a_due_lab() { a_measured_stack; lab_note; stop_all; age_note "$(hours 100)"; }
removed_by_the_next_sweep() {
  run "$sweep" orphans
  [ "$status" -eq 0 ]
  grep -qxF "volume rm $vol" "$fake/calls"
  ! grep -qxF "$vol" "$fake/volumes"
}

@test "read fails: the volume list" {
  a_due_lab
  : >"$fake/volume_ls_fails_once"
  run "$sweep" orphans
  [ "$status" -eq 1 ]
  [ -f "$fake/volume_ls_failed" ] # that read did fail, once, inside the sweep
  [ -z "$(removals)" ]
  grep -qxF "$vol" "$fake/volumes"
  [[ "$output" == *"the volumes could not be listed"* ]]
  table_has "\t\\(all volumes\\)\t-\tfailed\tthe volumes could not be listed"
  removed_by_the_next_sweep
}

@test "read fails: the running containers" {
  a_due_lab
  : >"$fake/ps_running_fails_once"
  run "$sweep" orphans
  [ "$status" -eq 1 ]
  [ -f "$fake/ps_running_failed" ]
  [ -z "$(removals)" ]
  grep -qxF "$vol" "$fake/volumes"
  [[ "$output" == *"the running containers of $proj could not be listed"* ]]
  table_has "\t$vol\t-\tfailed\tthe running containers of $proj could not be listed"
  removed_by_the_next_sweep
}

@test "read fails: the containers of the wait" {
  a_due_lab # old enough to be removed, if the list had been empty
  echo 1 >"$fake/ps_a_fail_on" # the first listing of the project's containers is the sweep's wait
  run "$sweep" orphans
  [ "$status" -eq 0 ] # kept by this sweep, which is not a failure to remove
  [ -f "$fake/ps_a_failed" ]
  [ -z "$(removals)" ]
  grep -qxF "$vol" "$fake/volumes"
  [[ "$output" == *"the containers of $proj could not be listed for the wait"* ]]
  table_has "\t$vol\t1.5GB\tkept\tthe containers of $proj could not be listed for the wait"
  removed_by_the_next_sweep
}

@test "read fails: the containers of the removal" {
  a_due_lab
  echo 2 >"$fake/ps_a_fail_on" # the second listing is the one the removal makes, after the wait was answered
  run "$sweep" orphans
  [ "$status" -eq 1 ]
  [ -f "$fake/ps_a_failed" ]
  [ -z "$(removals)" ] # not a stop, not an rm, not a volume rm
  grep -qxF "$vol" "$fake/volumes"
  [ -s "$fake/containers" ]
  [[ "$output" == *"COULD NOT REMOVE $vol"* ]]
  [[ "$output" == *"the containers of $proj could not be listed for the removal"* ]]
  table_has "\t$vol\t1.5GB\tfailed\tthe containers of $proj could not be listed for the removal"
  removed_by_the_next_sweep
}

@test "read fails: when the containers ran" {
  a_due_lab
  : >"$fake/inspect_fails_once"
  run "$sweep" orphans
  [ "$status" -eq 0 ]
  [ -f "$fake/inspect_failed" ]
  [ -z "$(removals)" ]
  grep -qxF "$vol" "$fake/volumes"
  [[ "$output" == *"the daemon did not say when the containers of $proj ran"* ]]
  table_has "\t$vol\t1.5GB\tkept\tthe daemon did not say when the containers of $proj ran"
  removed_by_the_next_sweep
}

@test "read fails: when the volume was made" {
  a_due_lab
  : >"$fake/volume_inspect_fails_once"
  run "$sweep" orphans
  [ "$status" -eq 0 ]
  [ -f "$fake/volume_inspect_failed" ]
  [ -z "$(removals)" ]
  grep -qxF "$vol" "$fake/volumes"
  [[ "$output" == *"when $vol was made cannot be read"* ]]
  table_has "\t$vol\t1.5GB\tneeds-decision\twhen the volume was made cannot be read"
  removed_by_the_next_sweep
}

# A read that worked and said a word on standard error: that word is not an answer. Only standard output is taken for names, so
# the word cannot reach a stop, an rm or a volume rm, which have no label to stop them.
@test "a read that worked: a name on standard error of the container list is not stopped or removed" {
  a_due_lab
  add_container peak-other-run-measure-db-1 peak-other-run 1 # a container of another run, there and running
  echo "peak-other-run-measure-db-1" >"$fake/ps_a_says"
  run "$sweep" orphans
  [ "$status" -eq 0 ]
  grep -qxF "volume rm $vol" "$fake/calls" # the volume of this run is removed, with its own containers
  grep -qxF "rm $proj-measure-db-1" "$fake/calls"
  [ -z "$(removals | grep 'peak-other' || true)" ] # not a stop, not an rm, not a volume rm
  grep -qP '^peak-other-run-measure-db-1\tpeak-other-run\t1$' "$fake/containers" # and the container is still there, running
}

@test "a read that worked: a name on standard error of the volume list is not removed" {
  a_due_lab
  other=peak-other-run_measure-dbdata
  "$sweep" register --kind=calibration --project=peak-other-run --volume="$other" # a note of another run, due for removal, whose volume is not listed
  sed -i "s/^since=.*/since=$(( $(date +%s) - $(hours 100) ))/; s/^used=.*/used=$(( $(date +%s) - $(hours 100) ))/" "$PEAK_SIM_STATE_DIR/$other"
  echo "idle=$(( $(date +%s) - $(hours 100) ))" >>"$PEAK_SIM_STATE_DIR/$other" # first seen stopped 100 hours ago: nothing keeps it
  echo "$other" >"$fake/volume_ls_says"
  run "$sweep" orphans
  [ "$status" -eq 0 ]
  grep -qxF "volume rm $vol" "$fake/calls"
  [ -z "$(removals | grep 'peak-other' || true)" ]
}

@test "last run: when the daemon cannot list the containers of an old run with no record, nothing is removed, and the table and stderr say so" {
  a_measured_stack; note; stop_all
  age_note "$(hours 30)" # past the 24 hours
  : >"$fake/ps_a_fails_once"
  run "$sweep" orphans
  [ -f "$fake/ps_a_failed" ]
  [ -z "$(removals)" ]
  grep -qxF "$vol" "$fake/volumes"
  table_has "\t$vol\t1.5GB\tkept\tthe containers of $proj could not be listed"
  [[ "$output" == *"the containers of $proj could not be listed"* ]]
  run "$sweep" orphans
  [ "$status" -eq 0 ]
  grep -qxF "volume rm $vol" "$fake/calls"
}

# the lab's own helper: every start, stop, restart or recreation through it is a use of the lab
lab_compose() { # the real _lab.sh, with the stand-in docker; $@ is what compose is given
  PEAK_REPO_ROOT="$w/repo" PEAK_LAB_STATE_DIR="$w/labstate" PEAK_LAB_OUT_DIR="$w/labout" PEAK_LAB_COMPOSE_FILES="$w/lab.compose.yaml" \
    bash -c 'source "$1"; shift; compose "$@"' _ "$repo/poc/lab/bin/_lab.sh" "$@"
}
note_value() { sed -n "s/^$1=//p" "$PEAK_SIM_STATE_DIR/$vol"; }

@test "lab compose: a lab brought up and down between two sweeps is not removed by the second one" {
  vol=peak-lab-dbdata; proj=peak-lab
  mkdir -p "$w/repo"; add_volume "$vol"; lab_note; age_note "$(hours 100)" # a calibration ended 100 hours ago; a sweep saw the lab stopped then
  lab_compose up -d
  lab_compose down --remove-orphans
  [ "$(note_value used)" -ge $(($(date +%s) - 60)) ]
  [ -z "$(note_value idle)" ]
  run "$sweep" orphans
  [ -z "$(removals)" ]
  grep -qxF "$vol" "$fake/volumes"
  table_has "\t$vol\t1.5GB\tkept\tused by a calibration; left for 72 hours"
  # 71 hours after that down the volume is still there, and 73 hours after it, it goes
  sed -i "s/^used=.*/used=$(($(date +%s) - $(hours 71)))/" "$PEAK_SIM_STATE_DIR/$vol"; set_idle "$(hours 71)"
  run "$sweep" orphans
  [ -z "$(removals)" ]
  sed -i "s/^used=.*/used=$(($(date +%s) - $(hours 73)))/" "$PEAK_SIM_STATE_DIR/$vol"; set_idle "$(hours 73)"
  run "$sweep" orphans
  grep -qxF "volume rm $vol" "$fake/calls"
}

@test "lab compose: up, down, stop, start and restart each note the use and take the idle mark away; ps and exec do not" {
  vol=peak-lab-dbdata; proj=peak-lab
  mkdir -p "$w/repo"; add_volume "$vol"; lab_note
  local c
  for c in up down stop start restart; do
    age_note "$(hours 100)"
    lab_compose "$c"
    [ "$(note_value used)" -ge $(($(date +%s) - 60 )) ] || { echo "$c did not note the use"; false; }
    [ -z "$(note_value idle)" ] || { echo "$c left the idle mark"; false; }
  done
  for c in ps logs exec config; do
    age_note "$(hours 100)"
    lab_compose "$c"
    [ "$(note_value used)" -lt $(($(date +%s) - $(hours 99))) ] || { echo "$c noted a use"; false; }
    [ -n "$(note_value idle)" ]
  done
}

@test "lab compose: a failed start still notes the use, keeps its exit code, and a lab with no note gets none" {
  vol=peak-lab-dbdata; proj=peak-lab
  mkdir -p "$w/repo"
  run lab_compose up -d
  [ "$status" -eq 0 ]
  [ ! -e "$PEAK_SIM_STATE_DIR/$vol" ]
  printf '#!/usr/bin/env bash\nexit 5\n' >"$w/bin/docker"
  add_volume "$vol"; lab_note
  run lab_compose up -d
  [ "$status" -eq 5 ]
  [ "$(note_value used)" -ge $(($(date +%s) - 60)) ]
}

@test "lab compose: a note with no time of use gets one" {
  vol=peak-lab-dbdata; proj=peak-lab
  mkdir -p "$w/repo"; add_volume "$vol"; lab_note
  sed -i '/^used=/d' "$PEAK_SIM_STATE_DIR/$vol"
  lab_compose down
  [ "$(grep -c '^used=' "$PEAK_SIM_STATE_DIR/$vol")" -eq 1 ]
  [ "$(note_value used)" -ge $(($(date +%s) - 60)) ]
  grep -qx 'project=peak-lab' "$PEAK_SIM_STATE_DIR/$vol"
}

# --- a database that was asked to be kept stays kept -----------------------------------------------------------------------

@test "keep: a calibration or a ladder on a database kept on purpose does not make it a leftover again" {
  add_volume "$vol"; note --state=keep
  lab_note
  grep -qx 'state=keep' "$PEAK_SIM_STATE_DIR/$vol"
  lab_note ladder
  run "$sweep" after --volume="$vol" --code=0
  age_note "$(hours 500)"
  run "$sweep" orphans
  [ -z "$(removals)" ]
  table_has "\t$vol\t1.5GB\tneeds-decision\tkept on purpose \\(keep\\)"
  # build-db forgets the note: new material, and then the next calibration is a plain one
  "$sweep" forget --volume="$vol"
  lab_note
  grep -qx 'state=running' "$PEAK_SIM_STATE_DIR/$vol"
}

# --- the end mark of an appended log belongs to this run -----------------------------------------------------------------------

@test "end line: a line of an earlier run in an appended log is not this run's end" {
  a_measured_stack
  echo '2026-12-01T10:00:00+09:00 CHAIN DONE (s-1) run=111-1' >"$w/rec/chain.log"
  "$sweep" register --project="$proj" --volume="$vol" --record="$w/rec/chain.log" --end-line="$w/rec/chain.log::CHAIN DONE \\(.*run=222-2\$"
  echo '2026-12-22T10:00:00+09:00 CHAIN START' >>"$w/rec/chain.log"
  kept_after 0
  echo '2026-12-22T11:00:00+09:00 CHAIN DONE (s-1) run=222-2' >>"$w/rec/chain.log"
  run "$sweep" after --volume="$vol" --code=0
  grep -qxF "volume rm $vol" "$fake/calls"
}

@test "wiring chain: the end line is tied to this chain's run, and a chain.log from an earlier chain does not end it" {
  a_chain
  echo '2026-12-01T10:00:00+09:00 CHAIN DONE (s-1 s-2) run=111-1' >"$out/run/chain.log"
  chain
  [ "$status" -eq 0 ]
  mark="$(sed -n 's/.* CHAIN DONE (s-1 s-2) run=//p' "$out/run/chain.log" | tail -n 1)"
  [[ "$mark" =~ ^[0-9]+-[0-9]+$ ]] && [ "$mark" != 111-1 ]
  grep -qxF "volume rm peak-lab-dbdata" "$fake/calls"
}
