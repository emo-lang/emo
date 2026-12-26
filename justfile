# The emo toolchain's build automation.
#
# The emo CLI itself is OCaml — dune is the one step that needs an
# OCaml toolchain, and everything downstream of it does not: the built
# binary carries the standard library inside it and its default build
# path is the c target, so an installed emo needs only the system cc.

default:
    @just --list

# Build the two executables in the release profile — `emo`, the CLI
# every other recipe installs or packages, and `emo-lsp`, the language
# server the editor integrations drive.
#
# build: compile the release binaries
build:
    dune build --profile release src/emo_cli/emo.exe bin/emo_lsp_bin.exe

# Install both release binaries into PREFIX (default ~/.local/bin) as
# symlinks to this tree's build output — the dev install: every `dune
# build` here refreshes the installed `emo` and `emo-lsp` immediately,
# no reinstall. The links ride the tree — moving or removing this
# checkout (or `dune clean`) breaks the pair until the next build here.
# The `emo` binary itself is still the standalone c-target build, where
# `emo build` afterwards needs only the system cc. Verify with
# `emo doctor`.
#
# install: install the release binaries as symlinks (PREFIX, default ~/.local/bin)

install PREFIX="$HOME/.local/bin": build && stage
    mkdir -p {{PREFIX}}
    ln -sfn "{{justfile_directory()}}/_build/default/src/emo_cli/emo.exe" "{{PREFIX}}/emo"
    ln -sfn "{{justfile_directory()}}/_build/default/bin/emo_lsp_bin.exe" "{{PREFIX}}/emo-lsp"
    @echo "linked {{PREFIX}}/emo -> _build/default/src/emo_cli/emo.exe and {{PREFIX}}/emo-lsp -> _build/default/bin/emo_lsp_bin.exe — verify with: emo doctor"

path := "$HOME/.local/emo-registry"
stage:
    # Sync emo registry
    bash scripts/stage-registry.sh {{path}}
    @echo "emo registry synced at: {{path}}"

# Build and install through the opam switch instead — the source
# install, which also brings the ocaml compilation target.
#
# install-dev: source install through the opam switch
install-dev:
    dune build
    dune install --bindir=$HOME/.local/bin emo

# Remove the dev install (the install-dev route is uninstalled
# through opam).
#
# uninstall: remove the installed emo and emo-lsp links
uninstall PREFIX="$HOME/.local/bin":
    rm -f {{PREFIX}}/emo {{PREFIX}}/emo-lsp

# Assemble the distributable release archive for this platform into
# dist/ — one platform, for quick checks; the release itself builds
# all three through devtools/build-release.sh.
#
# package: build the distributable archive into dist/
package:
    #!/bin/sh
    set -e
    case "$(uname -s)" in
    Darwin) os=macos ;;
    Linux) os=linux ;;
    *) echo "unsupported platform: $(uname -s)" >&2; exit 65 ;;
    esac
    dune build --profile release src/emo_cli/emo.exe
    devtools/package-release.sh _build/default/src/emo_cli/emo.exe \
      "$(cat VERSION)" "$os" "$(uname -m)" dist

# Create (or bring up) the local Linux builder VM — the one-time setup
# behind `just release`'s Linux builds. arm64 runs natively under
# Virtualization.framework; amd64 under QEMU emulation and needs Lima's
# additional guest agents (brew install lima-additional-guestagents).
# The VM is reused by every release: rerunning starts it and reruns
# devtools/provision-linux-builder.sh; `limactl delete` is only needed
# after devtools/release-builder.yaml itself changes.
#
# release-image: create or provision a Linux builder VM (ARCH, arm64 or amd64)
release-image ARCH:
    #!/bin/sh
    set -e
    command -v limactl >/dev/null 2>&1 || {
      echo "release-image: Lima is not installed — brew install lima" >&2
      exit 64
    }
    case "{{ARCH}}" in
    arm64)
      limaarch=aarch64
      vmtype=vz
      ;;
    amd64)
      limaarch=x86_64
      vmtype=qemu
      ;;
    *)
      echo "release-image: ARCH must be arm64 or amd64" >&2
      exit 64
      ;;
    esac
    name=emo-release-ubuntu2204-{{ARCH}}
    if [ "$vmtype" = qemu ]; then
      share=$(CDPATH= cd -- "$(dirname -- "$(command -v limactl)")/../share/lima" 2>/dev/null && pwd || true)
      if [ -n "$share" ] &&
        [ ! -e "$share/lima-guestagent.Linux-x86_64.gz" ] &&
        [ ! -e "$share/lima-guestagent.Linux-x86_64" ]; then
        echo "release-image: Lima is missing the x86_64 guest agent — brew install lima-additional-guestagents" >&2
        exit 64
      fi
    fi
    if limactl list -q | grep -qx "$name"; then
      echo "release-image: starting $name"
      limactl start --tty=false "$name"
    else
      limactl start --tty=false --name="$name" --arch="$limaarch" \
        --vm-type="$vmtype" devtools/release-builder.yaml
    fi
    # A VM created by an older lima.yaml may still be running its
    # cloud-init scripts; do not provision on top of them.
    echo "release-image: waiting for cloud-init"
    limactl shell --workdir=/ "$name" -- cloud-init status --wait >/dev/null
    # The long switch build runs over SSH, outside Lima's 10-minute
    # cloud-init wait (see devtools/release-builder.yaml).
    limactl shell --workdir=/ "$name" -- sh \
      "{{justfile_directory()}}/devtools/provision-linux-builder.sh"

