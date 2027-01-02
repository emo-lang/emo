"""Discovery, plan building, and model enrichment for /projects/ API docs."""

import json
import os
import re
import subprocess

import api_model


PROJECT_SECTIONS = [
    ("emo-crond", [
        ("", True),
    ]),
    ("emo-db", [
        ("rocksdb", False),
        ("record", False),
        ("engine", False),
        ("wire", False),
    ]),
    ("emo-desktop", [
        ("fb", False),
        ("fb/canvas", False),
        ("fb/frame", False),
        ("fb/win", False),
        ("fb/winbuf", False),
        ("fb/apps", False),
        ("fb/desktop", False),
        ("fb/notify", False),
    ]),
    ("emo-fmt", [
        ("", True),
    ]),
    ("emo-os", [
        ("", True),
        ("shell", False),
    ]),
    ("emo-playground", [
        ("", True),
    ]),
    ("emo-shell", [
        ("", True),
    ]),
    ("emo-ui", [
        ("", False),
        ("gtk", False),
        ("macos", False),
        ("web", False),
        ("translator", False),
    ]),
    ("emo-wasm", [
        ("", True),
    ]),
]


def parse_string_array(text, field):
    m = re.search(r"\b%s\s*=\s*(\[[^\]]*\])" % re.escape(field), text)
    return re.findall(r'"([^"]+)"', m.group(1)) if m else []


def parse_manifest_file(path):
    text = open(path, encoding="utf-8").read()
    name_m = re.search(r'\bname\s*=\s*"([^"]+)"', text)
    ver_m = re.search(r'\bversion\s*=\s*"([^"]+)"', text)
    deps = []
    dm = re.search(r"\bdeps\s*\{([^}]*)\}", text, re.S)
    if dm:
        deps = re.findall(r'"([^"\n]+)"\s*=\s*"([^"]+)"', dm.group(1))
    return {
        "name": name_m.group(1) if name_m else "",
        "version": ver_m.group(1) if ver_m else "0.1.0",
        "targets": parse_string_array(text, "targets"),
        "deps": [n for n, _ in deps],
        "dep_versions": dict(deps),
        "link": parse_string_array(text, "link"),
        "pkg_config": parse_string_array(text, "pkg_config"),
        "frameworks": parse_string_array(text, "frameworks"),
        "dir": os.path.dirname(path),
        "manifest": path,
    }


def short_name(name):
    return name.split("/", 1)[1] if "/" in name else name


def load_package_index(root):
    root = os.path.abspath(root)
    index = {}
    all_pkgs = []
    for base in (os.path.join(root, "stdlib", "registry"), os.path.join(root, "projects")):
        for dp, dns, fs in os.walk(base):
            dns[:] = sorted(
                d for d in dns
                if not d.startswith(".") and d not in ("_build", ".emo-build")
            )
            if "package.emo" in fs:
                m = parse_manifest_file(os.path.join(dp, "package.emo"))
                m["is_stdlib"] = base.startswith(os.path.join(root, "stdlib"))
                all_pkgs.append(m)
                index.setdefault(m["name"], []).append(m)
    return index, all_pkgs


def resolve_dep(index, name, version=None):
    cands = index.get(name, [])
    if not cands:
        return None
    if version:
        matched = [c for c in cands if c["version"] == version]
        if matched:
            return matched[0]
    return cands[0]


