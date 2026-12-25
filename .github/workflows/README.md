# Workflows

The `ci` job of `ci.yml` is the check that must pass before a merge. Two sections below say what it checks beyond the product's own tests.

## What the `ci` job checks about the tests

Several test tools print "no tests" or skip tests and still exit 0, and a change that deletes tests leaves a green check. So after `scripts/ci/test.sh` the `test` job runs `scripts/ci/check-test-count.sh`, which counts the tests from the tools' own result files:

- `scripts/ci/test.sh` writes JUnit XML into `test-results/` at the root of the repository: any number of `*.xml` files, in any depth. Create the directory first (`mkdir -p test-results`): bats and Node.js do not. Keep `test-results/` out of the repository: the check fails when git tracks any file under it.
- The count is the number of `<testcase>` elements that have no `<skipped>` child: a test that failed counts as executed, a skipped one does not. The count is never read from a number kept by hand.
- **One skipped test at the head fails the check** (on a pull request and on a push). The base commit is only counted, so a skip that is there does not block the change that removes it. A test counts as skipped when its `<testcase>` has a `<skipped>` child, when a suite's `skipped` or `disabled` attribute is not 0 although no test case under it says so, or when a suite that names a `.php` file holds no test case whose `class` is the suite's name (PHPUnit writes a class skipped in `setUpBeforeClass()` this way, and can nest the classes that run after it inside that suite; its `--fail-on-skipped` option exits 0 for it, measured with PHPUnit 11.5.57). Some tools write more than a skip as `<skipped>`, and these fail too: PHPUnit's incomplete tests, pytest's `xfail`, the `todo` tests of `node --test`. A test that cannot run in CI has to be left out of the run by the product's `test.sh` (which needs the code owner's review), not skipped inside it.
- It fails when `test-results/` is missing or holds no XML file, when a file is not JUnit XML or cannot be parsed (a DOCTYPE or an entity declaration is refused), and when fewer than one test was executed or one was skipped. It also fails when git tracks any file under `test-results/` (a committed result file would be counted without any test running), and when git cannot be asked (outside a repository, or without git).
- On a pull request it also fails when the head executed fewer tests than the base commit. The base count is made in the same run: the job checks the base commit out into a separate worktree, runs that commit's `scripts/ci/test.sh` there and counts what it wrote. Nothing a change edits can lower it, and no file of the repository holds a baseline to be edited. A change that removes tests on purpose is red until the tests it keeps or adds are at least as many.
- There is no base count (a notice is printed, and only the rules on the head apply: at least one test executed, none skipped) when the base commit has no `scripts/ci/test.sh`, or its run wrote no readable result. This is the first pull request of a product, where the base still holds the placeholder `test.sh`: the head must still execute at least one test, so **the first pull request carries at least one smoke test that really runs.**
- On a push to main there is no base: only the rules on the head apply.
- The cost: on a pull request the tests run twice (head, then base), so the `test` job takes about twice as long and its timeout is 40 minutes. `fetch-depth: 0` is needed so that the base commit is in the clone. The tests of the base commit run in a second checkout of the same repository, so `test.sh` must not depend on a file that is not tracked, and must work from any checkout (derive the repository root from the location of the script).
- The counts are only as honest as `scripts/ci/test.sh` and the XML it writes. The script is under `scripts/ci/`, which needs the code owner's review (see `CODEOWNERS`).

What the tools do when they run no test (measured with bats 1.13.0, pytest 9.0.2, Go 1.23.4, Node.js 24.15.0, Python 3.14.4 and PHPUnit 11.5.57):

| Tool | No test at all | Only skipped tests | JUnit XML |
| --- | --- | --- | --- |
| bats | `1..0`, exit 0 | exit 0 | `--report-formatter junit --output <dir>` (the directory must exist) |
| pytest | exit 5 | exit 0 | `--junitxml=<file>` |
| Python `unittest` | exit 5 (`NO TESTS RAN`) | exit 0 | none of its own |
| `go test` | no test file: `[no test files]`, exit 0; a test file with no `Test` function: `[no tests to run]`, exit 0 | exit 0 | none of its own (use a converter such as gotestsum) |
| `node --test` | exit 0 | exit 0 | `--test-reporter=junit --test-reporter-destination=<file>` (the directory must exist) |
| PHPUnit | an empty test directory: `No tests executed!`, exit 0; a test class with no test method: exit 1 | exit 0 | `--log-junit <file>` |

