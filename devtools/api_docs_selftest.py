#!/usr/bin/env python3
"""Self-test for the compiler-extracted Web API reference and docs site.

Invoked by devtools/api-docs-selftest.sh with a Python that has markdown.
"""

import html
import json
import os
import re
import subprocess
import sys
import urllib.parse
from html.parser import HTMLParser

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "devtools"))

import api_model
import api_pages
import project_api_model


def fail(msg):
    raise AssertionError(msg)


def checker_method_names():
    text = open(os.path.join(ROOT, "src", "emo_check", "emo_check.ml"), encoding="utf-8").read()
    start = text.index("and check_method_call")
    end = text.index("and check_part", start)
    body = text[start:end]
    arms = re.findall(r"^      \| (.*?)(?=\n      \| |\Z)", body, re.M | re.S)
    recv_map = [
        (lambda r: r == "String", "String"),
        (lambda r: r == "Int64", "Int64"),
        (lambda r: r == "Byte", "Byte"),
        (lambda r: r == "Float64", "Float64"),
        (lambda r: r == "Char", "Char"),
        (lambda r: r == "Bytes", "Bytes"),
        (lambda r: r.startswith("ArrayType"), "Array"),
        (lambda r: r.startswith("MapType"), "Map"),
        (lambda r: r.startswith("ListType"), "List"),
        (lambda r: r.startswith("BuilderType"), "ArrayBuilder"),
        (lambda r: r.startswith("BoxType"), "Box"),
        (lambda r: r.startswith("AtomicType"), "Atomic"),
        (lambda r: r.startswith("TupleType"), "Tuple"),
        (lambda r: r == "TcpConn", "TcpConn"),
        (lambda r: r == "TcpListener", "TcpListener"),
        (lambda r: r == "UdpSocket", "UdpSocket"),
    ]
    found = {}
    for arm in arms:
        if "->" not in arm:
            continue
        head = arm.split("->", 1)[0]
        depth = 0
        comma = None
        for i, ch in enumerate(head):
            if ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
            elif ch == "," and depth == 0:
                comma = i
                break
        if comma is None:
            continue
        r = head[:comma].strip()
        mpart = head[comma + 1:].split("when")[0]
        names = re.findall(r'"([^"]+)"', mpart)
        for pred, key in recv_map:
            if pred(r):
                found.setdefault(key, set()).update(names)
    return found


def test_core_method_coverage(model):
    core = {t["key"]: {m["name"] for m in t["methods"]} for t in model["core"]["types"]}
    extracted = checker_method_names()
    missing = []
    for key, names in extracted.items():
        for name in names:
            if name not in core.get(key, set()):
                missing.append("%s.%s" % (key, name))
    if missing:
        fail("core catalog missing checker methods: " + ", ".join(sorted(missing)))
    print("core method coverage OK (%d receiver families checked against checker arms)" % len(extracted))


def test_model_completeness(model, data):
    if data.get("errors"):
        fail("extractor reported type errors: %r" % data["errors"][:3])
    registry_pkgs = [
        d for d in os.listdir(os.path.join(ROOT, "stdlib", "registry"))
        if os.path.isdir(os.path.join(ROOT, "stdlib", "registry", d))
    ]
    if len(model["packages"]) != len(registry_pkgs):
        fail("expected %d packages, model has %d" % (len(registry_pkgs), len(model["packages"])))

    total_funcs = total_types = 0
    for p in model["packages"]:
        for m in p["modules"]:
            for f in m["functions"]:
                total_funcs += 1
                for k in ("signature", "return_type", "usage", "anchor"):
                    if not f.get(k):
                        fail("%s missing %s" % (f.get("qualified"), k))
                for param in f["params"]:
                    if param["type"] == "Unknown":
                        fail("Unknown parameter type in %s" % f["qualified"])
                if f["return_type"] == "Unknown":
                    fail("Unknown return type in %s" % f["qualified"])
            for trow in m["structs"] + m["classes"] + m["interfaces"] + m["enums"]:
                total_types += 1
                if not trow.get("usage"):
                    fail("type without usage: %s" % trow["qualified"])
                if "constructor" in trow and not trow["constructor"]:
                    fail("empty constructor info on %s" % trow["qualified"])
                for fld in trow.get("fields") or []:
                    if fld["type"] == "Unknown":
                        fail("Unknown field type on %s.%s" % (trow["qualified"], fld["name"]))
                for mm in trow.get("methods") or []:
                    for k in ("signature", "return_type", "usage", "anchor"):
                        if not mm.get(k):
                            fail("method %s missing %s" % (mm.get("qualified"), k))
                    if mm["return_type"] == "Unknown" or any(x["type"] == "Unknown" for x in mm["params"]):
                        fail("Unknown parameter/return type on method %s" % mm["qualified"])
    print("stdlib model completeness OK (%d packages, %d top-level functions, %d declared types)" % (len(model["packages"]), total_funcs, total_types))


