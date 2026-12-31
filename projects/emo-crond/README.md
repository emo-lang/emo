# emo-crond

emo-crond is a cron replacement for Linux (and for macOS in user mode),
written in Emo and compiled to a single native binary. It keeps cron's model —
a foreground daemon, a job list, per-job users — and replaces the crontab
format with a readable configuration that is evaluated in a hermetic,
step-budgeted profile.

## Build and test

```console
cd projects/emo-crond
emo build -t c main.emo -o emo-crond
emo test
```

The build needs the Emo toolchain and a C compiler. The binary has no runtime
dependency beyond libc.

## Quick tour

```console
# Explain a schedule and list its next runs (UTC by default)
./emo-crond explain "every weekday at 02:30"
./emo-crond explain --zone Asia/Shanghai "every weekday at 02:30"

# Validate a jobs file and show each job's schedule and next runs
./emo-crond check examples/jobs.emo

# Convert an existing crontab (or a system crontab with a user column)
./emo-crond import /var/spool/cron/crontabs/alice > jobs.emo
./emo-crond import --system /etc/crontab > jobs.emo

# Run the daemon in the foreground
./run-fg.sh                              # ~/.config/emo-crond/jobs.emo
./emo-crond run --state-dir /tmp/emo-crond-state jobs.emo
./emo-crond run --system                 # /etc/emo-crond/jobs.emo, /var/lib/emo-crond

# Control a running daemon
./emo-crond status   --state-dir /tmp/emo-crond-state
./emo-crond run-now  --state-dir /tmp/emo-crond-state database-backup
./emo-crond reload   --state-dir /tmp/emo-crond-state
./emo-crond stop     --state-dir /tmp/emo-crond-state

# Read the latest captured output of a job (or of every job)
./emo-crond logs     --state-dir /tmp/emo-crond-state database-backup
./emo-crond logs     --state-dir /tmp/emo-crond-state
```

`status`, `reload`, `run-now`, `stop`, and `logs` also accept `--system`, which
targets the system state directory `/var/lib/emo-crond`.

## The jobs file

A jobs file is a config-profile expression evaluated by the standard library's
`config` package: no hidden I/O, no side effects, and a step budget bounds the
work. It is one `jobs(...)` expression, optionally preceded by `const`
bindings. Syntax notes:

- `//` comments; no trailing commas in calls, arrays, or maps.
- Named arguments are keyed by name and may appear in any order.
- Strings support escapes (`\n`, `\t`, `\\`, `\"`) and `${expr}`
  interpolation. To put a literal `${VAR}` in a shell command, either write
  `$VAR` (the shell expands it) or concatenate `"$" + "{VAR}"`; the crontab
  importer does the latter for you.
- The profile is total: literals, arrays, string-keyed maps, `const` bindings,
  operators, method calls on strings/arrays/maps, and constructor calls; it has
  no loops, functions, imports, or host doors.

```emo
// /etc/emo-crond/jobs.emo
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
    )
  ]
)
```

### Job fields

| field | type | default | meaning |
| --- | --- | --- | --- |
| `name` | String | required, unique | identity in logs, state, and `run-now`; letters, digits, `.`, `_`, `-` |
| `description` | String | `""` | free text for people |
| `schedule` | phrase String, `cron("...")`, or `schedule(...)` | required | when to run |
| `run` | String | required | command passed to `/bin/sh -c` |
| `timeout` | String (`30s`, `5m`, `2h`) | none | kills the process group when exceeded (SIGTERM, then SIGKILL after 5s) |
| `overlap` | `skip` / `allow` / `kill_previous` | `skip` | what a trigger does while a previous run is alive |
| `on_missed` | `skip` / `run_once` | `skip` | catch-up policy after the daemon was down |
| `cwd` | String | daemon cwd; user's home when `user` is set | working directory of the child |
| `env` | map of String to String | none | extra environment for the child |
| `env_file` | String path | `""` | dotenv-style env file loaded for the child before `env`; relative paths resolve against `cwd` |
| `user` | String | `""` | system-mode user; the child drops privileges to this account |

`run` is always executed through `/bin/sh`, so pipes, redirection, and shell
syntax work as in a crontab. `timeout` runs the whole process group; `overlap:
skip` is the default because silently piling up runs is a common cron incident.
`env_file` reads `KEY=VALUE` lines with `#` comments, optional `export`, and
quoted values; variables loaded from it are set before `env`, so explicit
`env` entries win on a duplicate key. A missing or malformed file fails the job
start with a logged error instead of running with a partial environment.

## Schedules

Three layers, all producing the same `Schedule` value.

**1. Natural phrases** (case-insensitive, whitespace-normalized):

| phrase | meaning |
| --- | --- |
| `every minute` | every minute at second 0 |
| `every 5 minutes` | every 5 minutes, clock-aligned (:00, :05, …) |
| `every hour` / `every hour at :15` | hourly, at :00 or at :15 |
| `every 2 hours` | every 2 hours on the hour |
| `every day at 02:30` | daily |
| `every weekday at 09:00` | Monday–Friday |
| `every weekend at 10:00` | Saturday and Sunday |
| `every Monday at 08:00` | one weekday |
| `every Monday and Friday at 08:00` | a weekday list |
| `every Monday to Friday at 08:00` | a weekday range (no wrap-around) |
| `on the 1st of every month at 04:00` | day-of-month, ordinal form |
| `on days 1,15 of every month at 04:00` | day-of-month list |
| `every year on Jan 1 at 00:00` | month and day |
| `on boot` | once when the daemon starts |