def build_project_plan(root):
    root = os.path.abspath(root)
    index, all_pkgs = load_package_index(root)
    by_dir = {os.path.relpath(m["dir"], root): m for m in all_pkgs}
    projects = []

    # Keep manifest paths absolute for OCaml while carrying repo-relative dir in plan.
    for project_id, section_specs in PROJECT_SECTIONS:
        project_dir = "projects/" + project_id
        public_dirs = []
        public_meta = {}
        for rel, is_root_project in section_specs:
            d = project_dir if not rel else project_dir + "/" + rel
            m = by_dir.get(d)
            m = m
            if not m:
                raise RuntimeError("missing manifest for project section %s" % d)
            key = "root" if is_root_project else short_name(m["name"])
            public_dirs.append(d)
            public_meta[d] = {
                "key": key,
                "name": m["name"],
                "version": m["version"],
                "targets": m["targets"],
                "deps": m["deps"],
                "link": m["link"],
                "pkg_config": m["pkg_config"],
                "frameworks": m["frameworks"],
                "dir": d,
                "import_name": None if is_root_project else m["name"],
                "is_root_project": is_root_project,
                "mount_short": "" if is_root_project else short_name(m["name"]),
            }

        # Transitive package closure of the cluster's public packages.
        closure_dirs = {}
        stack = list(public_dirs)
        missing = []
        while stack:
            d = stack.pop()
            if d in closure_dirs:
                continue
            m = by_dir[d]
            closure_dirs[d] = m
            for dep_name in m["deps"]:
                dep = resolve_dep(index, dep_name, m["dep_versions"].get(dep_name))
                if not dep:
                    missing.append((d, dep_name))
                else:
                    dep_rel = os.path.relpath(dep["dir"], root)
                    stack.append(dep_rel)
        if missing:
            raise RuntimeError("missing project deps for %s: %r" % (project_id, missing))

        mounts = []
        sections = []
        packages = set()
        package_deps = {}
        has_root = any(m["is_root_project"] for m in public_meta.values())

        # Dependency-only mounts first (deterministic order), public sections in plan order.
        public_keys_by_dir = {d: public_meta[d]["key"] for d in public_dirs}
        for d in sorted(closure_dirs):
            m = closure_dirs[d]
            is_public = d in public_meta
            rel_d = os.path.relpath(d, root)
            short = "" if (d in public_meta and public_meta[d]["is_root_project"]) else short_name(m["name"])
            is_root_project = bool(d in public_meta and public_meta[d]["is_root_project"])
            mount_key = public_keys_by_dir.get(d, "dep-" + short)
            mounts.append({
                "key": mount_key,
                "dir": rel_d,
                "short": short,
                "root_project": is_root_project,
                "public_section": is_public,
                "section": public_keys_by_dir.get(d, ""),
            })
            if not is_root_project:
                packages.add(short)
                package_deps[short] = m["deps"]
            else:
                package_deps[""] = m["deps"]
            if is_public:
                sections.append(public_meta[d])

        if has_root:
            package_deps_list = [{"path": [], "deps": package_deps.get("", [])}]
        else:
            package_deps_list = []
        for short in sorted(package_deps):
            if short == "":
                continue
            package_deps_list.append({"path": [short], "deps": package_deps[short]})

        packages_list = [[s] for s in sorted(packages)]
        projects.append({
            "id": project_id,
            "project_dir": project_dir,
            "mounts": mounts,
            "packages": packages_list,
            "package_deps": package_deps_list,
            "sections": sections,
        })

    return {"clusters": projects}


def run_project_extractor(root, plan, extractor_exe=None, work_dir=None):
    work_dir = work_dir or os.path.join(root, "_build")
    os.makedirs(work_dir, exist_ok=True)
    plan_path = os.path.join(work_dir, "projects-api-plan.json")
    with open(plan_path, "w", encoding="utf-8") as f:
        json.dump(plan, f, ensure_ascii=False, indent=2)
    if extractor_exe:
        cmd = [os.path.abspath(extractor_exe), "--plan", plan_path]
    else:
        cmd = ["dune", "exec", "devtools/api_doc/extract_api.exe", "--", "--plan", plan_path]
    proc = subprocess.run(
        cmd, cwd=root, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        universal_newlines=True,
    )
    if proc.returncode != 0:
        raise RuntimeError("project extractor failed (%d):\n%s" % (proc.returncode, proc.stderr[-4000:]))
    return json.loads(proc.stdout)


def _has_content(m):
    return any(m.get(k) for k in ("functions", "structs", "classes", "interfaces", "enums", "constants", "groups"))


def _read_rel(root, rel):
    p = os.path.join(root, rel)
    return open(p, encoding="utf-8").read() if os.path.isfile(p) else ""