def check_usage_snippets_batch(model):
    placeholder_re = re.compile(r"^// [a-zA-Z_]\w*:", re.M)
    generic_re = re.compile(r"\b(T|U|K|V)\b")
    emo = os.path.join(ROOT, "_build", "default", "src", "emo_cli", "emo.exe")
    if not os.path.exists(emo):
        fail("built emo CLI missing at %s" % emo)

    pins_by_target = {}
    for p in model["packages"]:
        for t in p["targets"]:
            pins_by_target.setdefault(t, {})[p["name"]] = p["version"]

    grouped = {}
    for p in model["packages"]:
        target = "c" if "c" in p["targets"] else p["targets"][0]
        for m in p["modules"]:
            for f in m["functions"]:
                u = f["usage"]
                if placeholder_re.search(u) or generic_re.search(u) or f.get("is_macro"):
                    continue
                body = "\n".join(l for l in u.splitlines() if not l.startswith("import ")).strip()
                grouped.setdefault(target, []).append((f["qualified"], p["name"], body))

    core_items = []
    for f in model["core"]["functions"]:
        core_items.append((f["qualified"], None, f["usage"]))
    for ct in model["core"]["types"]:
        for m in ct["methods"]:
            u = m["usage"]
            if placeholder_re.search(u) or generic_re.search(u) or re.search(r"^// recv:", u, re.M):
                continue
            core_items.append((m["qualified"], None, u))
        for c in ct.get("constructors") or []:
            u = c["usage"]
            if placeholder_re.search(u) or generic_re.search(u) or re.search(r"^// [a-zA-Z_]\w*:", u, re.M):
                continue
            core_items.append((c["name"], None, u))
    grouped.setdefault("c", []).extend(core_items)

    base = os.path.join(ROOT, "_build", "api-usage-batch-selftest")
    os.makedirs(base, exist_ok=True)
    env = dict(os.environ)
    env.pop("EMO_REGISTRY", None)

    def write_batch(dpath, target, items):
        os.makedirs(dpath, exist_ok=True)
        pins = pins_by_target[target]
        deps = "\n".join('    "%s" = "%s"' % (n, v) for n, v in sorted(pins.items()))
        manifest = (
            'package {\n  name = "apitest/selftest"\n  version = "0.1.0"\n'
            '  targets = ["%s"]\n  deps {\n%s\n  }\n}\n' % (target, deps)
        )
        open(os.path.join(dpath, "package.emo"), "w", encoding="utf-8").write(manifest)
        imports = sorted(set('import "%s"' % pkg for _, pkg, _ in items if pkg))
        chunks = ["\n".join(imports), ""]
        for i, (_, _, body) in enumerate(items):
            chunks.append("def case_%d() {" % i)
            chunks.extend("  " + l for l in body.splitlines())
            chunks.append("}\n")
        open(os.path.join(dpath, "main.emo"), "w", encoding="utf-8").write("\n".join(chunks))

    def check_batch(target, items, tag):
        dpath = os.path.join(base, "%s-%s" % (target, tag))
        write_batch(dpath, target, items)
        proc = subprocess.run(
            [os.path.join(ROOT, "_build", "default", "src", "emo_cli", "emo.exe"),
             "check", "main.emo", "-t", target, "--no-color", "--error-limit=50"],
            cwd=dpath, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            universal_newlines=True,
        )
        return proc.returncode == 0, (proc.stdout + proc.stderr)

    import concurrent.futures
    failures = []
    total = 0
    for target, items in sorted(grouped.items()):
        ok, out = check_batch(target, items, "all")
        total += len(items)
        if ok:
            continue
        chunks = [items[i:i + 20] for i in range(0, len(items), 20)]
        with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
            results = list(pool.map(lambda pair: check_batch(target, pair[1], "chunk%d" % pair[0]), enumerate(chunks)))
        bad_chunks = [chunks[i] for i, r in enumerate(results) if not r[0]]
        singles = []
        for ci, ch in enumerate(chunks):
            if not results[ci][0]:
                for si, item in enumerate(ch):
                    singles.append((item, "%d_%d" % (ci, si)))
        with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
            sresults = list(pool.map(lambda pair: check_batch(target, [pair[0]], "one" + pair[1]), singles))
        for (item, _), (sok, sout) in zip(singles, sresults):
            if not sok:
                failures.append((item[0], target, item[2], sout[-1500:]))
    if failures:
        lines = ["%s (%s):\n%s\n%s" % (q, t, code, msg) for q, t, code, msg in failures[:15]]
        fail("%d generated usage examples failed emo check:\n%s" % (len(failures), "\n".join(lines)))
    print("compiler-checked generated usage snippets OK (%d literal self-contained examples across targets)" % total)


