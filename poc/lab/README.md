# The lab (`docs/simulator-spec.md` section 7.2)

A closed environment in which BookStack really runs under load, so the backtest has something to be compared with. An
experiment like `poc/runtime/`, not part of the official tool. It needs Docker and the `poc/runtime/README.md` safety
conditions 1 to 5 hold here too, and condition 6 is the lab's own (below: how each one is carried over to php-fpm).

| Path | What it is |
| --- | --- |
| `compose/lab.compose.yaml` | the sealed stack: MySQL 8, BookStack under php-fpm, nginx, k6, and a container that builds databases |
| `compose/lab.leaky.override.yaml`, `compose/lab.ports.override.yaml` | TEST ONLY: laid over the stack to make it leak (an ordinary network, a published port) |
| `compose/Dockerfile.fpm`, `compose/php/`, `compose/nginx/`, `compose/mysql-conf/` | the PHP image and the settings of each server |
| `app/entry.php` | the one entry script of php-fpm (the safety conditions 2, 4, 5 and 6; below). It calls `EntryGuard` (`poc/runtime/src/LabEntry/`) for every request |
| `bin/up`, `bin/down`, `bin/ps` | start (with the closed-network check; exit 11 and nothing left running if it fails), stop, list |
| `bin/preflight` | the closed-network check, also run by `up`, `build-db` and `use-db` |
| `bin/build-db`, `bin/use-db` | build the database of one scale (the builder's own build; the app's own rebuild of a table is not run on it, see "What the lab cannot say"; the printed line keeps the rows of every table after the build: `poc/runtime/README.md`, "The maintenance state of the databases"); point the app at one |
| `bin/predict-ladder` | the ladder prediction (`docs/simulator-spec.md` 7.2 and 7.3): for each target scenario, the utilisation at each of the 13 rps stages (point and safe side), the naive estimate, and the limit rps solved from the proportional form. The point is one estimate; the safe side takes the marks of the estimate made at the scenario's own count of rows (`--safe-estimate=<dir>`, one per count; a count with no estimate stops it). The naive estimate is chosen among the calibration scenarios at N_0 only, the count of rows given with the required `--naive-count=<rows>` (for example `--naive-count=10000`; no default, nothing is guessed from the largest count in the file): a calibration scenario at any other count (cal-4, cal-5) is no candidate, and with no scenario at N_0 it stops (exit 37). It writes, as a record that is not used for a pass or a failure, the calibration's range per scenario (each leave-one-out fit's coefficients, utilisation at every stage and limit rps). It makes no prediction when a calibration coefficient was cut to 0 or `cal-3-orig` is among the calibration scenarios. With `--drop-marked-routes` (off by default; without it the output is byte for byte what it was) it takes the routes that the placeholder side or the memory side of the mark flags at the scenario's count out of every target's mix and gives their share to the rest of their group in proportion (`docs/simulator-spec.md` 7.4.4, D226); it stops with exit 38 when a group is left empty, 39 when a request is predicted over half of `--request-timeout-s` (default 1800), 40 when the scenario file lacks the placeholder or memory limit. With `--warmup-from-marks` as well (only with `--drop-marked-routes`, else exit 2; off by default, and then the output is byte for byte what it was) every stage of every scenario also gets `warmup_sec` (the length of the discarded start in whole seconds, 60 or more) and `warmup_basis` (`route`, `upper_bound_sec`): the largest, over the routes that stay in the mix after the allocation, of the upper bound of one request's time that the CPU-time mark gives (`docs/simulator-spec.md` 7.4.5), rounded up; it is worked out from the prediction alone, and a bound over 900 s stops the run with exit 39 as above. The committed prediction files of the earlier backtests are not rewritten and have none Sends no request; the code is `poc/runtime/src/Simulate/Ladder/`, which calls the calibration and prediction parts of `bin/simulate` |
| `bin/measure-ladder`, `bin/prediction-gate` | measure one prediction scenario up the rps ladder (below), behind the gate: the committed prediction file, and behind the write guards (`--statement-record=<capture.json>` is required unless `--dry-run`). A prediction made with `predict-ladder --drop-marked-routes` carries an `allocation`; `measure-ladder` then sends that (the shares of the scenario's `rps_after`, the dropped routes not sent; `ALLOCATION` line, `<scenario>-<count>/allocation.json`, `make-plan --allocation`), and refuses (exit 2) an allocation that disagrees with itself or with its stages. A prediction with none is measured exactly as before, unless `--require-allocation` is given (default off; the B chain gives it): then a prediction that does not state an allocation for the scenario, even one that drops no route, is refused (exit 2) before any container. `--max-steps=<N>` (1 to 99, default off; then nothing changes) ends the scenario after its first N steps, counting the ones already recorded: a setting for a rehearsal of the tools, not the stopping rule (the line `MAX-STEPS` says so); refused with `--trial` |
| `bin/measure-ladder-chain`, `bin/read-table-stats`, `bin/lab-config-b` | **the B chain and B's settings** (decisions.md D227). `measure-ladder-chain --scale=<rows> --predictions=<file> --statement-record=<capture.json> --out-dir=<dir under the out directory> [--scenarios="s-1 .. s-5"] [--request-timeout=<k6 duration>] [--stop-mark=<file>] [--max-steps=<N>]` measures s-1 .. s-5 one after the other with `bin/measure-ladder --scheme=B`; before each scenario it copies the app and web logs, makes the app and web containers again (`bin/use-db`) and reads the limits (`bin/check-limits --require=unlimited`). **The stop mark:** if the file `--stop-mark` (default `<out-dir>/STOP`) exists when a scenario is about to be entered, the chain does not enter it: it reads the memory and the table statistics, copies the logs, writes `CHAIN STOP at mark before <scenario>` to `chain.log` and the scenarios not run to `chain.stopped`, and exits 0; a scenario that has begun is never cut, and nothing is killed. `--max-steps=<N>` (default off) is handed to `bin/measure-ladder` for every scenario so that each ends after its first N steps (a rehearsal of the chain; `chain.log` says `max_steps=N`). The request timeout is the load tool's timeout, the least nginx's `fastcgi_read_timeout` may be, and the wait at the end of a step; its default is 1800s, and 2400s under the Bagisto wrapper (`bin/with-bagisto` sets `PEAK_LAB_NGINX_CONF`; the maintainer's ruling of 2026-11-27), and a value given with `--request-timeout` wins. `read-table-stats <scale> <file> <label>` appends `mysql.innodb_table_stats` (read only, no ANALYZE). `lab-config-b apply\|restore\|status` puts B's settings (`config/ladder-b-1800s.diff`: PHP time limit 0, `memory_limit` 4G, nginx 1800s; under the Bagisto wrapper `config/ladder-b-2400s-bagisto.diff`, the same with nginx 2400s on `lab-bagisto.conf`) on the two compose files with `git apply` and takes them off with `git apply -R`; recreate the containers (`bin/use-db`) after either, and never commit with it on |
| `bin/measure-extrapolation` | **the one door to the measurement of test A** (`docs/simulator-spec.md` 7.1, at 300,000 rows): `--estimate=<estimate.json> --marked=<marked-routes.json> measure\|repeat [-- <arguments>]`. It runs `bin/prediction-gate` on both committed files (each a `.json` in `poc/lab/predictions/`, in `HEAD`, no difference from it, nothing else untracked or changed there) and starts `poc/runtime/bin/measure` (`measure`) or `poc/runtime/bin/variance-run` (`repeat`) only if both gates are open; closed is exit 12 with no container touched, a wrong usage is exit 2. It prints the two gate lines first. Calling the runtime tools by hand is not stopped; this is the door where the gate cannot be left out |
| `bin/check-limits` | read the lab's limits (PHP `max_execution_time` and `memory_limit`, php-fpm `request_terminate_timeout`, nginx `fastcgi_read_timeout`) and refuse (exit 13) unless they are the ones the measurement needs: `--require=unlimited --request-timeout=<k6 duration>` (PHP time 0 and memory 4G, pool 0, nginx at least the load tool's timeout), `--require=limited` (PHP 30 and 512M, the mark's check), `--require=none` (read and record only). It only reads; a limit that cannot be read refuses too |
| `bin/check-oom` | the memory guard (below): `save <file>` / `compare <file> [--out=<file>] [--where=<text>]` read the app container's `State.OOMKilled`, `RestartCount`, `State.StartedAt` and its cgroup's `oom` / `oom_kill` counters; `compare` exits 19 when any of them differs from the saved reading, or when one cannot be read. It only reads |
| `bin/read-memory` | the memory record (below): `<file> [--label=<text>]` appends one line with the WSL machine's `MemAvailable`, the app container's `memory.current` / `memory.peak` / `memory.max` and the `oom` / `oom_kill` counters of the app and the database containers. A record only: it exits 0 whatever it could not read (written as `unreadable`), and stops nothing |
| `bin/check-writes`, `bin/check-tables` | the write guards (i) and (iii) of safety condition 6 (below). `check-writes` reads the capture's record of statements and refuses with exit 15; `check-tables` reads the N tables and the server's write counters before and after a scenario (between a ladder's steps, the counters only) and refuses with exit 16, 17 (a count of rows not seen, no query sent) or 18 (unreadable) |
| `bin/measure-calibration` | **the one entry that measures calibration runs.** Calibration is measured from this entry only. It takes the plan and the count of rows of every run of the planned set (`--run=<id>:<plan.json>`, `--run-scale`), and the runs to measure now (`--measure`). Before anything else it calls the calibration gate (`scenarios/calibration-gate`; below) and stops with exit 14, with no container touched, if the set cannot tell the two coefficients apart. For each run it then checks the closed network, reads the limits and refuses unless they are the ones the measurement needs (`bin/check-limits --require=unlimited`, exit 13), records `mysql.innodb_table_stats` before and after, checks the record of statements and the N tables (safety condition 6; `--statement-record=<capture.json>` is required), and measures with the same samplers, k6 and `summarize-run` as the ladder. `--gate-tables=<a,b>` names the tables the gate counts rows of; it goes to the gate alone (the guard of the N tables keeps reading the real tables from `PEAK_LAB_TABLES_FILE`), and without it the gate keeps its default `entities,images,references`: it is for an estimate whose N-axis routes name a pseudo table (decisions.md D264, decision 3). `--gate-only` runs the gate and nothing else. `--search-gate-advisory` (decisions.md D270 decision 1) is for the runs that search a rate only: if the gate refuses (14) the entry prints `GATE ADVISORY`, keeps the degrees in `calibration-gate.json` and the flag and the gate's exit code in `search-gate-advisory.txt` (also in each run's directory), and goes on to measure; any other failure of the gate still stops it, it cannot be given with `--gate-only`, and it is not used for the calibration, the rehearsal or the measurement (the gate that counts is called after R is decided, with the real plans, without it) |
| `tests/run.sh` | the tests of this directory (needs Docker; refuses to run while the lab exists) |
| `bin/analyze-db` | the statistics step after a build: `--scale=<rows> --out=<directory>` runs `ANALYZE TABLE` once on every base table of that scale's database (one statement), writes the server's answer, the timing and `innodb_table_stats` before and after, and refuses a second run for the same directory (exit 3). It changes no row and leaves `STATS_AUTO_RECALC` as it is (decisions.md D181); never run it between two scenarios |
| `bin/with-bagisto` | runs any command above against **the Bagisto lab**, a stack of its own (below): its own project, containers, network, data volume, PHP 8.4 image and state directory, and the Bagisto paths for the list of tables the lab may write, the route list and the N tables, and the web server's own nginx file (`compose/nginx/lab-bagisto.conf`, below) |
| `tests/allowed-writes.sh` | the tests of the write guards over a list of tables that may be written (a stand-in `docker`; the PHP class in a throw-away container; never touches a lab): the three readers of the list agree, each guard accepts the list's tables and refuses the rest, the stack's settings are its own, and each part taken out of a copy is caught |
| `tests/bagisto-stack.sh` | the Bagisto stack started for real: sealed, nothing shared with the BookStack lab (its containers, network and volume are listed before and after), no published port, PHP 8.4 with `calendar`, a POST and a GET at the entry refused, and the guards read on the real server through a made-up database that the test makes and drops. No request goes to any route and no Bagisto database is built |
| `tests/app-cpus.sh` | the CPUs of the app side in the two labs, read from the compose file as Docker renders it (no container is started): the BookStack lab's app and web server on 6 CPUs, cores 2-7; the Bagisto lab's on 10 CPUs, cores 2-7,12-15; the database, k6 and tools cores unchanged and no core shared; the Bagisto wrapper does not take the app's CPUs from the environment; the `--app-cpus` of both measuring scripts is `$PEAK_LAB_APP_CPUS`; php-fpm keeps 16 static workers |
| `tests/bagisto-nginx.sh` | the Bagisto lab's web server file: `lab-bagisto.conf` differs from `lab.conf` by the two keepalive lines and nothing else; the rendered compose files (no container) mount `lab.conf` for the BookStack lab and `lab-bagisto.conf` for the Bagisto lab, and the wrapper does not take either choice from the environment; `nginx -t` and `nginx -T` on both files in a throw-away container (no volume, no network); `bin/lab-config-b` under the wrapper puts B on `lab-bagisto.conf` and restores the bytes, and run alone still works on `lab.conf` |
| `tests/ladder-gate.sh` | the tests of the gate and of its place in front of `measure-ladder` (git and bash only; never touches the lab) |
| `tests/predict-ladder-allocation.sh` | the tests of `bin/predict-ladder --drop-marked-routes` through the command, on the committed records of the fourth backtest (the plain output is the committed bytes; the flag takes a marked route out, keeps the sum, and stops with 38, 39 and 40; `--warmup-from-marks` writes the warm-up by the rule of 7.4.5 and changes nothing else; PHP or the built PHP image, python3 and git; never touches the lab) |
| `tests/extrapolation-gate.sh` | the tests of the gate in front of `bin/measure-extrapolation` (git and bash only; the runtime tools are replaced by a recorder; never touches the lab; one test takes the gate's two lines out of a copy of the door and shows that a closed gate then starts the tool) |
| `tests/memory-limit.sh` | the app container's memory limit tried on a real throw-away container (no network, 64 MiB for memory and swap; the lab itself is not touched): the kernel stops a 200 MiB process in it while the container keeps running, and `bin/check-oom` then stops with 19 and `bin/read-memory` records the limit, the peak and `oom_kill` 1 |
| `tests/limits-guard.sh` | the tests of `bin/check-limits` and of its place in front of every step of `r-1`..`r-5` (a stand-in `docker`; the PHP tools run in throw-away containers; never touches the lab; the load tool being never called is what shows that nothing was measured) |
| `tests/calibration-gate.sh` | the tests of the calibration gate and of its place in front of `bin/measure-calibration` (a stand-in `docker`; the PHP tools run in throw-away containers; never touches the lab; the load tool being never called is what shows that nothing was measured; one test takes the gate's line out of a copy of the entry and shows that the refused set then reaches the load tool) |
| `tests/write-guards.sh` | the tests of the write guards (a stand-in `docker`; never touches the lab; the load tool being never called is what shows that nothing was measured): `bin/check-writes` on made-up records (a write to another table, a DDL statement, an incomplete record and so on are refused, exit 15), `bin/check-tables` (baseline, restart, a changed count, checksum or write counter, a counter row of zeros that appears later and is not a write, the counters-only `step` mode that reads no table, an unreadable reading: exit 16 and 18; the refusal for counts not seen: exit 17, with no query sent), and the wiring in the real `bin/measure-calibration` and `bin/measure-ladder` (each guard stops a measurement before the load tool, and each taken out of a copy no longer does; the guards' order; a calibration run whose N tables change under the load stops before the run is summarized; a ladder stops at the step after which the server's counters show a write to a table other than `views`, before that step is summarized, and finds a changed checksum at the end of the scenario, since it reads no table between steps). `tests/make-statement-record.py` makes the records; and the memory record (`bin/read-memory`, its three lines in `bin/measure-ladder`, and the limit in the compose file) |
| `tests/scenario-timeout.sh` | the tests of `load/scenario.js`'s `REQUEST_TIMEOUT` and its status counts by route, with the real k6 against a stand-in server in throw-away containers (needs Docker; never touches the lab) |
| `tests/ladder-chain.sh` | the tests of the B chain and B's settings (a stand-in `docker`; PHP tools in throw-away containers; k6 only `inspect`; never touches the lab or a database): the stop at the mark (from the start, made during a scenario, at another path, then a restart), the exits of a failed scenario and of a failed recreation, usage errors that call nothing, the request timeout of 1800s on its way to the load tool, to the nginx check and to `gracefulStop`, the lab left at the default or at 600 s refused before the load tool, and `bin/lab-config-b` applying and restoring the compose files byte for byte; and the allocation: a prediction with one is planned at the shares of `rps_after` with the dropped route not sent (all 15 steps under every scheme), one with none is planned as before (`ladder-chain.golden-plans.txt` holds the hashes of 16 plans taken before the change), and one with half an allocation or stages that disagree is refused; `--require-allocation` refuses a prediction with none (and accepts one that drops no route), the chain gives it by default and `--allow-no-allocation` leaves it out; `--max-steps` (D231): the chain hands it to every call and writes it to `chain.log`, without it nothing is carried; `measure-ladder` ends a scenario after N steps (the recorded ones counted, the load tool not called for them) and refuses a bad value or `--trial` before any container |
| `poc/runtime/tests/Unit/LabEntry/` | the tests of the entry's guards (no Docker needed beyond the throw-away PHP container; never touches the lab): the statement rule (`ViewsOnlyWritesTest`), the guard around a request (`EntryGuardTest`), that `app/entry.php` calls every guard, in order, and puts no transaction around a request, and that each guard taken out of a copy of it is caught (`EntryWiringTest`), and that `poc/runtime` still rolls every request back (`RuntimeKeepsRollbackTest`) |
| `routes/`, `load/`, `observe/` | the route list, the load and the observation tools (not described here) |

## Measuring a prediction scenario

```bash
poc/lab/bin/measure-ladder --scenario=t-4 --dry-run                      # plans only; no container is touched
poc/lab/bin/measure-ladder --scenario=t-4 --predictions=poc/lab/predictions/<file>.json --statement-record=<capture.json> [--switch-scale]
```

The scenarios (`t-1` to `t-5`: the count of the 8 N tables and the mix) and the ladder (13 steps from 0.05 to 5.0 rps in total, each
6 minutes at a constant arrival rate with the first minute discarded) are those of `docs/simulator-spec.md` section 7.2. A scenario is
measured step by step from the bottom up and stops after the first step that was at 80% DB utilization or more, or whose rps did not
come out (outside 5%); that step is recorded too. A step whose rps did not come out while the DB was under 80% is recorded as an
app-side stall, with the app's CPU utilization.

- **The count of the tables of a scenario (`--predictions`, `--scale`).** The count is the one the prediction file holds for that scenario
  (its `tables`, all of one count), so a prediction made at another count than the table of `load/ladder.php` (the table says 300,000 for
  `s-1` .. `s-5`; B was predicted at 90,000) is measured at its own count, and the record of each step carries that count. `--scale=<N>`
  only states what the caller expects: it must be the prediction's count, or the tool refuses (exit 2) before any container is touched.
  A prediction file with no such scenario, or with tables of different counts, is refused the same way. The mix, the 15 steps, the window,
  the rule for a valid step and the stopping rule do not depend on the count, and the gate in front of the measurement
  (`bin/prediction-gate`) and the refusal for counts not seen yet (`bin/check-tables`) are as they were. A dry run with no `--predictions`
  takes `--scale` as given, or the table's count.

- **The layout of a step (`--scheme`).** `spec` (the default) is the spec as written. `A` keeps the 5-minute window and starts each
  route's stream at its own time, so each route has a chosen whole number of requests in the window and the total is exactly the
  decided rps times the window. `B` also lengthens the window to the smallest multiple of 40 / rps that is at least 300 s (a step is
  that plus the 60 s discarded). Only the layout changes: the gate, the 80% / 5% stopping rule and the record do not depend on it, and
  the record names the scheme. `--dry-run` prints the table of every step for all three, with the number of requests the window
  would count, its deviation from the decided total, the largest error of a route's count, and the smallest distance of an arrival to
  an edge of the window.
- **The gate.** Before anything else, `bin/prediction-gate` checks that the prediction file (a `.json` in `poc/lab/predictions/`) is in
  `HEAD` and has no difference from it, staged or not, and that nothing else in that directory is untracked or changed. If that cannot
  be confirmed, `measure-ladder` exits 12 and no container has been touched. `--dry-run` does not enforce it (nothing is measured).
- **The scale.** Build the database of a scale and write its targets first (`bin/build-db --scale=N --n-tables=entities,images,references`,
  `bin/targets --static=<analysis.json> --scale=N`); `--switch-scale` points the app at it with `bin/use-db`. Without it, a mismatch stops
  the run (exit 2).
- **The record.** Per step, in `<out>/<scenario>-<scale>/rung-NN-<rps>/`: `plan.json`, `summary.json` (k6), `cpu.txt` and `app-cpu.txt`
  (the DB's and the app's `usage_usec`), `run.json` (`load/summarize-run.php`), and `record.json` (the decided and achieved rps, whether it
  was within 5%, the DB and app CPU utilization, the dropped iterations, the HTTP status counts, the start and end times, the stop
  decision, and the commit of the prediction file). The record also holds the HTTP status counts by route (`http_status_by_route`) and
  the limits the step ran under (`settings`: the PHP `max_execution_time` as a request through php-fpm sees it, php-fpm's
  `request_terminate_timeout`, nginx's `fastcgi_read_timeout`, and the timeout given to k6), read in the containers before the step's
  samplers start; `settings-nginx.txt`, `settings-fpm.txt` and `settings-ini.txt` keep the raw output. A limit that cannot be read stops the
  scenario (exit 13). `ladder.json` collects the steps of the scenario. Each step prints a `RUNG START`
  and a `RUNG END` line. A restart skips the steps that already have a `record.json`.
- **The third backtest (`s-1`..`s-5`, spec 7.4.2).** `--scenario=s-N` measures 30 x N_0 = 300,000 rows (s-1 even, s-2 first80, s-3 last80, s-4 places1235,
  s-5 places1345: 80% on the 1st, 2nd, 3rd and 5th routes of the list for s-4, on the 1st, 3rd, 4th and 5th for s-5, so that the ZIP export (2nd) and the book page (4th) are driven apart). Its ladder is the 13 steps with 0.025 and 0.035 under the lowest (15 steps;
  `ladder.php rungs --scenario=s-N`); the window and the stopping rule are those of 7.2, so under scheme B the two added steps last 1,600 s
  and 1,142 s (40 / rps seconds, rounded to whole seconds; a window of one unit is rounded down, so that the plan stays at 40 requests). Like `r-*` it requires `--request-timeout` and the limits
  guard. `t-*` and `r-*` keep their 13 steps, their tables and their records as they were. `predict-ladder` writes 15 stages when every
  target scenario of the file is one of `s-1`..`s-5`, and 13 otherwise.
- **The re-check (`r-1`..`r-5`, spec 7.4.1).** `--scenario=r-N` measures 5 x N_0 and 20 x N_0 with the same steps, window and stopping rule.
  It requires `--request-timeout=<k6 duration>` (600s in the spec) so that the load tool's timeout is stated and not left to its default;
  for `t-*` the option is optional and without it the load is sent as before. The limits of the lab itself (PHP, nginx) are set outside this
  tool, but a step of `r-*` does not start unless they are the ones this measurement needs: before every step `bin/check-limits
  --require=unlimited` reads them, and if PHP's `max_execution_time` or the pool's `request_terminate_timeout` is not 0, or nginx's
  `fastcgi_read_timeout` is shorter than `--request-timeout`, or any of them cannot be read, the scenario stops with exit 13 and nothing is
  measured (a switch that was forgotten would otherwise be found only after the step's load had been spent). `t-*` and a trial are read and
  recorded as before and not required to be anything. The same check can be put in front of the one-request-at-a-time probe with
  `diagnosis/request_probe.py run --require-limits=unlimited|limited`, and run by hand before any other measurement.
- **The memory limit of B (spec 7.4.2, decisions.md D206 and D208).** B is measured with PHP's `memory_limit` at 4G as well as the time limits off
  (the mark is measured at the default 512M). The limits are set by hand outside the tools, and each change is read back and recorded:
  (1) keep copies of `compose/php/zz-lab.ini` and `compose/nginx/lab.conf` outside the repository; (2) for B, append a comment line (it must start with `;`: PHP's ini reads `#` as a syntax error and the lab then keeps its defaults), `max_execution_time=0` and
  `memory_limit=4G` to `zz-lab.ini` (the later line wins, so the 512M line stays; the pool's `request_terminate_timeout` is already 0s in `zz-lab-fpm.conf`) and set `fastcgi_read_timeout` to 600s in
  `lab.conf`; (3) recreate the app and web containers with `bin/use-db <the scale the app reads>` (the database container is not touched);
  (4) `bin/check-limits --require=unlimited --request-timeout=600s` must say `LIMITS OK` and print `php_memory_limit` 4G; (5) after B, restore the two
  files from the copies, `bin/use-db` again, `bin/check-limits --require=limited` (30 and 512M), and `git diff` of `poc/lab/compose/` must be 0 lines.
  `bin/measure-ladder` (r-* and s-*) and `bin/measure-calibration` refuse to start a step unless `--require=unlimited` holds, so a memory limit left at
  512M (or at 4G for the mark) stops the measurement before any load. Four gigabytes is a limit of PHP, not a reservation: the container has no limit of its own,
  so the worst case is the WSL's memory (D208 records the figures); that is why the next paragraph exists.
- **The memory guard (`bin/check-oom`).** Under 4G a request that takes memory it does not get can end in the kernel killing a process instead of PHP's own
  "Allowed memory size exhausted". `bin/measure-ladder` saves the app container's reading once the app reads the scenario's scale (`<scenario>/oom-baseline.txt`),
  compares it before every step (`oom-before.txt`) and as soon as k6 and the samplers have stopped (`oom-after.txt`), and any change stops the scenario with
  exit 19: the step is not judged and has no record, and `oom-stop.txt` in the step's directory says which step it was. A worker killed by the kernel is made again by the php-fpm
  master, so the container neither exits nor restarts; only the cgroup's `oom_kill` counter shows it, which is why it is read. A reading that cannot be made stops it too.
- **The app container's memory limit and the memory record (`bin/read-memory`).** `compose/lab.compose.yaml` gives `lab-app` (and no other container) `mem_limit` and
  `memswap_limit` of the same value, 6 GiB by default (`PEAK_LAB_APP_MEM_LIMIT` changes both, for example `PEAK_LAB_APP_MEM_LIMIT=5g bin/up`). Read the value as `MemAvailable`
  of the machine, read just before it is set, minus 2 GiB for the agents, dockerd and k6, rounded down to whole GiB: a request that takes memory the machine does not have then
  ends in this container's own out-of-memory stop (which `bin/check-oom` stops a measurement for, and that is what the guard above is for) and not in WSL running out as a whole.
  The `/tmp` and `/scratch` tmpfs count inside the limit. Check it with `docker inspect -f '{{.HostConfig.Memory}} {{.HostConfig.MemorySwap}}' peak-lab-app` and
  `docker exec peak-lab-app cat /sys/fs/cgroup/memory.max`. `bin/measure-ladder` also writes `bin/read-memory`'s line at the scenario's baseline (`<scenario>/mem-baseline.txt`),
  before every step (`mem-before.txt`) and just after k6 ends (`mem-after.txt`): a record only, nothing is judged or stopped by it. The database container's counters are in it
  because when WSL as a whole runs out of memory the kernel can kill `mysqld`, and the app's own counters then say nothing; a database `oom_kill` that moved shows in the records.
  Docker marks `State.OOMKilled` true when the kernel stops a process in a container for memory even though the container goes on running (measured in `tests/memory-limit.sh`).
- **What it uses.** `load/make-plan.php`, `load/scenario.js`, `load/summarize-run.php`, `observe/sample-cpu`; the steps, the stopping rule
  and the record are in `poc/runtime/src/LabLoad/Ladder.php` (`load/ladder.php` is its command line).

A low step has few requests per route in the kept window (0.05 rps in total is 15 requests in 5 minutes), so a whole number of arrivals
per route can put its count outside the 5% of the rps check by arithmetic alone; `--dry-run` prints that count for every step.

## Measuring calibration runs

**Calibration is measured from `bin/measure-calibration` and from nowhere else.** A run measured by a hand-written driver outside this repository has skipped the gate below
and the limits guard, and is not a calibration run of this project.

```bash
# the gate alone: reads files, touches no container of the lab
poc/lab/bin/measure-calibration --estimate=<estimate dir> --run=cal-1:<plan.json> ... --run=cal-7:<plan.json> --run-scale=cal-4:3000 ... --gate-only
# measure some of the runs (the set is still given whole: the gate looks at all of it)
poc/lab/bin/measure-calibration --estimate=<estimate dir> --run=cal-1:<plan.json> ... --run=cal-7:<plan.json> --run-scale=cal-4:3000 ... \
  --measure=cal-6,cal-7 --request-timeout=600s --statement-record=<capture.json> [--switch-scale]
```

**The calibration gate** (`poc/lab/scenarios/calibration-gate`, `docs/simulator-spec.md` 7.4.1). Before a run is measured, the plans, the counts of rows and the estimate alone give the
design matrix X of the fit: one row per run, two columns, the rate of queries Q_i and the rate of rows R_i (the same numbers the fit takes, from `CalibrationPoint::rates`). Each column is
scaled to length 1 (not centred: the fit has no intercept), and the degree is the smallest singular value of that matrix: 1 when the runs are as different as can be, 0 when every run has the
same rows per query. The degree is worked out for the whole set and for every set that leaves one run out; if the smallest is below 0.5 (`CalibrationGate::MIN_DEGREE`) nothing is measured and the entry stops with exit 14. The
degrees are printed and written to `<out>/calibration-gate.json` (and copied into each measured run's directory). No utilization is read; a run whose rps is still to be searched is given at the rps it
is planned at. The tests are `poc/runtime/tests/Unit/LabScenarios/CalibrationGateTest.php` and `tests/calibration-gate.sh`.

## Layout of the stack

One network, `internal: true`, no published port. Container names are fixed so the tools can address them.

| Container | Image | CPU | Role |
| --- | --- | --- | --- |
| `peak-lab-db` (host name `measure-db`) | `mysql:8.4.13` | 2 (cores 0-1) | the database. The statistics' automatic recalculation is left at its default. The buffer pool (2 GB) holds every database of the scenarios |
| `peak-lab-app` | `peak-lab-php` (built here from `php:8.3-fpm`) | 6 (cores 2-7, shared with the web server; the Bagisto lab: 10, cores 2-7,12-15) | php-fpm, 16 static workers (the same pool file in both labs), opcache on |
| `peak-lab-web` (alias `lab-web`) | `nginx:1.30.8-alpine` | cores 2-7 (the Bagisto lab: 2-7,12-15, the app's) | `http://lab-web:8080` to the app's entry script; `:8081/__lab/status` (a counter of requests) and `/__lab/health` |
| `peak-lab-k6` | `grafana/k6:2.4.0` | 2 (cores 8-9) | idle; `docker exec peak-lab-k6 k6 run /load/<script>.js` |
| `peak-lab-tools` | `peak-lab-php` | cores 10-11 | builds databases; not part of the load |

The database's CPU time is read from its own cgroup: `docker exec peak-lab-db cat /sys/fs/cgroup/cpu.stat` (`usage_usec`).

## Start, stop, build

```bash
poc/lab/bin/up                                   # needs PEAK_APP_ROOT (a BookStack checkout with vendor/), or ../peak-sim-trials/bookstack
poc/lab/bin/build-db --scale=10000 --n-tables=entities,images,references
poc/lab/bin/use-db 10000                         # the app reads this scale
poc/lab/bin/down                                 # keeps the databases; --purge removes them
```

`build-db` runs the measurement's own builder (`poc/runtime/bin/inner/build-db.php`, the `bookstack` profile) and takes either
`--n-tables=a,b` (those tables get N rows, every other table the base size) or `--global` (every table N). The database is
named `peak_sim_measure_<run id>_lab_<scale>`. A long build should be started detached (`setsid nohup`).

The throwaway passwords, the run id and the app key are made once and kept in `~/.cache/peak-lab/state.env` (mode 600),
because the database volume outlives `down`. Records go to `~/.cache/peak-lab/out` (outside the repository).

## Safety conditions, carried over

1. **Closed network.** `bin/preflight` refuses (exit 11) unless every network of the project is internal, every container is on
   those networks only and none is privileged or has a published port, and, from inside each container, two public addresses
   and a public name are unreachable while the container's own peers are reachable. It runs at every start.
2. **Only measurement databases.** The same `measure` user (`poc/runtime/compose/mysql-init/10-measure-user.sql`, the one
   grant; not the `performance_schema` grants of the comparison test), and `AppBooter` fixes and proves every connection of the
   app to the measurement database on every request.
3. **Generated data only.** The builder is the measurement's generator.
4. **The app is not modified.** Mounted read-only; the container root is read-only; only `/tmp` and `/scratch` (tmpfs) are
   writable. The compiled views are kept in `/scratch` between requests (`ScratchDir::fixed`), as they are in production.
5. **Side effects are fakes.** `Fakes::install` runs on every request, as in a measurement.
6. **Writes: `views` only, GET only.** This is the lab's own wording of condition 6; `poc/runtime/README.md` keeps its rollback
   and the lab does not use it. The entry script does not wrap a request in a transaction. The only thing the lab may write is
   the page view counter, the `views` table, and only with the two statements the app uses for it (`insert into views` and
   `update views set`; each is committed at once). Only GET and HEAD are served (405 for the rest). Four guards keep it so,
   and each is called from the one place every measurement goes through:
   - (i) *before measuring*: `bin/check-writes --statements=<capture.json>` reads the capture's record of the statements of the
     eight measured routes (`statement_types`: the kind and the text with every literal taken out, counted per route) and refuses
     (exit 15) unless every route is captured, the counts add up to the route's total with nothing unaccounted, and every statement
     is a `select` or an `update`, `insert` or `delete` of `views` alone (a DDL statement, a `SET`, another table, a multi-table
     update, a schema-qualified name, an empty text or two statements in one text are refused: what cannot be judged is refused).
     The record is taken once, in the capture's own throw-away stack; the lab's measuring stack records no statements, so nothing
     here can disturb a measured time. The tool reads a file and touches no container. `bin/measure-calibration` and
     `bin/measure-ladder` call it, on the line marked `WRITE-CHECK`, before the closed-network check and before anything of the
     lab is touched. Both take a **required** `--statement-record=<capture.json>` for it (a real capture's `capture.json`; a
     `--dry-run` of the ladder and `--gate-only` of the calibration need none, nothing is measured there).
   - (ii) *at the entry*: `EntryGuard` (`poc/runtime/src/LabEntry/`), called by `app/entry.php` for every request. Every statement
     is looked at on every connection before it is sent. One that writes anything but `views`, commits implicitly (`COMMIT`,
     `BEGIN`, `SET autocommit`, DDL, `LOCK TABLES`, ...), writes on a connection other than the default one, changes a
     server-wide setting, writes a file, or carries an executable comment (`/*!`, which MySQL runs) is not sent:
     the entry leaves a latch file and the statement raises an error. Every
     later request is then refused with 503 until the lab is rebuilt. A transaction left open by a request, or a statement that
     the watch saw only after it ran (a connection it was not on), leaves the latch too.
   - (iii) *around each scenario*: `bin/check-tables` reads, outside the measured window (after the samplers have stopped, never
     while they run), two things. One is the row count and `CHECKSUM TABLE` of the N tables (`entities`, `images`, `references`;
     `views` is left out because the lab may write it); these read each table whole. The other is the server's own write counters
     per table (`performance_schema`'s `table_io_waits_summary_by_table`: inserts, updates and deletes, which count a prepared
     statement and a write that leaves every row as it was); these read no table. It stops (exit 16) if a count or a checksum
     differs, or if any table other than `views` of the measured database, in that schema or in any schema of the server other
     than its own four, has been written to. The server lists only the tables it has opened, so a counter row whose inserts,
     updates and deletes are all 0 (a table the app opened for the first time during the scenario) is left out of both readings
     before they are compared; a new row with any count above 0 is a write and stops it. A reading that cannot be taken, or a
     server with no counters for the measured database, stops it too (exit 18): it fails closed.
     The count and checksum are taken at the start and the end of a scenario only, not between steps, because reading every
     table whole would change the buffer pool from one step to the next. `bin/measure-calibration` calls it around each run
     (`TABLES-BEFORE`, baseline `<run>/tables-before.tsv`; `TABLES-AFTER`, after k6 and the samplers have stopped,
     `<run>/tables-after.tsv`). `bin/measure-ladder` calls it at the start of the scenario (`TABLES-BEFORE`, baseline
     `<scenario>/tables-before.tsv`, which is kept: a restart is compared with the state the scenario began from), after every
     step with the counters only (`TABLES-STEP`, mode `step`, `<step>/writes-after.tsv`: no table is read, and a write to any table
     other than `views` stops the scenario at that step) and at the end of the scenario with the count and checksum again
     (`TABLES-AFTER`, `<scenario>/tables-after.tsv`). A difference stops the run before it is summarized, so that run or step has
     no record. Delete the baseline when the database is rebuilt on purpose, or the restart stops with exit 16.
     It also refuses (exit 17, no query sent) to read a database of a count of rows that has not been seen yet: anything other
     than 30,000 or fewer, 70,000 and 100,000 (so 50,000 and 200,000 too) is allowed only when `--prediction` names a prediction
     file that passes `bin/prediction-gate` (committed, no difference from `HEAD`) and holds a scenario of that count. The ladder
     passes its `--predictions` file; the calibration has no such file, so it is always refused there.
   - (iv) *the method and the schema*: `app/entry.php` serves GET and HEAD only (405), and a statement that names a schema other
     than the measurement database leaves the latch after the request (every connection of the app is also fixed to the
     measurement database and proved to be, on every request: condition 2).

   What the entry's watch cannot see is a statement the app sends straight to PDO instead of through Laravel's connection;
   (iii) is what covers that, through the checksums and the server's own counters. A `delete from views` or a `replace into views` is refused at the entry although the record in
   (i) may let it pass: only the insert and the update are allowed there, and a route that needs another one stops the lab
   visibly instead of being let through. The tests are in `poc/runtime/tests/Unit/LabEntry/`: each guard taken out of a copy of
   the entry (or turned off) is caught, and `poc/runtime`'s own rollback, its checks of a request that could not be rolled back,
   and its condition 6 are tied down there so that this rule cannot get into the tool's measurement.

## The Bagisto lab, and the tables a lab may write

The Bagisto lab (`docs/simulator-spec.md` 7.4.7) is this same compose file started as a second stack, with `bin/with-bagisto`. Nothing is shared with
the BookStack lab: the project is `peak-lab-bagisto` (so the network is `peak-lab-bagisto_lab-internal`), the containers are `peak-lab-bagisto-db`,
`-app`, `-web`, `-k6` and `-tools`, the data volume is `peak-lab-bagisto-dbdata`, the image is `peak-lab-bagisto-php:8.4`, and the throw-away passwords,
the run id and the records are in `~/.cache/peak-lab-bagisto` (not `~/.cache/peak-lab`). The wrapper refuses to be given the BookStack lab's state
directory, project or prefix. What makes the names differ is one variable, `PEAK_LAB_PREFIX` (default `peak-lab`, which gives every name the BookStack
lab has always had); every script takes the container names from `bin/_lab.sh`, which makes them from it. The build, the closed network, the cores (the
database on 0-1, the app side on 2-7, k6 on 8-9; the one difference below), the memory limit of the app, the read-only root and the guards are the compose file's, the same for both.

The one difference in the cores (`docs/simulator-spec.md` 7.4.7, the maintainer's ruling of 2026-11-25): the Bagisto lab's app and web server have 10 CPUs, on cores
2-7 and 12-15, where the BookStack lab's have 6 on 2-7. `bin/with-bagisto` sets `PEAK_LAB_APP_CPUS=10` and `PEAK_LAB_CPUSET_APP=2-7,12-15` (an own value in the
environment does not win); the compose file's defaults, 6 and 2-7, stay the BookStack lab's. The database stays on 2 CPUs (0-1), k6 on 8-9 and the tools on 10-11,
and php-fpm keeps its 16 static workers (one pool file for both). The app CPU utilization of every calibration run and every step is taken over the same number
(`bin/measure-calibration` and `bin/measure-ladder` pass `--app-cpus="$PEAK_LAB_APP_CPUS"`), which every run's `app_cpu_utilization.cpus` keeps. Cores 12-15 are also what
the host-side development containers of the tests and of the calibration gate use by default (`PEAK_DEV_CPUSET`); nothing of that runs inside a measured window.
`tests/app-cpus.sh` and `tests/bagisto-stack.sh` (4g-4j) pin all of it.

The one difference in the web server (`docs/simulator-spec.md` 7.4.7, the maintainer's ruling of 2026-11-26): the Bagisto lab's nginx reads
`compose/nginx/lab-bagisto.conf`, which is `compose/nginx/lab.conf` less two lines, the upstream's `keepalive 64;` and the location's `fastcgi_keep_conn on;`, so nginx
opens a connection to php-fpm for each request and closes it after the response. Nothing else differs (worker processes, timeouts, buffers, logs). The file is laid over
`lab.compose.yaml` by `compose/lab.bagisto.override.yaml`, which `bin/with-bagisto` names in `PEAK_LAB_COMPOSE_FILES` (with `PEAK_LAB_NGINX_CONF`; an own value
in the environment does not win), so `lab.compose.yaml`, `lab.conf` and the BookStack lab's way of starting are as they were. `bin/lab-config-b` run under the
wrapper puts B's settings on `lab-bagisto.conf` (`config/ladder-b-2400s-bagisto.diff`: `fastcgi_read_timeout 2400s`, the maintainer's ruling of 2026-11-27) and the PHP ini, and leaves `lab.conf` alone; run alone it works on `lab.conf` as before. `config/ladder-b-1800s-bagisto.diff`, the 1800s the Bagisto calibration was measured with, is kept for the record (`--diff=` names it).
`tests/bagisto-nginx.sh` pins all of it (the rendered compose files, `nginx -t` in a throw-away container, `lab-config-b` on a throw-away repository).

What is Bagisto's own is only this: PHP 8.4 or later (the image is built with `PHP_VERSION=8.4` and `PHP_EXTENSIONS=calendar`, the one extension Bagisto's
`composer.json` requires that the BookStack image lacks; the build needs the internet once, like the BookStack one), the profile `bagisto` for the builder
and `bin/targets`, the logins of the entry (below), and three files named by the environment, each a path inside the repository, relative to it:

| Variable | Default in `with-bagisto` | Without it |
| --- | --- | --- |
| `PEAK_LAB_ALLOWED_WRITES_FILE` | `poc/lab/bagisto/allowed-write-tables.txt` | `views` alone, as it has always been |
| `PEAK_LAB_ROUTE_LIST` | `poc/lab/bagisto/route-list.json` | `poc/lab/routes/route-list.json` (BookStack's) |
| `PEAK_LAB_TABLES_FILE` (the N tables; a file path) | `docs/research/bagisto-prep/n-tables.txt` | `entities,images,references` |

`PEAK_LAB_SEEN_SCALES` is the counts above 30,000 that `bin/check-tables` reads without a committed prediction (default `70000 100000`, which BookStack has
seen); `with-bagisto` sets it empty, so for Bagisto every count above 30,000 is refused (exit 17, no query) until a committed prediction holds a scenario of it.

**The tables the lab may write.** The write rule of safety condition 6 is the same for every app: a request writes only the tables of one list, with the
insert and the update only, and nothing else. For BookStack the list is `views`. For another app it is a file: one table name to a line, `#` starts a
comment, a name is letters, digits and underscores (a schema, a quote, a space or a comma in a line is an error, not a name that is guessed at), the names
are case sensitive, and a file that names nothing allows no write at all. The three readers of the file are `poc/runtime/src/LabEntry/AllowedWrites.php`
(the entry), `bin/check-writes` and `bin/check-tables`; one test holds them together. A list that is named and cannot be read is a refusal everywhere
(the entry answers 503, `check-writes` exits 15, `check-tables` exits 2), never a fall back to `views`. A table in both the list and the N tables is a usage
error. The four guards are the ones above with `views` read as "the tables of the list": (i) `check-writes` over the capture's record, (ii) `EntryGuard` at
the entry (`write_outside_allowed_tables` where the BookStack lab says `write_outside_views`; a delete or a replace of a listed table is refused there, as
a delete of `views` is), (iii) `check-tables` before and after a scenario and between steps, (iv) GET and HEAD only and a statement that names another schema.

**The login of a request.** The BookStack lab has two answers: the user `PEAK_LAB_ACT_AS` names, or nobody for `X-Lab-Login: none`. That is unchanged while no
list of logins is offered, whatever the header says. The Bagisto routes need more (a storefront customer on the `customer` guard, an administrator on the
`admin` guard, and guests), so `with-bagisto` offers two by name in `PEAK_LAB_LOGINS` (`name=Model\Class:key:guard`, entries separated by `;`): `customer`
(the first customer) and `admin` (row 1 of `admins`), the two logins the capture used. A request picks one with `X-Lab-Login: <name>`, or `none`; it can
never name a user model or a key of its own, and a name that is not on the list is a 400 (never the default login, which would measure another request than
the capture saw). A list that cannot be read is a 503. `poc/runtime/src/LabEntry/LoginChoice.php` holds the rule. `bin/targets` does not choose the login
of a route by hand: it takes the login the measurement's own inspection gives that route (the profile's `auth_gates`, the same code the capture ran) and
writes its name into the route's headers; a login the entry does not offer leaves the route unfilled.

**The Host of a request.** A request of the capture carries `Host: measure.invalid`, the host of `APP_URL` (`Run\Requester::BASE_URL`). A request through the lab's web
server would carry the web server's own name, and Bagisto checks after each administrator's response that `APP_URL` matches the address the request arrived on
(its system health check for the application URL, `Webkul\Admin\SystemHealth\Checks\ApplicationUrlCheck`). With the web server's name that check fails in the lab and
not in the capture, and the app then tries to record a notification: an insert into `notifications`, a table that grows with the count, which the entry's guard
refuses before it is sent (and latches). The lab's Host is therefore a setting of the lab and not a part of the app's work: `with-bagisto` sets
`PEAK_LAB_REQUEST_HOST` to the host of `APP_URL`, `bin/targets` writes it as the one header of the targets file, and `bin/entry-check` and the load scripts send
it with every request. The BookStack lab sets none, and its requests are what they were. The database does less in the lab once the Hosts agree (no insert, no
read of the channels' host names), which is the side the alignment moves the lab to. The cache of the capture and of the lab is an array cache, which is empty for
every request, so the health checks (eleven reads of `notifications`, a count of `failed_jobs`, a read of `products`) run after every administrator's response here,
where a real store runs them once in five minutes: both sides are alike, and an administrator's route weighs more in them than in production.
When the entry refuses an insert, the latch and the app's log say what kind of record it was for (` [type=...]`, a name such as a notification type; no bound value
but that name is written), and `bin/entry-check` keeps both in its record (`latch.txt`, `app-lab-log.txt`).

`poc/lab/bagisto/allowed-write-tables.txt` is the committed list of the Bagisto lab. It is empty: the eight selected routes send reads only
(`docs/research/lab-data/bagisto-route-list/list/allowed-tables.tsv` has no row), so the lab may write nothing. An empty list means no write at all and never
`views`; tests hold that at the entry, in `check-writes` and in `check-tables`. The route list in the form the ladder reads is `poc/lab/bagisto/route-list.json`,
made by `poc/lab/bagisto/make-route-list` from the committed selection and the capture's own record of who each route was logged in as (its `login` is
`customer`, `admin` or `guest`); nothing in it is chosen by hand, and it is not changed after it is committed with the prediction.

## What the lab cannot say

Cache behaviour of a real deployment, data that does not fit in the database's memory (the buffer pool is made large on
purpose), contention with other work, and write load. A request costs one more statement than in production: the entry
script asks the server which database it is on (the guard of safety condition 2). The view counter's writes are kept (each
is committed at once), so the rows of `views` change during a measurement; the N tables must not (guard (iii)).

**The generated data has no links between bodies, so the app's own rebuild of such a table is not run on it.** BookStack keeps its
`references` table (the links from one page or container to another) by a rebuild of its own from the text of the pages and containers
(`bookstack:regenerate-references`, the command behind the maintenance page). The generator writes every body as made-up text that links to
no other item. Running that rebuild on a lab database would therefore leave `references` with no row at every count, would change the data
away from what every record made so far holds, and would make the routes that read `references` stop depending on the count, which would make
an estimate of them easier than it is on an app with real links. So no lab database has the rebuild run on it, and the databases of the
capture, the prediction and the measurement are all in this one state (decisions.md D229, D230). It is a limit of the lab: a route whose cost
depends on the links an app really has between its items is measured here on rows that the generator made up, and the lab cannot say how it
behaves on rows the app itself would have written. The route that runs the rebuild (`POST /settings/maintenance/regenerate-references`) is
measured, and measured after every other route of its database, because it rewrites `references` and the other routes read it.

## The clean-up after a measurement

`bin/measure-ladder-chain` removes the lab's containers and its data volume by name once every scenario has ended and each
has its `ladder.json` (`poc/runtime/bin/sweep-volumes`). **The next measurement after that starts from `bin/build-db`.** To
measure again on the same databases, give the chain `PEAK_KEEP_VOLUMES=1`. A chain that fails, stops at the mark or is a
rehearsal (`--max-steps`) keeps them and says so.

`bin/measure-calibration` and a single `bin/measure-ladder` remove nothing when they end. Each notes that it used the
volume, and a later `sweep-volumes orphans` (at the start of the measuring scripts) removes it only once the lab's containers have
not run for 72 hours. The 72 hours are counted from the **last time a container of the lab ran**: the end of the last run; the last
`bin/up`, `bin/use-db` or `bin/down` (every start, stop, restart or recreation through the lab's `compose` helper notes the time, also
when `down` removes the containers); the last start or end of a container of the lab that is still there, whoever stopped it; or a
sweep that saw one running. A container removed with `docker rm`, outside the lab's scripts, leaves no time to read. Using the lab by
hand (a probe, `bin/entry-check`, `bin/analyze-db`) keeps the volume while its containers run and for 72 hours after they are
stopped that way. A run, a start or a stop within the 72 hours starts the count again. The volume also stays when the run was given
`PEAK_KEEP_VOLUMES=1` (a later calibration or ladder does not undo that) and while a chain is paused at the mark. A database that was
built and never measured has no note: it is listed as `needs-decision` until it is removed by hand, and the next sweep then
writes `gone` for it.