def project_readme_summary(root, project_id, zh=False):
    base = "projects/%s/README%s.md" % (project_id, ".zh-CN" if zh else "")
    text = _read_rel(root, base)
    if not text and zh:
        return project_readme_summary(root, project_id, False)
    # First paragraph under the title (skipping translation links and pure status labels).
    lines = text.splitlines()
    in_code = False
    started = False
    para = []
    for line in lines:
        if line.startswith("```"):
            in_code = not in_code
            if para:
                break
            continue
        if in_code:
            continue
        if line.startswith("# "):
            started = True
            continue
        if not started:
            continue
        s = line.strip()
        if s.startswith("## "):
            break
        if not s:
            if para:
                break
            continue
        if s.startswith("Chinese translation:") or s.startswith("中文翻译") or s.startswith("!["):
            continue
        para.append(s)
    summary = " ".join(para)
    if len(summary) > 300:
        first_sentence = re.split(r"(?<=[.!?。！？])\s+", summary)[0]
        if 40 <= len(first_sentence) <= 300:
            summary = first_sentence
    import api_pages
    return api_pages.plain_summary(summary, 230) if summary else ""


def _section_sources(root, project_dir, section_dir, import_spec, readme_text):
    root = os.path.abspath(root)
    section_abs = os.path.normpath(os.path.join(root, section_dir))
    sources = []
    # Test and consumer code inside the project exercises the module paths directly.
    count = 0
    project_abs = os.path.join(root, project_dir)
    for dp, dns, fs in os.walk(project_abs):
        dns[:] = sorted(d for d in dns if d not in ("_build", ".emo-build") and not d.startswith("."))
        for fn in sorted(fs):
            if not fn.endswith(".emo") or fn == "package.emo":
                continue
            full = os.path.join(dp, fn)
            # Skip the section's own library modules for examples; sibling tests/apps are ideal callers.
            if os.path.abspath(full).startswith(section_abs + os.sep):
                continue
            try:
                text = open(full, encoding="utf-8").read()
            except OSError:
                continue
            if import_spec and ('import "%s"' % import_spec) not in text:
                continue
            rel = os.path.relpath(full, root)
            is_test = "/test/" in "/" + rel or fn.endswith("_test.emo")
            sources.append((1 if is_test else 3, rel, 0, text, "test" if is_test else "project source"))
            count += 1
            if count >= 80:
                break
        if count >= 80:
            break

    # Repo-level examples importing a scoped library package.
    examples_dir = os.path.join(root, "examples")
    if import_spec and os.path.isdir(examples_dir):
        for dname in sorted(os.listdir(examples_dir)):
            dpath = os.path.join(examples_dir, dname)
            main = os.path.join(dpath, "main.emo")
            if os.path.isfile(main):
                text = open(main, encoding="utf-8").read()
                if 'import "%s"' % import_spec in text:
                    sources.append((0, os.path.relpath(main, root), 0, text, dname))

    for start_line, block in api_model.fenced_emo_blocks(readme_text):
        sources.append((2, "projects/" + os.path.basename(project_dir) + "/README.md", start_line - 1, block, "README example"))
    return sources