How a skip looks in the XML was read from real runs of bats, pytest, `node --test` and PHPUnit. For Go it depends on the converter (gotestsum, or a script of the product that reads `go test -json`); it was not measured with gotestsum, so the first product in Go checks that a `t.Skip` turns the check red.

## What the `ci` job checks about the contract's commands

A criterion of a contract with `verify: command` is proved by the output of a command pasted into the pull request. A pasted output can be wrong or made up, so `ci` runs the command again on the head commit and compares. Two jobs do it, and both are named in the `needs` of `ci`; neither is skipped (the `ci` job fails on a skipped job), a pull request with nothing to check passes them with a notice.

| Job | Permissions | What it does |
| --- | --- | --- |
| `contract` | `contents`, `issues` and `pull-requests`, all `read` | Runs `scripts/ci/contract-of-pr.sh`, taken from the **base** commit like the one of `verify` (a pull request cannot make it say "nothing to check"; the first pull request that adds it has none at the base, and a push has no base: both use the one in the checkout): finds the contract from the branch name `ctr-<N>-...` and the one `Closes #N` line of the description, and fails unless the contract issue is open, has the labels `contract` and `approved`, was approved last by the owner of the repository (a user, not a bot or an app), and was not edited after that approval. A contract whose yaml block has `standing_approval: <M>` (a lock-only dependency update) is not asked for its own approval: the standing contract #M (`standing_for: deps_only`) has to be open, without the label `escalated`, approved by the owner and edited only before that, with the same product and the same criteria, and every file of the pull request has to be a modified lock file (`composer.lock`, `go.mod`, `go.sum` or `package-lock.json`) that the scope of #M lists. It also says whether a standing approval is named (`standing`), for the `ci` job. A standing contract is never the contract of a pull request. It runs nothing it reads |
| `verify` | `contents: read` only, and no token | Checks out the head commit of the pull request, takes `scripts/ci/rerun-verify.sh` from the **base** commit (a pull request cannot weaken its own check; the pull request that first adds the script has none at the base, and uses its own with a notice), and runs it with `--check`. It reads what the `contract` job found: `true` is rerun, `false` passes with a notice, and anything else (an empty value included) fails |

A pull request is not about a contract when its branch does not start with `ctr-`. It passes with a notice only when its author is the owner of the repository or `dependabot[bot]`; any other author fails. A push to main has no pull request and passes with a notice.

What `rerun-verify.sh --check` requires:

- Each criterion with `verify: command` has either `run:` (the commands, as written) or `rerun: false` with a `rerun_reason:` (it cannot be run here, for example it reads the CI run itself or needs a network; nothing is run for it and the reviewer reads what was pasted). A criterion with both, with neither, or with `rerun: true` makes the contract unreadable, and the job fails.
- Each `run:` criterion has exactly one block in the description, made by the script and pasted as it is. Do not write or edit it by hand:

  ````markdown
  ```verify-output C1 head=<40 hex> base=<40 hex> exit=0
  <the output>
  ```
  ````

  `head=` is the head commit of the pull request and `base=` the merge base with the base branch. A block for another head, a missing block, a second block, a block of an unknown criterion or of a `rerun: false` criterion all fail.
- Make the blocks with `bash scripts/ci/rerun-verify.sh --emit --contract <file with the contract> --base-ref <commit of the base branch>` on the commit that will be the head, put them into the description, and only then push: the run reads the description as it is when it starts. Editing only the blocks of a description after the run does not run the check again.
- The command is run with `bash --noprofile --norc` at the root of the checkout, with standard input `/dev/null` and an empty environment that holds only `PATH`, a scratch `HOME` and `TMPDIR`, `LANG` and `LC_ALL` (`C.UTF-8`), `TZ=UTC`, `NO_COLOR=1`, `TERM=dumb`, `GIT_CONFIG_NOSYSTEM=1`, `BASE` and `HEAD`. `BASE` is the merge base of the base commit and the head, so `git diff "$BASE...$HEAD"` gives the same on every machine. The token and other secrets are not passed.
- The exit code must be equal, and the output (standard output and error together) must be equal **in full**, after the same normalization of both sides: UTF-8 with CR and CRLF made LF; terminal control sequences removed; the root of the checkout written `<ROOT>` and the scratch directory `<TMP>`; the criterion's `mask:` patterns applied to each line (what they match becomes `<MASK>`); trailing white space and trailing empty lines removed. The check does not pick the lines that matter, because whoever picks could leave a false line outside. Text that changes from run to run (a time, a duration) is hidden only by a `mask:` of the contract, which the owner approves with the contract. A pattern that matches the empty string, any text, or a whole word of letters (`\S+`, `[a-z]+`) is refused.
- A normalized output of more than 200 lines or 16 KiB fails: write the `run:` so that it prints the lines that matter. Each criterion has `timeout_minutes` (1 to 30, default 10) and the limits of all criteria together must not exceed 50 minutes; a run that exceeds its time fails.
- On a mismatch it prints the first line that differs, with both versions (200 characters each). Run the same script by hand to see the whole output.
- The contract and the description are handed from `contract` to `verify` as one output of at most about 100 KB; a longer pair fails in `contract` with that reason.
- `python3` with PyYAML must be on the runner: the script fails when it is not (the safe direction).
- The network is not closed on a runner. A command whose output depends on one (an advisory database, a registry that changes) is a `rerun: false` criterion. A criterion that cannot be rerun is not hidden: the AI review reads what was pasted for it.