# Notarize the release's macOS archive from this machine — the local
# half of the signing story; the archive is a dist file built by
# devtools/build-release.sh. Signs with the keychain's Developer ID
# Application identity, notarizes, and refreshes the dist's
# SHA256SUMS. Needs a notary credential: EMO_NOTARY_PROFILE
# (defaulting to emo-notary; see devtools/notarize-release.sh), the
# ASC key trio, or the Apple ID quartet.
#
# notarize: notarize the macOS archive in a dist dir (DIR, default dist)
notarize DIR="dist":
    #!/bin/sh
    set -e
    : "${EMO_NOTARY_PROFILE:=emo-notary}"
    export EMO_NOTARY_PROFILE
    if [ -z "$EMO_NOTARY_PROFILE" ] && [ -z "$EMO_NOTARY_KEY" ] && \
      [ -z "$EMO_NOTARY_APPLE_ID" ]; then
        echo "notarize: set EMO_NOTARY_PROFILE (xcrun notarytool store-credentials)," >&2
        echo "the ASC key trio (EMO_NOTARY_KEY/_KEY_ID/_ISSUER), or the Apple ID quartet" >&2
        exit 64
    fi
    devtools/notarize-release.sh {{DIR}}

# Publish a release's archives to the download site — the pipeline's
# last leg, after `notarize`. The archives are local files; the site
# is the only public download channel. See devtools/publish-release.sh
# for the knobs: EMO_RELEASE_HOST, EMO_RELEASE_STATIC_ROOT.
#
# publish: upload a release's archives to the download site (TAG, e.g. v0.26.8)
publish TAG DIST="dist":
    devtools/publish-release.sh {{TAG}} {{DIST}}

# Ship a release end to end from the signing Mac: cut the annotated
# tag at HEAD (must match a committed VERSION file), push the branch
# and the tag to AtomGit — the source host; nothing else observes the
# release — then build and test all three archives on this machine
# (macOS arm64 natively, both Linux architectures in Ubuntu 22.04
# Lima VMs), notarize the macOS zip, and publish everything to the
# download site. No forge hosts any part of the pipeline. Run on the
# machine whose keychain holds the Developer ID identity, the
# emo-notary profile, and the SSH key the site accepts — with Lima
# installed and both builder VMs created (just release-image arm64 /
# amd64).
#
# release: tag, build, notarize, and publish (TAG, e.g. v0.26.1018-alpha)
release TAG:
    #!/bin/sh
    set -e
    [ "$(uname -s)" = Darwin ] || {
        echo "release: run this on the signing Mac — notarization needs the keychain identity" >&2
        exit 64
    }
    version=$(cat VERSION)
    [ "$version" = "{{TAG}}" ] || {
        echo "release: VERSION says $version, not {{TAG}}" >&2
        exit 64
    }
    git diff --quiet HEAD -- VERSION || {
        echo "release: VERSION has uncommitted changes — commit the bump first" >&2
        exit 64
    }
    remote=${EMO_RELEASE_REMOTE:-atom}
    branch=$(git rev-parse --abbrev-ref HEAD)

    if ! git rev-parse -q --verify "{{TAG}}^{tag}" >/dev/null 2>&1; then
        git tag -a "{{TAG}}" -m "Emo {{TAG}}"
        echo "release: cut {{TAG}} at $(git rev-parse --short HEAD)"
    fi
    git push "$remote" "$branch" "{{TAG}}"

    echo "release: building and testing the archives"
    devtools/build-release.sh "{{TAG}}" dist
    echo "release: notarizing the macOS archive"
    just notarize dist
    echo "release: publishing to the download site"
    devtools/publish-release.sh "{{TAG}}" dist
    echo "release: {{TAG}} live at https://www.emo-lang.cn/cdn/dist/{{TAG}}/"