def _enrich_project_section(root, project_id, project_dir, section, sources, section_files):
    import_name = section["import_name"]
    is_root = section["is_root_project"]
    key = section["key"]
    out = dict(section)
    out["anchor"] = "section-" + api_model.slug(key)

    modules = [m for m in section["modules"] if _has_content(m)]
    modules.sort(key=lambda m: (not m["is_root"], m["path"]))
    module_list = []
    all_type_names = {}

    for m in modules:
        for kind_key in ("structs", "classes", "interfaces", "enums"):
            for t in m[kind_key]:
                all_type_names[t["name"]] = all_type_names.get(t["name"], 0) + 1

    for m in modules:
        mpath = m["path"]
        funcs = []
        for f in m["functions"]:
            f2 = dict(api_model.enrich_function(f, m, import_name, sources))
            f2["anchor"] = "fn-" + api_model.slug(f["qualified"])
            f2["owner"] = mpath
            f2["module_path"] = mpath
            f2["file"] = m["file"]
            if is_root:
                f2["no_import"] = True
                f2["import_name"] = None
                f2["call_target"] = f["name"]
                f2["usage"] = "// Module %s — local call inside this module\n%s" % (mpath, api_model.function_usage(f["name"], f2))
            else:
                # Show module-qualified path as the call target (already matches f.qualified).
                f2["usage"] = api_model.function_usage(f["qualified"], f2)
            f2["real_examples"] = api_model.find_real_examples(
                sources, [r"(?<![\w.])%s\s*\.\s*%s\s*\(" % (re.escape(mpath), re.escape(f["name"]))]
            )
            funcs.append(f2)

        structs = []
        for kind_key in ("structs", "classes"):
            for t in m[kind_key]:
                nt = dict(t)
                nt["anchor"] = "type-" + api_model.slug(t["qualified"])
                nt["module_path"] = mpath
                nt["import_name"] = import_name
                nt["type_param_str"] = "[" + ", ".join(t["type_params"]) + "]" if t["type_params"] else ""
                ctor_base = dict(t, import_name=import_name)
                if is_root and mpath == "main":
                    ctor_base["qualified"] = t["name"]
                usage = api_model.constructor_usage(ctor_base)
                if is_root:
                    usage = "// Module %s\n%s" % (mpath, usage)
                nt["usage"] = usage
                ctor_patterns = [r"(?<![\w.])%s\.new\s*\(" % re.escape(t["qualified"])]
                if not is_root:
                    ctor_patterns.append(r"(?<![\w.])%s\.new\s*\(" % re.escape(t["name"]))
                nt["constructor_real_examples"] = api_model.find_real_examples(sources, ctor_patterns)
                nt["methods"] = [
                    dict(api_model.enrich_method(mm, t["name"], t["qualified"], import_name, m["file"]), module_path=mpath)
                    for mm in t["methods"]
                ]
                structs.append(nt)

        interfaces = []
        for t in m["interfaces"]:
            nt = dict(t)
            nt["anchor"] = "type-" + api_model.slug(t["qualified"])
            nt["module_path"] = mpath
            nt["import_name"] = import_name
            nt["type_param_str"] = ""
            ms = []
            for mm in t["methods"]:
                m2 = dict(mm)
                m2["anchor"] = "method-" + api_model.slug(mm["qualified"])
                m2["owner"] = t["name"]
                m2["owner_qualified"] = t["qualified"]
                m2["import_name"] = import_name
                m2["file"] = m["file"]
                m2["usage"] = api_model.method_call_usage(t["qualified"], m2)
                m2["real_examples"] = []
                ms.append(m2)
            nt["methods"] = ms
            interfaces.append(nt)

        enums = []
        for t in m["enums"]:
            nt = dict(t)
            nt["anchor"] = "type-" + api_model.slug(t["qualified"])
            nt["module_path"] = mpath
            nt["import_name"] = import_name
            first = t["members"][0]["name"] if t["members"] else ""
            qmember = "%s.%s" % (t["qualified"] if not (is_root and mpath == "main") else t["name"], first)
            nt["enum_usage"] = ("import \"%s\"\n\n" % import_name if import_name and not is_root else "") + ("const value = " + qmember if first else "")
            enums.append(nt)

        constants = []
        for c in m["constants"]:
            c2 = dict(c)
            c2["anchor"] = "const-" + api_model.slug(c["qualified"])
            constants.append(c2)

        groups = []
        for g in m["groups"]:
            g2 = dict(g)
            g2["anchor"] = "group-" + api_model.slug(key + "-" + mpath + "." + g["name"])
            groups.append(g2)

        m2 = dict(m)
        m2["anchor"] = "module-" + api_model.slug(key + "-" + mpath)
        m2["functions"] = funcs
        m2["structs"] = [t for t in structs if t["kind"] == "struct"]
        m2["classes"] = [t for t in structs if t["kind"] == "class"]
        m2["interfaces"] = interfaces
        m2["enums"] = enums
        m2["constants"] = constants
        m2["groups"] = groups
        module_list.append(m2)

    out["modules"] = module_list
    return out


