# emo-crond — the plan

**Status:** M1 and M2 complete; next is M3 (daemon core). `emo check` clean,
native build clean; tests 40/40 passing (`emo test`).

**Source of truth for the design:** this file

emo-crond replaces the Linux `cron` daemon with a single native binary built
with Emo. It keeps cron's model — per-user job lists, a daemon that fires a
command at a calendar time — and replaces the crontab file format with one a
person can read at a glance.

## 1. Why

The crontab format is the part of cron people get wrong:

- five positional fields whose order (`minute hour day month weekday`) has to
  be memorised;
- a step/range list syntax (`*/5 3 * * 1-5`) that hides intent;
- an implicit rule nobody remembers: when both day-of-month and day-of-week are
  restricted, cron fires when **either** matches;
- no name, no description, no timeout, no overlap policy, no way to ask "when
  will this actually run?".

The schedule is the interface. Making the configuration readable is the first
problem this project solves; the daemon comes after it.

## 2. Scope

### v1 goals

- A readable jobs file (section 3): natural phrases, named structured fields,
  and a cron-compatible escape hatch.
- `emocrond explain <schedule>`: translate any schedule into a sentence and
  list its next runs.
- `emocrond check <file>`: evaluate a jobs file, validate every job, print
  each job's next runs.
- `emocrond run`: a foreground daemon (systemd owns the process) that loads
  the jobs file, forks a child per run, and logs structured records.
- Per-job `timeout`, `overlap`, `on_missed`, `cwd`, and `env`.
- Single binary, no runtime dependency: `emo build -t c` on Linux.
- Per-user mode first (`~/.config/emocrond/jobs.emo`). System mode
  (`/etc/emocrond/jobs.emo`, `/etc/cron.d`-style user field) follows once the
  timezone and privilege pieces land (M4).

### Non-goals for v1

- Windows, macOS, or non-Linux targets.
- Distributed scheduling or a web UI.
- Sub-minute resolution (phrases and cron expressions work in whole minutes).
- Running arbitrary Emo code inside a config file: the jobs file is data,
  even though its surface is Emo call syntax.
- Mail delivery: failures are visible through logs, `status`, and `explain`.
  `MAILTO` compatibility is a later layer.

## 3. Configuration

### 3.1 The jobs file

A jobs file names a timezone once and holds a list of jobs:

```emo
// ~/.config/emocrond/jobs.emo
jobs(
  timezone: "Asia/Shanghai",
  entries: [
    job(
      name: "database-backup",
      description: "nightly dump",
      schedule: "every weekday at 02:30",
      run: "pg_dump mydb | gzip > /backup/db.gz",
      timeout: "30m",
      overlap: skip,
      on_missed: run_once
    ),
    job(
      name: "tmp-cleanup",
      schedule: "every 5 minutes",
      run: "find /tmp -mtime +7 -delete"
    ),
    job(
      name: "monthly-billing",
      schedule: "on the 1st of every month at 04:00",
      run: "./billing-report"
    )
  ]
)
```

The jobs file is evaluated by the standard library's `config` package — the
portable restricted profile (pure Emo, every hosted target): hermetic,
step-budgeted, side-effect free, with line/column diagnostics. The schema is
ordinary Emo code in `schema.emo`: one `config.Ctor` class each for `jobs`,
`job`, `cron`, and `schedule`, bound into a `config.Env` with the symbols the
profile allows (`skip`, `run_once`, weekdays). `cli.emo` reads the file with
`file.read` and hands the text to `config.eval_source`; the profile itself
opens no file and reads no environment. The compiler's internal restricted
runner (`src/emo_pkg`) stays the toolchain's own for manifests and macros —
the `config` package brings the same profile contract to running programs.

### 3.2 Schedule: three layers

**1. Natural phrases (the common case).** The grammar is finite and strict;
an unknown word is a load-time error naming the token.

