# emo-crond — the plan

**Status:** M1–M5 complete. `emo check` clean, native build clean; tests
70/70 passing (`emo test`).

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
- `emo-crond explain <schedule>`: translate any schedule into a sentence and
  list its next runs.
- `emo-crond check <file>`: evaluate a jobs file, validate every job, print
  each job's next runs.
- `emo-crond run`: a foreground daemon (systemd owns the process) that loads
  the jobs file, forks a child per run, and logs structured records.
- Per-job `timeout`, `overlap`, `on_missed`, `cwd`, and `env`.
- Single binary, no runtime dependency: `emo build -t c` on Linux.
- Per-user mode first (`~/.config/emo-crond/jobs.emo`). System mode
  (`/etc/emo-crond/jobs.emo`, `/etc/cron.d`-style user field) follows once the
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
// ~/.config/emo-crond/jobs.emo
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
| `env_file` | String path | `""` | dotenv-style env file loaded before `env`; relative paths resolve from `cwd` |
| `user` | String | `""` | system-mode user; child drops privileges, cwd defaults to the user's home, and `HOME`/`USER`/`LOGNAME` fill in when the job's env lacks them |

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

- One foreground process (systemd `Type=simple`), no self-daemonizing. The
  clock and logger are interfaces (`Clock`, `Log`) so tests step time without
  waiting and capture records without touching stdout; `RealClock` wraps
  `time.now`/`time.mono` and `SlogLog` wraps a `slog.Logger`.
- The loop is a tick: reload, reap, check timeouts, fire due jobs, persist
  state, then wait at most 1 s on the control socket (`next_wait_ms` shrinks
  for a nearer due time); an arriving connection wakes the wait immediately.
  Wall clock decides "due"; the monotonic clock measures run duration and
  timeout grace so wall-clock jumps do not stall firing or timeouts.
- Each run forks a real child: `setpgid(0, 0)` → `dup2` stdout/stderr onto a
  per-run log file (`<state-dir>/logs/<job>-<now-ms>-<seq>.log`), stdin onto
  `/dev/null` → set cwd and env → `execv("/bin/sh", ["/bin/sh", "-c", run])`.
  The parent also calls `setpgid(pid, pid)` so the group exists immediately.
  This is the discipline `projects/emo-shell` and `examples/os_demo` already
  use.
- Reaping: `os.waitpid_nohang` on each tick (the stdlib has no SIGCHLD
  handler yet). A timeout sends SIGTERM to `-pid` (the whole process group)
  and SIGKILL after a 5 s grace; exit status, signal, duration, and log path
  are logged.
- Overlap: `skip` (the default) logs `skipped`; `allow` starts another
  concurrent run; `kill_previous` sends SIGTERM to the old group and starts
  the new run.
- `on_missed`: the next-due table (`<state-dir>/state.tsv`, `name<TAB>ms`)
  is written atomically (`file.write` + `os.rename`) when a job fires. On
  startup a persisted past due fires once for `run_once`, while `skip`
  recomputes the next time after now. `on boot` jobs fire once per start.
- Logs: `slog` (logfmt in the CLI) to stdout — journald picks it up — with
  each record carrying a `time` attribute (RFC 3339 UTC) and records for
  daemon start, started, finished/killed, skipped, killing previous, timeout,
  timeout kill, reload, reload failure, and job removal.
- Single instance: pidfile `<state-dir>/emo-crond.pid`; liveness is a
  `kill(pid, 0)` probe behind `Privs` (Linux and macOS alike), and a stale
  pidfile is removed at startup.
- Reload: the jobs file is re-read every 5 s; unchanged text is ignored, a
  parse failure is logged and the old jobs stay, and a valid change keeps
  unchanged jobs' state and running children while removed jobs' groups get
  SIGTERM.
- Jobs carrying `user` are validated at create and on reload: the daemon must
  run as root and the account must exist in `/etc/passwd`. In the child, after
  stdio is wired, `initgroups` + `setgid` + `setuid` run through `privs.emo`'s
  libc `foreign def` calls before the cwd/env/exec; the child's cwd defaults to
  the account's home, and `HOME`/`USER`/`LOGNAME` are filled in when absent.
  Non-root daemons refuse a jobs file that names a user.