def build_project_model(data, plan, root, stdlib_model):
    root = os.path.abspath(root)
    errors = data.get("errors") or []
    if errors:
        lines = ["%s:%s [%s] %s" % (e.get("file"), e.get("line"), e.get("code"), e.get("message")) for e in errors[:20]]
        raise RuntimeError("project stdlib type checking failed (%d errors):\n%s" % (len(errors), "\n".join(lines)))

    by_plan_id = {c["id"]: c for c in plan["clusters"]}
    corpus = api_model.Corpus(root)
    project_list = []

    for pr in data["projects"]:
        pid = pr["id"]
        project_dir = pr["project_dir"]
        plan_c = by_plan_id[pid]
        sections = []
        for s in pr["sections"]:
            s_abs_dir = s["dir"]
            s_rel_dir = s_abs_dir
            readme_text = _read_rel(root, project_dir + "/README.md")
            sources = _section_sources(root, project_dir, s_rel_dir, s["import_name"], readme_text)
            sections.append(_enrich_project_section(root, pid, project_dir, s, sources, None))

        # Providers within this project's rendered page.
        callables = []
        for s in sections:
            for m in s["modules"]:
                for f in m["functions"]:
                    callables.append((f["return_type"], f["qualified"], f["anchor"]))
                for t in m["structs"] + m["classes"] + m["interfaces"]:
                    for mm in t["methods"]:
                        callables.append((mm["return_type"], mm["qualified"], mm["anchor"]))
        for s in sections:
            for m in s["modules"]:
                for t in m["structs"] + m["classes"] + m["interfaces"] + m["enums"]:
                    pat = re.compile(r"(?<![\w.])" + re.escape(t["qualified"]) + r"(?![\w])")
                    prov = []
                    seen = set()
                    for rt, label, anchor in callables:
                        if anchor in seen:
                            continue
                        if pat.search(rt or ""):
                            seen.add(anchor)
                            prov.append({"label": label, "anchor": anchor})
                    t["providers"] = prov[:24]
                    t["provider_count"] = len(prov)

        # Local type link entries and cross-project library type links.
        local_types = {}
        lib_types = {}
        for s in sections:
            for m in s["modules"]:
                for t in m["structs"] + m["classes"] + m["interfaces"] + m["enums"]:
                    local_types[t["qualified"]] = {"project_id": pid, "anchor": t["anchor"], "section_key": s["key"]}
                    if not s["is_root_project"]:
                        lib_types[t["qualified"]] = {"project_id": pid, "anchor": t["anchor"], "section_key": s["key"]}

        counts = {"sections": len(sections), "modules": 0, "functions": 0, "methods": 0, "types": 0}
        for s in sections:
            for m in s["modules"]:
                counts["modules"] += 1
                counts["functions"] += len(m["functions"])
                counts["constants"] = counts.get("constants", 0) + len(m["constants"])
                for key_t in ("structs", "classes", "interfaces", "enums"):
                    for t in m[key_t]:
                        counts["types"] += 1
                        counts["methods"] += len(t.get("methods") or [])

        target_set = []
        for s in sections:
            for tg in s["targets"]:
                if tg not in target_set:
                    target_set.append(tg)

        readme_en = project_dir + "/README.md" if os.path.isfile(os.path.join(root, project_dir, "README.md")) else None
        readme_zh = project_dir + "/README.zh-CN.md" if os.path.isfile(os.path.join(root, project_dir, "README.zh-CN.md")) else None
        summary_en = project_readme_summary(root, pid, False)
        summary_zh = project_readme_summary(root, pid, True) or summary_en
        if not summary_en:
            import api_pages
            for s in sections:
                for m in s["modules"]:
                    if m.get("doc"):
                        summary_en = api_pages.plain_summary(m["doc"], 230)
                        summary_zh = summary_zh or summary_en
                        break
                if summary_en:
                    break

        project_list.append({
            "id": pid,
            "title": pid,
            "project_dir": project_dir,
            "sections": sections,
            "targets": target_set,
            "counts": counts,
            "readme_en": readme_en,
            "readme_zh": readme_zh,
            "summary_en": summary_en or "",
            "summary_zh": summary_zh or summary_en,
            "local_types": local_types,
            "lib_types": lib_types,
        })

    # Cross-project library type index (only library-mounted types are globally unambiguous).
    cross_types = {}
    for p in project_list:
        for q, info in p["lib_types"].items():
            cross_types[q] = info

    # Manifest package name -> owning project and section anchor for dependency links.
    section_by_name = {}
    for p in project_list:
        for s in p["sections"]:
            section_by_name[s["name"]] = {"project_id": p["id"], "anchor": s["anchor"], "name": s["name"]}

    return {
        "projects": project_list,
        "cross_types": cross_types,
        "section_by_name": section_by_name,
    }