# test: run the @runtest suites (sharded), stopping at the first failure
test:
    dune test --stop-on-first-error

fmt:
    dune build @fmt --auto-promote

# Run the test suite with Alcotest's per-case output, so a hang points
# at the test case it is stuck in. `--force` reruns suites dune would
# otherwise skip, `--no-buffer` streams a suite's output instead of
# holding it until the suite exits, `-j 1` keeps the suites from
# interleaving, `--stop-on-first-error` stops the remaining suites at
# the first failure, and `script` gives the tests a terminal — Alcotest
# prints the name of the case it is running only when its output is a
# tty. Without `script`, the completed case names still stream.
#
# test-verbose: run the test suite, printing each test case name as it starts
test-verbose:
    #!/bin/sh
    set -e
    export ALCOTEST_VERBOSE=1
    case "$(uname -s)" in
    Darwin)
        script -q /dev/null dune test --force --no-buffer -j 1 --stop-on-first-error --display quiet
        ;;
    *)
        if script --version 2>/dev/null | grep -q util-linux; then
            script -q -e -c "dune test --force --no-buffer -j 1 --stop-on-first-error --display quiet" /dev/null
        else
            dune test --force --no-buffer -j 1 --stop-on-first-error --display quiet
        fi
        ;;
    esac

alias tv := test-verbose

# Every example compiled and run against its golden (opt-in; outside
# `dune test` and the fast test-full gate).
#
# test-bootstrap: run the example bootstrap builds
test-bootstrap:
    dune build --stop-on-first-error @bootstrap

# Every example compiled and run on the typescript target (opt-in;
# outside `dune test`; part of the fast test-full gate).
#
# test-ts-golden: run the typescript example goldens
test-ts:
    dune build --stop-on-first-error @ts_golden

# The beam-compiling cases, which run erlc (opt-in; outside `dune test`
# and the fast test-full gate).
#
# test-beam: run the beam-compiling cases
test-beam:
    dune build --stop-on-first-error @beam

# The full wasm corpora: 3456 spec cases and the 25k-case run list
# (opt-in; the smoke slices ride `dune test`; @wasm_spec is part of the
# fast test-full gate).
#
# test-wasm: run the full wasm spec and run corpora
test-wasm:
    dune build --stop-on-first-error @wasm_spec @wasm_runs

# The full metal suite: the GC gold, the parity leg, the wayland
# examples, and the full EmoOS run.sh desktop smoke (about six minutes
# under TCG, opt-in; the GC and parity legs are in the fast test-full
# gate through @emo_os_fast).
#
# test-os: run the full metal suite, including the EmoOS smoke
test-os:
    dune build --stop-on-first-error @emo_os

# The fast regression gate: the @runtest suites (the emo_cli suite
# sharded, the other suites alongside), the typescript example goldens,
# the wasm spec decode/validate corpus, and the metal gate's GC and
# parity legs — one dune invocation, all of it sharing the machine's
# cores. The minute-level opt-in gates (the beam-compiling cases, the
# OCaml example bootstrap, the full wasm run corpus, and the full EmoOS
# desktop smoke) are the `test-all` legs below.
#
# test-full: run the fast regression gate (under a minute)
test-full:
    #!/bin/sh
    set -e
    start=$(date +%s)
    echo "test-full: started at $(date +%H:%M:%S)"
    dune build --stop-on-first-error @runtest @ts_golden @wasm_spec @emo_os_fast
    end=$(date +%s)
    echo "test-full: green at $(date +%H:%M:%S) ($((end - start))s)"