| phrase | meaning |
| --- | --- |
| `every minute` | every minute at second 0 |
| `every 5 minutes` | every 5 minutes, clock-aligned (:00, :05, …) |
| `every hour` | every hour at :00 |
| `every hour at :15` | every hour at :15 |
| `every 2 hours` | every 2 hours on the hour (00:00, 02:00, …) |
| `every day at 02:30` | daily at 02:30 |
| `every weekday at 09:00` | Monday–Friday at 09:00 |
| `every weekend at 10:00` | Saturday and Sunday at 10:00 |
| `every Monday at 08:00` | one weekday |
| `every Monday and Friday at 08:00` | a weekday list |
| `every Monday to Friday at 08:00` | a weekday range (no wrap-around) |
| `on the 1st of every month at 04:00` | day-of-month, ordinal form |
| `on days 1,15 of every month at 04:00` | day-of-month, list form |
| `every year on Jan 1 at 00:00` | month and day |
| `on boot` | once when the daemon starts |

Times are `HH:MM` (1–2 digit hour, 2 digit minute), `midnight`, or `noon`.
A phrase may take several times: `every weekday at 09:00 and 18:00`.

**2. Named structured fields (the complex case).**

```emo
schedule: schedule(
  weekdays: [monday, friday],
  hours: [9, 17],
  minutes: [0, 30],
)
```

Within one dimension the list is OR; across dimensions the rule is AND.
The day dimension is exactly one of `days` (day-of-month), `weekdays`, or
nothing — a structured schedule may not set both, so cron's OR trap cannot
be written. The rare "1st of the month or every Monday" needs `any_of(...)`
explicitly.

**3. `cron("...")` compatibility.** Five-field crontab strings and the
`@reboot`/`@yearly`/`@annually`/`@monthly`/`@weekly`/`@daily`/`@midnight`/
`@hourly` aliases parse with standard cron semantics (including the
day-of-month OR day-of-week rule when both are restricted). `explain` renders
the result as a phrase and names the OR rule when it applies.

### 3.3 Semantics (the rules stated once)

- `every N minutes` / `every N hours` align to the clock (multiples of N),
  not to daemon start time. `N` in 1–59 (minutes) and 1–23 (hours).
- `next_after(now)` is strictly after `now`: a job that fired at 02:30 asks
  for the next 02:30, not the same instant again.
- A schedule with a day/month combination that can never occur (Feb 30)
  yields an error from `next_after` after a bounded 10-year search (3660
  days). Every satisfiable month/day pair, including Feb 29, occurs within
  that window.
- DOM/DOW: month filter is always AND; when both days and weekdays are
  restricted the day matches if either matches (cron's rule, reachable only
  from `cron("...")`); otherwise the restricted one must match.
- Schedule matching is timezone-agnostic: it operates on local wall-clock
  fields. The M1 clock is `time.Time` (UTC), which is the same arithmetic;
  the daemon maps its configured timezone onto those fields in M4.
- DST (M4): a skipped wall-clock time does not run; a folded time runs once.
  Documented in `explain` output when a zone is attached.
- ASCII/English names only (`monday`/`mon`, `jan`/`january`), no locale.

### 3.4 Job options

| field | type | default | meaning |
| --- | --- | --- | --- |
| `name` | String | required, unique | identity in logs, state, `run-now` |
| `description` | String | `""` | free text for people |
| `schedule` | phrase / `schedule(...)` / `cron("...")` | required | when to run |
| `run` | String | required | command passed to `/bin/sh -c` |
| `timeout` | duration String (`30s`, `5m`, `2h`) | none | kill the process group when exceeded |
| `overlap` | `skip` / `allow` / `kill_previous` | `skip` | what a trigger does while the last run is alive |
| `on_missed` | `skip` / `run_once` | `skip` | what happens to runs missed while the daemon was down |
| `cwd` | String | user's home | working directory of the child |
| `env` | map of String → String | none | extra environment for the child |
| `user` | String | `""` | system-mode user (M4 privilege drop; imported crontabs preserve it) |

`overlap: skip` as the default is deliberate: cron lets runs pile up silently,
which is a common incident; skipping is the safe default and `allow` is one
word away.

## 4. Schedule model

The core value (module `schedule`, class `Schedule`) is:

- `times`: sorted unique `(hour, minute)` pairs for one day;
- `days`: allowed days of month (empty = any);
- `months`: allowed months (empty = any);
- `weekdays`: allowed weekdays, 0 = Sunday … 6 = Saturday (empty = any);
- `boot`: true for `on boot` / `@reboot`.