class PageParser(HTMLParser):
    def __init__(self):
        super().__init__()
        self.ids = []
        self.hrefs = []

    def handle_starttag(self, tag, attrs):
        d = dict(attrs)
        if "id" in d:
            self.ids.append(d["id"])
        if tag == "a" and "href" in d:
            self.hrefs.append(d["href"])


def test_site_integrity(extractor_exe):
    out = os.path.join(ROOT, "_build", "api-docs-selftest-site")
    python = sys.executable
    proc = subprocess.run(
        [python, os.path.join(ROOT, "devtools", "build-docs-site.py"),
         "--out", out, "--extractor", extractor_exe],
        cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        universal_newlines=True,
    )
    if proc.returncode != 0:
        fail("build-docs-site failed:\n%s\n%s" % (proc.stdout[-2000:], proc.stderr[-3000:]))

    ids_by_rel = {}
    hrefs_by_rel = {}
    for dp, _, fs in os.walk(out):
        for fn in fs:
            if not fn.endswith(".html"):
                continue
            full = os.path.join(dp, fn)
            p = PageParser()
            p.feed(open(full, encoding="utf-8").read())
            rel = os.path.normpath(os.path.relpath(full, out))
            dupes = {x for x in p.ids if p.ids.count(x) > 1}
            if dupes:
                fail("duplicate HTML ids in %s: %r" % (rel, sorted(dupes)[:5]))
            ids_by_rel[rel] = set(p.ids)
            hrefs_by_rel[rel] = p.hrefs

    required = [
        "index.html", "zh/index.html", "api/index.html", "zh/api/index.html",
        "api/core/index.html", "zh/api/core/index.html", "api/search-index.js",
        "stdlib/index.html", "zh/stdlib/index.html", "intro/index.html", "zh/intro/index.html",
        "lang/index.html", "zh/lang/index.html",
    ]
    required.extend([
        "projects/index.html", "zh/projects/index.html", "projects/search-index.js",
    ])
    for pid, _ in project_api_model.PROJECT_SECTIONS:
        required.extend(["projects/%s/index.html" % pid, "zh/projects/%s/index.html" % pid])
    for rel in required:
        if not os.path.isfile(os.path.join(out, rel)):
            fail("missing expected output %s" % rel)

    def resolve(path):
        r = urllib.parse.unquote(path.lstrip("/"))
        cands = []
        if r:
            cands.extend([r, r.rstrip("/") + ".html", r.rstrip("/") + "/index.html"])
        else:
            cands.append("index.html")
        for c in cands:
            if os.path.isfile(os.path.join(out, c)):
                return os.path.normpath(c)
        return None

    internal = 0
    for rel, hrefs in hrefs_by_rel.items():
        for h in hrefs:
            if h.startswith("#"):
                internal += 1
                frag = urllib.parse.unquote(h[1:])
                if frag and frag not in ids_by_rel[rel]:
                    fail("broken same-page anchor %s -> %s" % (rel, h))
            elif h.startswith("/") and not h.startswith("//"):
                internal += 1
                path, _, frag = h.partition("#")
                target = resolve(path)
                if not target:
                    fail("missing link target from %s: %s" % (rel, h))
                if frag and urllib.parse.unquote(frag) not in ids_by_rel.get(target, set()):
                    fail("broken cross-page anchor from %s: %s" % (rel, h))
    if len(ids_by_rel) < 240:
        fail("expected a full site (>=240 HTML pages), built %d" % len(ids_by_rel))
    print("site integrity OK (%d HTML pages, %d internal hrefs, 0 broken anchors/targets)" % (len(ids_by_rel), internal))