# Everything, in the five legs the release gate runs: the @runtest
# suites, the beam-compiling cases, the opt-in example groups, the full
# wasm corpora, and the metal suite with its full EmoOS smoke. The beam
# cases ride `@beam` instead of an EMO_BEAM=1 set on `dune test`: the
# alias sets the variable inside the rule, so dune's key carries it and
# a plain `dune test` that ran just before cannot leave them out as a
# cache hit. `@beam` runs whole the groups holding a beam case, so their
# plain cases run in both of the first two legs. Like `dune test`, a
# leg reruns only what changed since its last green run. A leg can run
# for minutes, so each leg prints the time it starts and the time it
# ends, elapsed time included.
#
# test-all: run every test suite, including every opt-in gate
test-all:
    #!/bin/sh
    set -e
    elapsed() { echo "$((($2 - $1) / 60))m $((($2 - $1) % 60))s"; }
    leg() {
        name=$1
        shift
        start=$(date +%s)
        echo "test-all: $name — started at $(date +%H:%M:%S)"
        status=0
        "$@" || status=$?
        end=$(date +%s)
        verdict=finished
        [ "$status" -eq 0 ] || verdict=failed
        echo "test-all: $name — $verdict at $(date +%H:%M:%S) ($(elapsed "$start" "$end"))"
        [ "$status" -eq 0 ] || exit "$status"
    }
    run_start=$(date +%s)
    leg "leg 1/5 — dune test" dune test --stop-on-first-error
    leg "leg 2/5 — @beam" dune build --stop-on-first-error @beam
    leg "leg 3/5 — @bootstrap @ts_golden" dune build --stop-on-first-error @bootstrap @ts_golden
    leg "leg 4/5 — @wasm_spec @wasm_runs" dune build --stop-on-first-error @wasm_spec @wasm_runs
    leg "leg 5/5 — @emo_os" dune build --stop-on-first-error @emo_os
    run_end=$(date +%s)
    echo "test-all: all five legs green at $(date +%H:%M:%S) ($(elapsed "$run_start" "$run_end"))"

# The same five legs as test-all, run inside the Linux builder VM —
# Ubuntu 22.04, the oldest supported glibc — by limactl shell. The VM
# mounts the host home read-only, so the source is copied into a fresh
# writable directory per run; the directory persists in the VM after
# the run. Creates the VM through `release-image` when missing, and
# brings it up to date through its provisioning script when the test
# tools (erlc, qemu-system-riscv64, the riscv64 cross gcc, the switch)
# are not all present yet. arm64 runs natively under
# Virtualization.framework; amd64 runs under QEMU emulation and takes
# its time.
#
# test-full-vm: run the full test suite inside the Linux builder VM (ARCH, arm64 or amd64)
test-full-vm ARCH="arm64":
    #!/bin/sh
    set -e
    command -v limactl >/dev/null 2>&1 || {
      echo "test-full-vm: Lima is not installed — brew install lima" >&2
      exit 64
    }
    case "{{ARCH}}" in
    arm64 | amd64) ;;
    *)
      echo "test-full-vm: ARCH must be arm64 or amd64" >&2
      exit 64
      ;;
    esac
    name=emo-release-ubuntu2204-{{ARCH}}
    if limactl list -q | grep -qx "$name"; then
      limactl start --tty=false "$name"
      # A VM provisioned before the full-test tools existed: provisioning
      # is idempotent and fills in whatever the check misses.
      if ! limactl shell --workdir=/ "$name" -- sh -c \
        'command -v erlc >/dev/null && command -v qemu-system-riscv64 >/dev/null && command -v riscv64-unknown-elf-gcc >/dev/null && opam switch list --short | grep -qx 5.5.2'; then
        echo "test-full-vm: provisioning $name (tools missing)"
        limactl shell --workdir=/ "$name" -- cloud-init status --wait >/dev/null
        limactl shell --workdir=/ "$name" -- sh \
          "{{justfile_directory()}}/devtools/provision-linux-builder.sh"
      fi
    else
      just release-image {{ARCH}}
    fi
    guest=$(limactl shell --workdir=/ "$name" -- mktemp -d)
    echo "test-full-vm: running in $name:$guest/src (the directory persists in the VM)"
    limactl shell --workdir=/ "$name" -- env \
      EMO_TEST_SRC="{{justfile_directory()}}" EMO_TEST_OUT="$guest" \
      sh "{{justfile_directory()}}/devtools/test-full-linux.sh"

