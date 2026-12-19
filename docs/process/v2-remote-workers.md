# Remote workers: the far end (open mode)

A lead on one machine hands a job to another: a git bundle and a brief go over ssh; the far end runs the agent in a kept,
warm checkout; a bundle of the agent's commits and its report come back. Nothing merges, pushes or carries a code on the
far end: the result bundle is the lead's to take or leave. CONTRACT-remote-worker-1.md (design branch) is this slice's
specification; DESIGN-remote-workers.md the whole; CONTRACT-remote-worker-strict.md the later strict mode.

## The scripts

- `scripts/remote/remote-gate`: the far end of every remote action. Run in the node's own account over ordinary ssh:
  `ssh HOST ~/.vibeswitcher/remote/bin/remote-gate open --by WHO VERB ARGS…`. `WHO` is the asking node, project and
  task, `^[A-Za-z0-9._/-]{1,120}$`. `remote-gate verbs` prints the verb table.
- `scripts/remote/remote-job`: one job's run, started detached by `run`.
- `scripts/remote/push-gate HOST` (on the Mac): copies the two into `~/.vibeswitcher/remote/bin/` on HOST when HOST's
  `gate_version` differs (each written beside its place, then renamed), writes the agent's path into HOST's config once
  (found with HOST's login shell: ssh's PATH lacks `~/.local/bin`, where Claude Code's installer puts `claude`), and
  prints `push-gate: HOST: gate_version=V, copied|already there, agent=ready|missing`. `SSH=PROGRAM` names another ssh.

Both scripts run under Linux's bash and macOS's `/bin/bash` 3.2, so a Mac can receive jobs too. They need git, jq and
perl (macOS, for `setsid`) or setsid (Linux).

## The wire format

One call is one ssh command: `remote-gate open --by WHO VERB [JOB [WHAT]]`. Each word after `--by WHO` is one plain word
(`^[A-Za-z0-9._-]{1,64}$`); `JOB` is `^[a-z0-9][a-z0-9-]{0,63}$`. Data goes on stdin (`have`, `put`, `brief`) and comes
back on stdout. Exit 0: done, stdout the answer. Exit 2: refused, one line `remote-gate: refused: WHY` on stderr,
nothing on stdout, no job, cache or lane touched. Exit 1: the gate's own failure, `remote-gate: WHY` on stderr.

| Verb | Arguments | Stdin (cap) | Answer |
|---|---|---|---|
| `free` | none | none | key=value lines, each once: `cores`, `load1`, `load5`, `mem_avail_mb`, `disk_free_mb`, `jobs_running`, `jobs_cap`, `heavy_slots`, `agent` (`ready` when the agent answers `--version`, else `missing`), `system` (`linux`, `macos`), `interop` (`on`, `off`, `none`: WSL's Windows interop), `fence` (`n/a` in open mode), `gate_version` (12 hex: the two scripts' hash) |
| `have` | none | shas, one a line (2,000; 82,000 bytes) | those the repository cache holds as commits, sorted, one a line |
| `put` | `JOB` | a git bundle (2 GiB, or the config's `bundle_max_mb`) | `remote-gate: put JOB: HEAD`. One head; a whole bundle, or a thin one whose prerequisites the cache has (`have` says which); verified and fetched, with git's object checks, into `repos/ROOT.git` as `refs/jobs/JOB` |
| `brief` | `JOB` | JSON (64 KiB) | `remote-gate: brief JOB: taken (…)`. Exactly `slug`, `base`, `tip`, `budget_s` (1 to 604800), `model`, `effort` (`low`, `medium`, `high`, `xhigh`, `max`), `brief` (text); `tip` the bundle's head, `base` its ancestor |
| `run` | `JOB` | none | `remote-gate: run JOB: started (pid N)`; the job runs detached and waits as `queued` for a lane |
| `status` | `JOB` | none | `state=` (`queued`, `running`, `done`, `over_budget`, `stopped`, `failed`, `lost`), `started=`, `elapsed_s=`, `exit=`, `lane=` (`-` for none), then `log=` lines: the progress log's last 20, control characters dropped, 300 bytes each |
| `get` | `JOB bundle\|report\|log` | none | the result bundle (`work`, nothing at or before `base`); the report's JSON; the progress log's last 200 lines |
| `stop` | `JOB` | none | ends the job and every process it started: `remote-gate: stop JOB: stopped` (or `it had ended (STATE)`) |
| `list` | none | none | `JOB STATE AGE_S`, a line a job |
| `forget` | `JOB` | none | removes a job that isn't queued or running, and its ref; jobs older than 7 days go at the next call |

The report: the agent's `VSW_REPORT` JSON when it is at most 64 KiB, an object with a `status` of `done`, `blocked` or
`over_budget` and a string `summary`; else `{"status":"blocked","summary":"the worker wrote no report"}`.

## Adding a verb

One line in `remote-gate`'s `verb_table` (`name | arguments | stdin cap | modes`), one function `verb_<name>`, one test
in `Tests/VibeCoreTests/RemoteGateScriptTests.swift`. The table is the whole surface: a call whose verb or arguments
don't match a line is refused before any handler runs (`theVerbTableIsTheWholeSurface` checks the table, each line's
handler and the refusals).

## On the far machine

Everything is under `~/.vibeswitcher/remote/`:

- `bin/remote-gate`, `bin/remote-job`: push-gate's copies.
- `config`: key=value, each optional: `jobs_cap` (lanes, 1 to 64, default 2), `heavy_slots` (`VIBESWITCHER_HEAVY_SLOTS`
  for the agent, default 1), `nice` (default 5), `agent` (claude's absolute path; push-gate writes it), `bundle_max_mb`
  (default 2048).
- `repos/ROOT.git`: the repository cache, a bare repository per root commit.
- `jobs/JOB/`: a job's folder: `bundle`, `brief.json`, `brief.txt`, `brief.env`, `state`, `progress.log` (the agent's
  stream-json and remote-job's lines), `job.log`, `agent-report.json` (`VSW_REPORT`), `report.json`, `result.bundle`.
- `lanes/ROOT/N`: the kept checkouts, N from 1 to `jobs_cap`; `slots/N` says which job holds lane N.
- `log`: a line a call: time, WHO, verb, job, outcome. Never stdin.

A job: remote-job takes a free lane (waiting as `queued`, "waiting for a lane" in its log, while all are taken), checks
`tip` out there on `work` (`git checkout -f`, `git clean -ffdx -e .build`: the last job's files go, its `.build` stays,
so builds are warm), and runs

    claude -p --output-format stream-json --verbose --dangerously-skip-permissions --model M --effort E \
        --disallowedTools 'Bash(git push:*)'

with the brief on stdin, the account's own login, locale and PATH (its login shell's, claude's folder first), `VSW_REPORT` in the job's folder,
`VIBESWITCHER_HEAVY_SLOTS` from the config, under `nice`, in a process group of its own, ended at `budget_s`
(`over_budget`). At the end, on `stop` and at the budget, every process of the job ends: its process groups, and on
Linux whatever carries its marker (`VSW_JOB_MARK`) or is in its session. Then the result bundle and the report; the
state is `done` when the agent ended 0, else `failed`. A job whose process is gone with no end written is `lost`.

## What open mode exposes

Open mode trusts the machines (the user's word, 2026-12-05: their three machines are fully trusted). The lead's ssh key
reaches the node's own account with a shell: the gate is the interface the lead's side uses, not a boundary. The agent
runs with `--dangerously-skip-permissions` in the account, with its login, its files and its network; only
`git push` is denied to it, and the far end itself never merges or pushes. The gate's own checks still hold whatever
the mode: root refused, the verb table, the caps on stdin, the brief's shape, bundles verified with git's object checks,
every call logged. Strict mode (a restricted account, a forced command, a container per job, a network fence) serves
the same table and wire format later: CONTRACT-remote-worker-strict.md.