def main():
    extractor = os.path.join(ROOT, "_build", "default", "devtools", "api_doc", "extract_api.exe")
    if not os.path.exists(extractor):
        fail("extractor executable missing; run devtools/api-docs-selftest.sh")
    data = api_model.run_extractor(ROOT, extractor, "stdlib/registry")
    model = api_model.build_model(data, ROOT)
    test_model_completeness(model, data)
    test_core_method_coverage(model)
    check_usage_snippets_batch(model)

    plan = project_api_model.build_project_plan(ROOT)
    pdata = project_api_model.run_project_extractor(ROOT, plan, extractor_exe=extractor)
    pmodel = project_api_model.build_project_model(pdata, plan, ROOT, model)
    check_project_model(pmodel, pdata)
    check_project_usage_snippets(pmodel, ROOT)

    test_site_integrity(extractor)
    print("api-docs selftest: all checks passed")


def check_project_model(model, data):
    if data.get("errors"):
        fail("project extractor reported errors: %r" % data["errors"][:3])
    if len(model["projects"]) != 9:
        fail("expected 9 project pages, got %d" % len(model["projects"]))
    sections = sum(len(p["sections"]) for p in model["projects"])
    if sections != 24:
        fail("expected 24 public project sections, got %d" % sections)
    known_unknown_fields = {"ui.App.current", "ui.RawApp.current"}
    unknown_fields = set()
    funcs = methods = 0
    for p in model["projects"]:
        for s in p["sections"]:
            for m in s["modules"]:
                for f in m["functions"]:
                    funcs += 1
                    for k in ("signature", "return_type", "usage", "anchor"):
                        if not f.get(k):
                            fail("project function %s missing %s" % (f["qualified"], k))
                    if f["return_type"] == "Unknown" or any(x["type"] == "Unknown" for x in f["params"]):
                        fail("Unknown param/return type on project function %s" % f["qualified"])
                for t in m["structs"] + m["classes"] + m["interfaces"] + m["enums"]:
                    if not t.get("anchor"):
                        fail("project type missing anchor")
                    for fld in t.get("fields") or []:
                        if fld["type"] == "Unknown":
                            unknown_fields.add(t["qualified"] + "." + fld["name"])
                    for mm in t.get("methods") or []:
                        methods += 1
                        if not mm.get("usage") or not mm.get("signature"):
                            fail("project method missing usage/signature")
                        if mm["return_type"] == "Unknown" or any(x["type"] == "Unknown" for x in mm["params"]):
                            fail("Unknown param/return type on project method %s" % mm["qualified"])
    if not unknown_fields.issubset(known_unknown_fields):
        fail("unexpected Unknown project field types: %r" % sorted(unknown_fields - known_unknown_fields))
    print("project model completeness OK (%d projects, %d sections, %d top-level functions, %d methods; 0 Unknown signatures)" % (
        len(model["projects"]), sections, funcs, methods
    ))