- System mode: `emo-crond run --system` defaults the jobs file to
  `/etc/emo-crond/jobs.emo` and the state directory to `/var/lib/emo-crond`; it
  requires root. User mode keeps the explicit file plus `--state-dir` /
  `$XDG_STATE_HOME/emo-crond` / `$HOME/.local/state/emo-crond`.
- State directory: `--state-dir`, else `$XDG_STATE_HOME/emo-crond`, else
  `$HOME/.local/state/emo-crond`.
- Control plane: a Unix-domain socket at `<state-dir>/emo-crond.sock`, narrowed
  to its owner (`0600`) right after listen. One connection carries one command
  line and the answer (`ok`/`error` plus body); the daemon handles `status`,
  `reload`, `run-now <name>`, and `stop` between ticks, using the next
  scheduling deadline as the accept timeout so a request is answered at once.
  Startup unlinks a stale socket file; the pidfile stays the single-instance
  guard, and the CLI connects directly with no pidfile liveness probe. `stop`
  ends the loop and releases the pidfile. State-dir permissions are the
  authority boundary (root-only for system mode).
- SIGTERM currently uses the default disposition; a `sigaction` wrapper would
  add clean shutdown later.

### Toolchain gaps (C FFI, `foreign def`)

| need | why | status |
| --- | --- | --- |
| `localtime_r` / tzdata | cron schedules in local time and DST | done in pure Emo (`zone.emo` parses TZif directly) |
| `setuid`/`setgid`/`initgroups`/`chmod` | system mode running each job as its user; the owner-only control socket | done in `privs.emo` via `foreign def` (compiled targets) |
| `flock` | single-instance lock without pidfile races | open; pidfile + `kill(pid, 0)` probe works on Linux and macOS |
| `sigaction` | SIGHUP reload, clean SIGTERM shutdown | open, optional (periodic reload + default SIGTERM) |