The `verify` job does not stop a pull request from changing `.github/workflows/` or `scripts/ci/`: both need the code owner's approval (see `CODEOWNERS`), as for the other checks.

## What the `dependency-class` job says

The job answers one question for a dependency update: can it be merged without the owner? It writes the answer as one line of its log (`dependency-class: {...}`), which the judge of the factory reads. **The job is green also when the answer is `owner`**, so that the owner can still approve and merge; it is red only when the line cannot be written. A pull request that changes no dependency file gets `"applies": false`. It reads the repository only, and uses no token and no secret.

- **Everything it runs is from the base branch.** The step takes `scripts/ci` and `.github/dependency-class.json` of the first parent of the merge commit (`git archive`) and runs `dependency-class.sh` from that copy. Of the head commit only the text of the lock and version files is read, and nothing of a new version is installed or run. While the base branch has no `dependency-class.sh`, the line says `owner` (`no_script_at_base`); the pull request's copy is never used.
- **The answer is `auto` only when all of these hold.**
  1. `check-lock-only.sh`: only lock files and version text change, no package is added or removed, every raised package goes up by a patch or minor step and keeps its source, type and script marks (of a Composer package, every key outside those a new version is expected to change). A standing contract can call the same script in a criterion: `run: bash scripts/ci/check-lock-only.sh "$BASE" "$HEAD"`. If this does not hold, the next two are not run.
  2. `audit-dependencies.sh --base --report`: at least one advisory of the base commit is gone and none is added, and every raised package had a gone advisory or is one that such a package requires in the lock file of the head (for Go only the former, as `go.mod` and `go.sum` do not say who requires whom).
  3. `dependency-class/php.sh`, `go.sh` or `js.sh`: the raised packages are not part of what the product ships. What is shipped is declared in `.github/dependency-class.json` of the base branch; without it the answer is `owner` (`not_declared`).
- Anything that cannot be read, fails, or takes more than 30 minutes makes the answer `owner`, and so does a line longer than 32000 bytes or more than 100 packages (`too_large`). The reasons are in the line.
- What the called scripts print is copied to the log with `| ` before every line, so that a package build cannot write a second verdict line or a workflow command.
- **The `ci` job holds a standing approval to this answer**: a contract with `standing_approval` and a verdict other than `auto` turns `ci` red. To hand such an update to the owner, take the key out of the contract and have it approved the usual way.
- **When the job is first added**, a pull request that is already open may get a red `ci` until it has merged the base branch: its `contract` job runs the older script of its base commit, which does not say whether a standing approval is named.

## What the `security` jobs check about dependencies and images

| Job | Script | Fails when |
| --- | --- | --- |
| `dependencies` | `audit-dependencies.sh` | A manifest has no tracked lock file, belongs to an ecosystem without an audit, `composer audit` reports an advisory, `npm audit` one of severity high or critical, or `govulncheck` one whose vulnerable code is called. On a pull request: only an advisory that the change adds (see below). A Composer package that is abandoned, or that Composer flags by another dependency policy (malware for one), fails on a pull request too |
| `images` | `scan-images.sh` | Grype finds a vulnerability of severity Critical with a published fix that no `not_affected` statement covers (on a pull request: only one that the change adds, see below); a Dockerfile is not in `BUILDS` |

On a pull request, what the base commit already has is listed as not fixed and does not fail; the push to main and the daily run fail on it. An advisory that only a development package of the verification app has does not fail (`DEVELOPMENT_NOT_FAILING` of `audit-dependencies.sh`), and the manifests of the test data under `tests/` have no lock file and are not audited (`UNLOCKED_TEST_DATA`).