# Every example's golden test, one program at a time: an example under
# examples/ that holds both main.emo and expected.txt runs on the
# interpreter, and its stdout must match the golden file byte for byte.
# A non-zero exit is a failure by itself, and its stderr is printed in
# place. FILTER keeps only examples whose name contains it; the
# per-example stdout and stderr stay in .emo-build/example-golden/ for
# inspection.
#
# The registry is this tree's own packages, staged the way the family
# gates stage them, so resolution never reaches the network; an example
# carrying fixtures/tls-ca.pem runs with SSL_CERT_FILE pointing at it,
# as its header says.
#
# Examples whose golden no interpreter run prints are reported as
# skipped, not failed: the compiled-only ones bind C libraries or
# foreign definitions, and the freestanding ones need the riscv64 image
# or the runtime's own arena notices. Those belong to the compiled
# gates (@bootstrap, @ts_golden, @emo_os).
#
# example: golden-test the examples byte for byte (FILTER, default all)
example FILTER="" CURFEW="300":
    #!/bin/sh
    set -u
    filter="{{FILTER}}"
    curfew="{{CURFEW}}"
    ROOT="{{justfile_directory()}}"
    EMO="$ROOT/_build/default/src/emo_cli/emo.exe"
    OUT="$ROOT/.emo-build/example-golden"
    REG="$ROOT/.emo-build/example-registry"
    dune build src/emo_cli/emo.exe
    "$ROOT/scripts/stage-registry.sh" "$REG"
    export EMO_REGISTRY="$REG"
    mkdir -p "$OUT"
    compiled_only="fastmath_demo fastmath_elefunt numerics postgres_demo quad_demo sqlite3_demo term_demo"
    freestanding="arena_gone survivors native_image parity_metal peek_poke"
    pass=0
    fail=0
    skip=0
    failed=""
    for dir in "$ROOT"/examples/*/; do
      name=$(basename "$dir")
      case "$name" in
      *"$filter"*) ;;
      *) continue ;;
      esac
      if [ ! -f "$dir/main.emo" ] || [ ! -f "$dir/expected.txt" ]; then
        echo "skip  $name (no main.emo or expected.txt)"
        skip=$((skip + 1))
        continue
      fi
      case " $compiled_only " in
      *" $name "*)
        echo "skip  $name (compiled-only)"
        skip=$((skip + 1))
        continue
        ;;
      esac
      case " $freestanding " in
      *" $name "*)
        echo "skip  $name (freestanding golden)"
        skip=$((skip + 1))
        continue
        ;;
      esac
      if [ -f "$dir/fixtures/tls-ca.pem" ]; then
        (cd "$dir" && SSL_CERT_FILE=fixtures/tls-ca.pem "$EMO" run main.emo --no-color --curfew="$curfew" < /dev/null > "$OUT/$name.out" 2> "$OUT/$name.err")
      else
        (cd "$dir" && "$EMO" run main.emo --no-color --curfew="$curfew" < /dev/null > "$OUT/$name.out" 2> "$OUT/$name.err")
      fi
      status=$?
      if [ "$status" -ne 0 ]; then
        echo "FAIL  $name (exit $status)"
        head -5 "$OUT/$name.err" | sed 's/^/      /'
        fail=$((fail + 1))
        failed="$failed $name"
      elif cmp -s "$OUT/$name.out" "$dir/expected.txt"; then
        echo "ok    $name"
        pass=$((pass + 1))
      else
        echo "FAIL  $name (bytes)"
        cmp "$OUT/$name.out" "$dir/expected.txt" 2>&1 | head -1 | sed 's/^/      /'
        fail=$((fail + 1))
        failed="$failed $name"
      fi
    done
    echo
    echo "$pass passed, $fail failed, $skip skipped"
    if [ "$fail" -gt 0 ]; then
      echo "failed:$failed"
      exit 1
    fi

# Re-pin every stale package.lock in the tree — the one command to run
# after a package's sources change. Each tracked lock's directory
# resolves in place through `emo deps resolve`; the family packages the
# bundled library cannot serve (emo/ui*, the fb tree, emo-db's,
# syscall) stage through scripts/stage-registry.sh into a registry
# under .emo-build, because EMO_REGISTRY replaces the bundled library.
# REGISTRY=<dir> resolves everything against one staged registry
# instead of letting the recipe stage one for you.
#
# lock-refresh: re-pin every stale lock in the tree (REGISTRY=<dir> optional)
lock-refresh REGISTRY="":
    #!/bin/sh
    set -e
    ROOT={{justfile_directory()}}
    EMO="$ROOT/_build/default/src/emo_cli/emo.exe"
    [ -x "$EMO" ] || { echo "build the CLI first: just build" >&2; exit 64; }
    # The bundled library the resolver reads is compiled into this
    # binary — a package source edited since the last build would
    # refresh nothing, so rebuild first.
    (cd "$ROOT" && dune build src/emo_cli/emo.exe)
    REG={{REGISTRY}}
    if [ -z "$REG" ]; then
      REG="$ROOT/.emo-build/lock-refresh-registry"
      "$ROOT/scripts/stage-registry.sh" "$REG"
    fi
    export EMO_REGISTRY="$REG"
    status=0
    for lock in $(git -C "$ROOT" ls-files '*package.lock'); do
      dir="$ROOT/$(dirname "$lock")"
      if (cd "$dir" && "$EMO" deps resolve >/dev/null 2>&1); then
        echo "ok   $lock"
      else
        echo "FAIL $lock" >&2
        (cd "$dir" && "$EMO" deps resolve >/dev/null) | head -4 >&2 || true
        status=1
      fi
    done
    # The editors' server registries are generated copies git does not
    # track, so the loop above cannot reach their locks: they are
    # re-pinned here by hand. They resolve against the bundled library
    # — the one the editors' test rules read them through — so the
    # staged REGISTRY does not apply to them.
    for pom in $(find "$ROOT/editors" -name package.emo -path '*/registry/*' \
        -not -path '*/_build/*' -not -path '*/.emo-build/*'); do
      dir=$(dirname "$pom")
      rel="editors/${dir#"$ROOT"/editors/}"
      if (cd "$dir" && env -u EMO_REGISTRY "$EMO" deps resolve >/dev/null 2>&1); then
        echo "ok   $rel"
      else
        echo "FAIL $rel" >&2
        (cd "$dir" && env -u EMO_REGISTRY "$EMO" deps resolve >/dev/null) | head -4 >&2 || true
        status=1
      fi
    done
    exit $status

push:
    git push origin && git push atom

# tour: compile and run every ```emo block of the language tour, then
# check that the two languages carry the same executable payload. Each
# block is its own project built with `emo build --target wasm` and run
# under the compiler's bundled Node host; stdout is compared byte for
# byte with the block's ```output fence.
#
# tour: check the executable language tour
tour:
    dune build src/emo_cli/emo.exe
    devtools/tour-check.sh docs/intro/tour.md docs/zh-CN/intro/tour.md
    devtools/tour-check.sh --pair docs/intro/tour.md docs/zh-CN/intro/tour.md

# tour-selftest: the checker rejects what the grammar forbids — unlabeled
# fences, duplicate ids, a require without a dep, a stray output block,
# wrong stdout, and a program that does not compile.
#
# tour-selftest: check the tour checker's rejection paths
tour-selftest:
    devtools/tour-check-selftest.sh

# man-check: the pages `emo man` carries are the files under docs/stdlib/,
# docs/intro/, and docs/lang/, byte for byte. The pages ride the binary as
# generated data, so this holds the chain to its one promise: piped, `emo
# man <name>` prints the page's file unchanged, and the listing names
# exactly the pages the directories hold. Run it after editing a page or a
# generator.
#
# man-check: verify `emo man` serves every page file unchanged
man-check:
    dune build src/emo_cli/emo.exe
    devtools/check-man-data.sh

# lang-tour: compile and run every ```emo block of the core structure
# pages (docs/lang/*.md) under the tour's rule, then check that each
# Chinese mirror carries the same executable payload as its page — the
# mirrors are not run again, since an identical payload has just run.
#
# lang-tour: check the executable core structure pages
lang-tour:
    #!/bin/sh
    set -e
    dune build src/emo_cli/emo.exe
    devtools/tour-check.sh docs/lang/*.md
    for page in docs/lang/*.md; do
        devtools/tour-check.sh --pair "$page" "docs/zh-CN/lang/$(basename "$page")"
    done

# docs-site: render the documentation pages (the language tour and the
# EmoUI guide, each with its Chinese mirror) into the static site under
# _build/docs-site (inline CSS, GitHub links for the docs a page points
# at). Needs python3 with the `markdown` package.
#
# docs-site: build the documentation site as static HTML
docs-site:
    python3 devtools/build-docs-site.py

# publish-docs: build and upload the documentation site to
# docs.emo-lang.cn over the same SSH channel the release uses
# (EMO_DOCS_HOST / EMO_DOCS_ROOT). The one-time DNS + nginx + certbot
# setup is in devtools/nginx/docs.emo-lang.cn.conf.
#
# publish-docs: upload the documentation site to docs.emo-lang.cn
publish-docs:
    devtools/publish-docs.sh

# publish-docs-dry: show what publish-docs would upload, touching nothing
publish-docs-dry:
    devtools/publish-docs.sh --dry-run