The privilege drop lives behind the `Privs` interface in `privs.emo` so the
rest of the program remains `emo test`-able on the interpreter; timezone
needed no FFI. Missing pieces are candidates for upstream `os` additions
(`stat`, `flock`, signal handlers), but they do not block this project.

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
| `zone.emo` | TZif reader, `offset_at`, wall-clock-to-UTC mapping with gap/fold DST rules |
| `daemon.emo` | scheduler loop, reload, job state, control commands and socket wait, injectable `Clock` / `Log` |
| `control.emo` | Unix-domain control socket: server, one-command protocol, CLI client |
| `exec.emo` | fork, process group, cwd/env, `/bin/sh -c`, per-run log file |
| `store.emo` | directories, pidfile single-instance probe, atomic state table |
| `privs.emo` | account lookup (`/etc/passwd`), privilege drop, and socket mode (`getuid`/`initgroups`/`setgid`/`setuid`/`chmod` foreign defs) |
| `examples/jobs.emo`, `examples/package.emo`, `install-linux.sh`, `install-macos.sh`, `run-fg.sh`, `packaging/` | sample system jobs file (its nested manifest keeps the non-module jobs data out of the module walk), installers and helper scripts, systemd unit, Dockerfile |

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
- [x] **T1.5** — CLI: `emo-crond explain <schedule>` (phrase or cron or alias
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
- [x] **T2.3** — `emo-crond check <file>`: read with `file.read`, evaluate
  against the schema, print each job's schedule sentence and next runs.
- [x] **T2.4** — `emo-crond import [--system] <crontab>`: translate a user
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

- [x] **T3.1** — Scheduler tick loop and due computation; injectable `Clock`
  and `Log`; wall clock for due, monotonic clock for durations/timeouts.
- [x] **T3.2** — `exec.emo`: fork, process group, cwd/env, `/bin/sh -c`,
  per-run log file capture, stdin `/dev/null`; reaper; timeout SIGTERM/SIGKILL.
- [x] **T3.3** — Overlap policies (`skip` / `allow` / `kill_previous`) and
  `on_missed` state (`run_once` catch-up vs `skip`) over `state.tsv`.
- [x] **T3.4** — `slog` logging, pidfile, single-instance probe (Linux
  `/proc`), atomic state persistence.
- [x] **T3.5** — `emo-crond run [--state-dir DIR] <jobs-file>` foreground
  daemon; jobs-file reload every 5 s; jobs with `user` refused until M4.
- [x] **T3.6** — Tests (`test/daemon_test.emo`): real runs through a fake
  clock, boot jobs, timeout process groups, overlap skip / kill_previous,
  on_missed policies, reload, pidfile, user refusal. `emo test` 49/49.

### M4 — Linux integration

- [x] **T4.1** — Timezone and DST in pure Emo (`zone.emo`: TZif v1/v2
  parsing, `offset_at`, `next_utc`, gap skipped / fold runs once). The
  daemon resolves `jobs.timezone` at create/reload and stores next dues in
  UTC; `explain [--zone ZONE]` and `check` show the zone and local times.
  Tests: `test/zone_test.emo` builds a synthetic TZif fixture.
- [x] **T4.2** — System mode: `emo-crond run --system` defaults to
  `/etc/emo-crond/jobs.emo` and `/var/lib/emo-crond`; per-job `user` validated at
  load and dropped in the child (`privs.emo`: `/etc/passwd` lookup + libc
  `getuid`/`initgroups`/`setgid`/`setuid` via `foreign def`), home cwd and
  `HOME`/`USER`/`LOGNAME` defaults; an injected `Privs` keeps `emo test`
  runnable on the interpreter. Compiled binary verified for the non-root
  refusals; the root swap needs a Linux root host.
- [x] **T4.3** — Control plane and CLI (`status`, `reload`, `run-now`,
  `stop`) over a state-dir command channel (`<state-dir>/ctl/*.req`/`.resp`).
  Requests are processed on each tick, responses written atomically, startup
  clears stale requests, and `stop` ends the daemon loop and releases the
  pidfile.
  `--system` targets `/var/lib/emo-crond`. Tests cover status/run-now/reload/stop.
  Superseded by the Unix-domain socket control plane (T6.1).
- [x] **T4.4** — systemd unit (`packaging/systemd/emo-crond.service` with
  `StateDirectory=emo-crond`), installer (`install-linux.sh`), container image
  (`packaging/Dockerfile`), and a sample system jobs file
  (`examples/jobs.emo`, installed as `/etc/emo-crond/jobs.emo`);
  `--system` state directory is the persistent
  `/var/lib/emo-crond`.

### M5 — polish

- [x] **T5.1** — `README.md` + `README.zh-CN.md` (one-to-one): build and test,
  commands, jobs file and fields, the three schedule layers and semantics,
  daemon/state/logs/control, system mode, cron migration, known limits.
- [x] **T5.2** — Corpus and edge tests: realistic production crontab and
  Debian system crontab round-trips (including `${VAR}`, pipes, redirects,
  CRLF), a 675-combination cron matrix, phrase/ordinal matrices, config
  profile syntax/type/runtime error cases through `schema.load_source`, and
  `explain` stability cases.

### M6 — Unix-domain socket control plane

- [x] **T6.1** — Replace the state-dir request/response files with a
  Unix-domain socket (`<state-dir>/emo-crond.sock`, mode `0600`). The daemon
  waits on `accept` between ticks with the next scheduling deadline as the
  timeout, so control requests are answered immediately; the CLI connects
  directly and sends one command line per connection. Tests cover
  status/run-now/reload/stop over the socket, an idle accept timeout, and the
  unreachable-daemon path.

## 8. Open items

- The root privilege drop (T4.2) is exercised on the interpreter through the
  injected `Privs` and in the compiled binary only for the non-root refusal
  paths; it still needs a Linux root host smoke test.
- TZif POSIX-TZ footer rules (used after the last explicit transition, e.g.
  America/New_York after 2037 in a slim tzdata) are not parsed yet: past the
  last transition `zone.offset_at` keeps the last transition's offset. A
  future step should parse the footer or refresh transitions.
- Will upstream `os` gain `stat`/`flock`/signal handlers, or does emo-crond
  keep its own `sys_ffi.emo`? Nothing in M1–M3 depends on the answer.
- `any_of(...)` for the explicit OR day case is mentioned by the design but
  not needed for v1; it lands with the structured schedule surface in M2
  if users need it.