Times are `HH:MM`, `midnight`, or `noon`; several times may be joined with
`and` (`every weekday at 09:00 and 18:00`). Weekday and month names accept the
three-letter and full English spellings.

**2. Named structured fields:**

```emo
schedule: schedule(
  weekdays: [monday, friday],
  hours: [9, 17],
  minutes: [0, 30]
)
```

Within a dimension the list is OR; across dimensions the rules are AND. The
day dimension is exactly one of `days` or `weekdays`, never both.

**3. `cron("...")` compatibility:** standard five-field crontab expressions
and the `@reboot`, `@yearly`/`@annually`, `@monthly`, `@weekly`, `@daily`/
`@midnight`, and `@hourly` aliases. This layer keeps cron's rule that
day-of-month and day-of-week are OR'd when both are restricted; the phrase and
structured layers cannot express that ambiguity.

Semantics:

- `every N minutes` and `every N hours` align to the clock, not to daemon
  start time.
- `next_after(now)` is strictly after `now`.
- `explain` translates any schedule into a sentence — `every weekday, every 5
  minutes during the 03:00 hour` — and marks cron's day OR when it applies.
- Schedules are evaluated in the `jobs(...)` timezone. A spring-forward gap
  does not run; a fall-back fold runs once (the earlier UTC instant).

## The daemon

`emo-crond run` is a foreground process for systemd, containers, or a terminal.
Each tick reaps finished children, enforces timeouts, fires due jobs, and saves
state. Between ticks the daemon waits on its control socket with the next
scheduling deadline as the timeout, so a control request is answered
immediately. Logs are `slog` logfmt lines on stdout (journald collects them),
each carrying a `time=` RFC 3339 UTC timestamp, plus one log file per run under
`<state-dir>/logs/`. `emo-crond logs <name>` prints the latest run's capture
for one job; without a name it prints the latest capture of every job that has
run, one `== <name> <run-time> ==` section each. The run time is the UTC ISO
timestamp of that run's start, to the millisecond. It reads the log directory
directly, so it works whether or not the daemon is running.

The state directory holds:

- `emo-crond.pid` — single-instance pidfile;
- `state.tsv` — next-due times for `on_missed` catch-up across restarts;
- `emo-crond.sock` — Unix-domain control socket for `status`, `reload`,
  `run-now`, and `stop`;
- `logs/` — per-run stdout/stderr captures (`<job>-<start-ms>-<seq>.log`).

The control plane is a Unix-domain socket at `<state-dir>/emo-crond.sock`,
created owner-only (`0600`); the state directory's permissions are the
authority boundary (root-only in system mode). A control command opens one
connection, sends a single command line, reads the `ok`/`error` reply, and
disconnects. `stop` ends the daemon gracefully and releases the pidfile. The
jobs file is also re-read every five seconds and applied when its content
changes; a parse or validation error keeps the previous jobs and is logged.

## System mode

```console
sudo ./emo-crond run --system
```

`--system` defaults to `/etc/emo-crond/jobs.emo` and `/var/lib/emo-crond` and
requires root. Jobs carrying `user` are validated against `/etc/passwd` at
load; the child drops privileges with `initgroups` + `setgid` + `setuid`
before changing directory and executing. A user job's cwd defaults to that
account's home, and `HOME`/`USER`/`LOGNAME` are supplied unless the job's `env`
or `env_file` sets them. Non-root daemons refuse a jobs file that names a user.

`install-linux.sh` installs a built binary, the sample jobs file, and the systemd
unit (`packaging/systemd/emo-crond.service`). `packaging/Dockerfile` builds a
container image with the timezone database and the sample file.

## macOS (user mode)

macOS is outside the supported system-mode target: `--system` and
`install-linux.sh` do not apply, and jobs cannot name a `user` because accounts
live outside `/etc/passwd`. User mode still works with the same binary.
`install-macos.sh` installs the binary to `~/.local/bin`, creates a default
`~/.config/emo-crond/jobs.emo` (timezone from `/etc/localtime`, no `user`
fields), and loads a `LaunchAgent` (`com.emo-lang.emo-crond`) that runs the
daemon at login:

```console
./install-macos.sh
emo-crond check ~/.config/emo-crond/jobs.emo
emo-crond status
```

Stale pidfiles are cleared at startup with a `kill(pid, 0)` liveness probe, so
macOS needs no `/proc`.

## Migrating from cron

`emo-crond import` translates a crontab to a jobs file, keeping every original
line as a comment. Environment lines are applied to subsequent jobs as `env`
maps; `@` aliases become readable phrases; five-field expressions stay as
`cron("...")`; `overlap: allow` is emitted to preserve cron's behavior; the
timezone starts as `UTC` and can be edited.

Known limits:

- TZif explicit transitions are used; a POSIX-TZ footer rule past the last
  explicit transition (for example New York after 2037 in a slim tzdata) is
  not evaluated yet.
- `SIGTERM` uses the default disposition; use `emo-crond stop` for a graceful
  shutdown so the pidfile is released.
- The control socket lives at `<state-dir>/emo-crond.sock`; Unix-domain socket
  paths are short (about 104 bytes), so a very deep `--state-dir` is refused at
  startup.
- Cron's `%` newline/escape convention is not interpreted by the importer;
  commands carry `%` literally.
- Mail delivery (`MAILTO`) and sub-minute schedules are out of scope; per-run
  logs and `status` replace mail.

See [`PLAN.md`](PLAN.md) for the design record and milestone history.