`next_after(now)` walks days from `now`'s epoch day forward, checks the
month/day/weekday filters, then walks that day's sorted times for the first
candidate strictly after `now`. At most 3660 days are scanned.

Keeping times as explicit pairs (not separate hour × minute sets) lets
`at 09:00 and 18:30` mean exactly those two instants; cross-product schedules
just have every pair in the set. The uniform cross-product case is detected
when rendering explanations.

## 5. Daemon architecture (M3+)

- One foreground process (systemd `Type=simple`), no self-daemonizing.
- The scheduler is an Emo process loop: compute the nearest deadline over all
  jobs with `next_after`, sleep until it (`time.sleep`), fire due jobs, repeat.
  `time.mono()` backs elapsed time so wall-clock jumps do not stall firing.
- Each run forks a real child: `setpgid(0, 0)` → reset signals → set cwd and
  env → `dup2` stdout/stderr to a pipe → `execvp("/bin/sh", ["-c", run])`.
  This is the discipline `projects/emo-shell` and `examples/os_demo` already
  use.
- Reaping: `time.tick(1)` + `os.waitpid_nohang` polling (the stdlib has no
  SIGCHLD handler yet). Timeout kills `-pid` (the whole process group) with
  SIGTERM, then SIGKILL after a grace period.
- Logs: `slog` (JSON or logfmt) to stdout (journald picks it up) and/or a log
  file. Each run records job, start, end, exit status, duration, output tail.
- State: pidfile and per-job last-run state under `/run/emocrond/` and
  `~/.local/state/emocrond/`, written atomically (`file.write` + `os.rename`).
- Single instance: pidfile plus `os.kill(pid, 0)` liveness probe.
- Control plane (M4): Unix-domain socket via `net`; commands `reload`,
  `status`, `run-now <name>`, `stop`. Reload can also be a periodic re-read
  of the jobs file.
- The daemon itself does not read the deprecated `emocrond` dirs until M4.

### Toolchain gaps (C FFI, `foreign def`)

| need | why | M |
| --- | --- | --- |
| `localtime_r` / tzdata | `time` is UTC-only; cron schedules in local time and DST | M4 |
| `flock` | single-instance lock without pidfile races | M4 |
| `sigaction` | SIGHUP reload, clean SIGTERM shutdown (optional if control socket + default kill is enough) | M4 |
| `setuid`/`setgid`/`initgroups` | system mode running each job as its user | M4 |

These stay behind `foreign def` in one module (`sys_ffi.emo`) so the rest of
the program remains portable and `emo test`-able on the interpreter. Missing
pieces are candidates for upstream `os` additions (`stat`, `flock`, signal
handlers), but they do not block this project.

## 6. Module layout

| file | responsibility |
| --- | --- |
| `main.emo` | entry: `os._exit(cli.main_entry())` |
| `cli.emo` | subcommands, argv handling, output formatting |
| `util.emo` | pure text and Int64 helpers (words, join, pad2, sort_unique) |
| `schedule.emo` | `Schedule`, `ScheduleBuilder`, `next_after`, `next_runs` |
| `phrase.emo` | natural-phrase parser |
| `cron_expr.emo` | five-field cron parser and `@` aliases |
| `explain.emo` | canonical human-readable rendering of a `Schedule` |
| `crontab.emo` | classic crontab parser and jobs-file renderer (user and `--system` formats) |
| `job.emo` | typed `Job` / `Jobs` model, host `Value` wrappers, duration parsing |
| `schema.emo` | the jobs-file schema: `config.Ctor` classes for `jobs`, `job`, `cron`, `schedule`, the `Env`, and `load_source` |
| `daemon.emo` | (M3) scheduler loop, reload, job state |
| `exec.emo` | (M3) fork/exec, process groups, timeout, capture |
| `store.emo` | (M3) pidfile, state persistence |
| `ctl.emo` | (M4) Unix-socket control plane |
| `sys_ffi.emo` | (M4) `foreign def` wrappers for the gaps above |

`test/*.emo` holds `emo test` cases for the pure modules.

## 7. Milestones

### M1 — schedule core (pure Emo, no daemon)