def check_project_usage_snippets(project_model, root):
    import concurrent.futures
    import shutil

    emo = os.path.join(ROOT, "_build", "default", "src", "emo_cli", "emo.exe")
    reg = os.path.join(ROOT, "_build", "project-api-selftest-registry")
    os.makedirs(reg, exist_ok=True)
    stage = subprocess.run(["scripts/stage-registry.sh", reg], cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True)
    if stage.returncode != 0:
        fail("stage-registry.sh failed: " + stage.stderr[-1000:])

    # Stage any public library package the official stage script does not list
    # (e.g. translator and ui_fb_winbuf), preserving the scoped name directory.
    seen_section_names = set()
    for p in project_model["projects"]:
        for s in p["sections"]:
            seen_section_names.add(s["name"])
            if s["is_root_project"]:
                continue
            version_dir = os.path.join(reg, s["name"], s["version"])
            if os.path.isfile(os.path.join(version_dir, "package.emo")):
                continue
            os.makedirs(version_dir, exist_ok=True)
            for fn in sorted(os.listdir(os.path.join(ROOT, s["dir"]))):
                src = os.path.join(ROOT, s["dir"], fn)
                if os.path.isfile(src) and fn != "package.lock" and (
                    fn == "package.emo" or fn.endswith((".emo", ".c", ".m", ".h"))
                ) and fn != "test.emo":
                    shutil.copy2(src, os.path.join(version_dir, fn))
                elif os.path.isdir(src) and fn == "internal":
                    shutil.copytree(src, os.path.join(version_dir, fn), dirs_exist_ok=True)

    # Map section name -> manifest version from staged manifests via model.
    target_pins = {}
    for p in project_model["projects"]:
        for s in p["sections"]:
            if s["is_root_project"]:
                continue
            for t in s["targets"]:
                target_pins.setdefault(t, {})[s["name"]] = s["version"]

    placeholder_re = re.compile(r"^// [a-zA-Z_]\w*:", re.M)
    generic_re = re.compile(r"\b(T|U|K|V)\b")
    grouped = {}
    for p in project_model["projects"]:
        for s in p["sections"]:
            if s["is_root_project"]:
                continue
            target = "c" if "c" in s["targets"] else s["targets"][0]
            for m in s["modules"]:
                for f in m["functions"]:
                    u = f["usage"]
                    if placeholder_re.search(u) or generic_re.search(u) or f.get("is_macro"):
                        continue
                    body = "\n".join(l for l in u.splitlines() if not l.startswith("import ")).strip()
                    grouped.setdefault(target, []).append((f["qualified"], s["import_name"], body))
                for t in m["structs"] + m["classes"]:
                    u = t["usage"]
                    if placeholder_re.search(u) or generic_re.search(u):
                        continue
                    body = "\n".join(l for l in u.splitlines() if not l.startswith("import ")).strip()
                    grouped.setdefault(target, []).append((t["qualified"] + ".new", s["import_name"], body))

    env = dict(os.environ, EMO_REGISTRY=reg)
    base = os.path.join(ROOT, "_build", "project-usage-batch-selftest")
    os.makedirs(base, exist_ok=True)

    def write_batch(dpath, target, items):
        os.makedirs(dpath, exist_ok=True)
        pins = target_pins.get(target, {})
        deps = "\n".join('    "%s" = "%s"' % (n, v) for n, v in sorted(pins.items()))
        manifest = (
            'package {\n  name = "apitest/projectcheck"\n  version = "0.1.0"\n'
            '  targets = ["%s"]\n  deps {\n%s\n  }\n}\n' % (target, deps)
        )
        open(os.path.join(dpath, "package.emo"), "w", encoding="utf-8").write(manifest)
        imports = sorted(set('import "%s"' % imp for _, imp, _ in items if imp))
        chunks = ["\n".join(imports), ""]
        for i, (_, _, body) in enumerate(items):
            chunks.append("def case_%d() {" % i)
            chunks.extend("  " + l for l in body.splitlines())
            chunks.append("}\n")
        open(os.path.join(dpath, "main.emo"), "w", encoding="utf-8").write("\n".join(chunks))

    def check_batch(target, items, tag):
        dpath = os.path.join(base, "%s-%s" % (target, tag))
        write_batch(dpath, target, items)
        proc = subprocess.run(
            [emo, "check", "main.emo", "-t", target, "--no-color", "--error-limit=50"],
            cwd=dpath, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            universal_newlines=True,
        )
        return proc.returncode == 0, (proc.stdout + proc.stderr)

    failures = []
    total = 0
    for target, items in sorted(grouped.items()):
        ok, out = check_batch(target, items, "all")
        total += len(items)
        if ok:
            continue
        chunks = [items[i:i + 20] for i in range(0, len(items), 20)]
        with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
            results = list(pool.map(lambda pair: check_batch(target, pair[1], "chunk%d" % pair[0]), enumerate(chunks)))
        singles = []
        for ci, ch in enumerate(chunks):
            if not results[ci][0]:
                for si, item in enumerate(ch):
                    singles.append((item, "%d_%d" % (ci, si)))
        with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
            sresults = list(pool.map(lambda pair: check_batch(target, [pair[0]], "one" + pair[1]), singles))
        for (item, _), (sok, sout) in zip(singles, sresults):
            if not sok:
                failures.append((item[0], target, item[2], sout[-1500:]))
    if failures:
        lines = ["%s (%s):\n%s\n%s" % (q, t, code, msg) for q, t, code, msg in failures[:15]]
        fail("%d project usage snippets failed emo check:\n%s" % (len(failures), "\n".join(lines)))
    print("compiler-checked project library usage snippets OK (%d self-contained examples via staged registry)" % total)


if __name__ == "__main__":
    main()