- [x] **T1.1** — `schedule.emo`: `Schedule` value, cron-compatible day
  matching, `next_after`, `next_runs`, constructors for the phrase shapes,
  and the named `ScheduleBuilder` with validation.
- [x] **T1.2** — `phrase.emo`: the full phrase grammar of section 3.2, strict
  errors naming the offending token.
- [x] **T1.3** — `cron_expr.emo`: five-field parser (lists, ranges, steps,
  names, 7 = Sunday) and the `@` aliases.
- [x] **T1.4** — `explain.emo`: canonical sentence for a schedule, including
  interval phrasings (“every 5 minutes during the 03:00 hour”) and the
  cron OR note.
- [x] **T1.5** — CLI: `emocrond explain <schedule>` (phrase or cron or alias
  auto-detected), printing the sentence and the next 5 runs; `version` and
  help. Package manifest, lock, `.gitignore`.
- [x] **T1.6** — Tests for schedule, phrase, cron, and explain
  (`test/schedule_test.emo`, `test/phrase_test.emo`, `test/cron_expr_test.emo`,
  `test/explain_test.emo`): `emo test` 30/30 passing.

### M2 — jobs file and `check`

- [x] **T2.1** — `job.emo`: `Job` / `Jobs` model, options (`timeout`
  duration parsing, `overlap` / `on_missed` enums, `cwd`, `env`), host
  `Value` wrappers for the config profile.
- [x] **T2.2** — `schema.emo`: `config.Ctor` classes for `jobs`, `job`,
  `cron`, and `schedule` over the stdlib `config` package's profile; the
  `Env` symbols (`skip`, `allow`, `kill_previous`, `run_once`, weekdays);
  unique job names; line/column errors from the evaluator.
- [x] **T2.3** — `emocrond check <file>`: read with `file.read`, evaluate
  against the schema, print each job's schedule sentence and next runs.
- [x] **T2.4** — `emocrond import [--system] <crontab>`: translate a user
  crontab (or a system crontab with the user field) into a jobs file on
  stdout, keeping each original line as a comment, carrying env assignments
  into the following jobs, emitting `overlap: allow` to preserve cron's
  behavior, mapping `@` aliases to phrases, and keeping literal `${` in
  commands intact by splitting the string expression. Rendered jobs parse
  back through `schema.load_source`.
- [x] **T2.5** — Tests for the schema, option validation, errors, and the
  importer (`test/schema_test.emo`, `test/crontab_test.emo`): `emo test`
  40/40 passing.

### M3 — daemon core

- [ ] **T3.1** — Scheduler loop and due computation; injectable clock for
  tests.
- [ ] **T3.2** — `exec.emo`: fork, process group, cwd/env, shell exec, pipe
  capture; reaper; timeout kill.
- [ ] **T3.3** — Overlap policies and `on_missed` state.
- [ ] **T3.4** — `slog` logging, pidfile, single-instance probe, atomic state.
- [ ] **T3.5** — `emocrond run <file>` foreground daemon; reload on change.
- [ ] **T3.6** — Tests: a real job run through the daemon in a temp dir,
  timeout, overlap skip, logging.

### M4 — Linux integration

- [ ] **T4.1** — Timezone and DST via `sys_ffi.emo` (`localtime_r`/tzdata);
  `explain` displays the zone.
- [ ] **T4.2** — System mode: `/etc/emocrond/jobs.emo`, per-job `user`,
  privilege drop (`setuid`/`setgid`/`initgroups`).
- [ ] **T4.3** — Control socket and CLI (`status`, `reload`, `run-now`,
  `stop`).
- [ ] **T4.4** — systemd unit, install script, container image.

### M5 — polish

- [ ] **T5.1** — `README.md` + `README.zh-CN.md` (decided design only),
  worked examples.
- [ ] **T5.2** — `emocrond explain` on the real crontab corpus; fuzz/edge
  cases for parsers.

## 8. Open items

- Will upstream `os` gain `stat`/`flock`/signal handlers, or does emo-crond
  keep its own `sys_ffi.emo`? Nothing in M1–M3 depends on the answer.
- `any_of(...)` for the explicit OR day case is mentioned by the design but
  not needed for v1; it lands with the structured schedule surface in M2
  if users need it.
