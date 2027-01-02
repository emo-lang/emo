"""Turn compiler-extracted stdlib declarations into render-ready API models."""

import json
import os
import re
import subprocess
import textwrap

from api_core import builtin_function_meta, core_types, load_lang_table_docs, merge_table_docs


BUILTIN_NAMES = {
    "Int64", "Byte", "Float64", "Bool", "Char", "String", "Bytes", "Pid",
    "Ref", "TcpConn", "TcpListener", "UdpSocket", "Void", "Any", "Block",
    "Syntax", "Array", "Map", "Box", "Atomic", "List", "ArrayBuilder", "R", "P",
    "Exception", "Tuple",
}

KEYWORDS = {
    "as", "begin", "break", "case", "catch", "class", "const", "continue",
    "default", "def", "do", "else", "emo", "ensure", "enum", "for", "foreign",
    "if", "import", "in", "interface", "internal", "let", "loop", "module",
    "new", "nil", "package", "pub", "private", "return", "self", "struct",
    "super", "then", "this", "trait", "type", "var", "when", "while", "yield",
}


def slug(text):
    s = re.sub(r"[^A-Za-z0-9]+", "-", text).strip("-").lower()
    return s or "item"


def run_extractor(root, extractor_exe=None, registry="stdlib/registry"):
    if extractor_exe:
        cmd = [os.path.abspath(extractor_exe), registry]
    else:
        cmd = [
            "dune", "exec", "devtools/api_doc/extract_api.exe", "--", registry
        ]
    proc = subprocess.run(
        cmd, cwd=root, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        universal_newlines=True,
    )
    if proc.returncode != 0:
        raise RuntimeError(
            "API extractor failed (%d):\n%s" % (proc.returncode, proc.stderr[-4000:])
        )
    data = json.loads(proc.stdout)
    errors = data.get("errors") or []
    if errors:
        lines = [
            "%s:%s [%s] %s"
            % (e.get("file"), e.get("line"), e.get("code"), e.get("message"))
            for e in errors[:25]
        ]
        raise RuntimeError(
            "stdlib type checking produced %d error(s):\n%s"
            % (len(errors), "\n".join(lines))
        )
    return data


def split_top_level(text, sep=","):
    parts = []
    depth = 0
    quote = None
    start = 0
    i = 0
    n = len(text)
    while i < n:
        c = text[i]
        if quote:
            if c == "\\" and quote != "`":
                i += 2
                continue
            if c == quote:
                quote = None
        else:
            if c in ('"', "'", "`"):
                quote = c
            elif c in "([":
                depth += 1
            elif c in ")]":
                depth -= 1
            elif c == sep and depth == 0:
                parts.append(text[start:i].strip())
                start = i + 1
        i += 1
    tail = text[start:].strip()
    if tail or parts:
        parts.append(tail)
    return parts


def _ident(name, fallback="value"):
    s = re.sub(r"[^a-zA-Z0-9_]", "_", name or fallback)
    if not s or not (s[0].isalpha() or s[0] == "_"):
        s = "arg_" + s
    if s in KEYWORDS:
        s = s + "_arg"
    return s


def sample_value(name, typ, depth=0):
    """Returns (expression, comment_or_None). Literals for builtin shapes; typed
    variable placeholders for user types/interfaces."""
    t = typ.strip()
    pname = _ident(name)
    lname = name.lower()

    if t.endswith("?") and depth < 3:
        return ("P.none", None)
    if t in ("Any", "Unknown"):
        return ('"value"', None)
    if t == "String":
        if "url" in lname or "uri" in lname:
            return ('"https://example.com"', None)
        if "path" in lname or "file" in lname:
            return ('"data.txt"', None)
        if "host" in lname:
            return ('"127.0.0.1"', None)
        if "method" in lname:
            return ('"GET"', None)
        if "key" in lname:
            return ('"key"', None)
        if "sep" in lname:
            return ('","', None)
        if "sql" in lname or "query" in lname:
            return ('"SELECT 1"', None)
        if "prefix" in lname:
            return ('"pre"', None)
        return ('"hello"', None)
    if t == "Int64":
        if "port" in lname:
            return ("8080", None)
        if lname in ("i", "idx", "index", "offset", "pos"):
            return ("0", None)
        return ("1", None)
    if t == "Float64":
        if "timeout" in lname or "second" in lname:
            return ("1.0", None)
        return ("1.0", None)
    if t == "Bool":
        return ("true", None)
    if t == "Byte":
        return ("Byte.from_int64(1)", None)
    if t == "Char":
        return ("'a'", None)
    if t == "Bytes":
        return ('"hello".to_bytes()', None)
    if t == "R":
        return ("R.ok", None)
    if t == "P":
        return ("P.none", None)
    if t == "Pid":
        return ("self_pid()", None)
    if t.startswith("Array[") and t.endswith("]") and depth < 3:
        inner = t[len("Array["):-1].strip()
        elem, c1 = sample_value("item", inner, depth + 1)
        if c1 is None and len(elem) <= 28:
            return ("[%s]" % elem, None)
        return ("[]", None)
    if t.startswith("Map") and depth < 2:
        return ("{}", None)
    if t.startswith("Box[") and depth < 3:
        inner = t[4:-1]
        elem, c1 = sample_value("value", inner, depth + 1)
        return ("Box.new(%s)" % elem, None)
    if t.startswith("ArrayBuilder["):
        return ("ArrayBuilder.new()", None)
    if t.startswith("List[") and depth < 3:
        inner = t[5:-1]
        elem, c1 = sample_value("item", inner, depth + 1)
        return ("List.new([%s])" % elem, c1)
    if t.startswith("(") and t.endswith(")") and depth < 3:
        inner = t[1:-1]
        parts = split_top_level(inner)
        if len(parts) >= 2:
            exprs = []
            comments = []
            for i, p in enumerate(parts):
                e, c = sample_value("v%d" % (i + 1), p, depth + 1)
                exprs.append(e)
                if c:
                    comments.append(c)
            return ("(" + ", ".join(exprs) + ")", "\n".join(comments) if comments else None)
    if t.startswith("Block"):
        if depth < 3 and t.startswith("Block[") and t.endswith("]"):
            inside = t[len("Block["):-1]
            parts = split_top_level(inside)
            if len(parts) == 2 and parts[0].startswith("(") and parts[0].endswith(")"):
                ptypes = split_top_level(parts[0][1:-1]) if parts[0][1:-1].strip() else []
                ret = parts[1].strip()
                params = []
                for i, pt in enumerate(ptypes):
                    pname2 = "x%d" % (i + 1)
                    params.append("%s %s" % (pname2, pt))
                arrow_params = "(%s)" % ", ".join(params) if params else ""
                head = "-> (%s)" % ", ".join(params) if params else "->"
                if ret == "Void":
                    return (head + " { println(\"called\") }", None)
                same_idx = next((i for i, pt in enumerate(ptypes) if pt.strip() == ret), None)
                if same_idx is not None:
                    return ("%s { return x%d }" % (head, same_idx + 1), None)
                r_expr, r_comment = sample_value("result", ret, depth + 1)
                return ("%s { return %s }" % (head, r_expr), r_comment)
        return (pname, "// %s: %s (provide a callback)" % (pname, t))

    if re.match(r"^[A-Z]$", t) and t not in ("R", "P"):
        return (("1" if depth > 0 else '"example"'), None)
    return (pname, "// %s: %s" % (pname, t))


def sample_args(params):
    args = []
    comments = []
    for p in params:
        expr, comment = sample_value(p["name"], p["type"])
        args.append(expr)
        if comment:
            comments.append(comment)
    return args, comments


def call_expr(target, params):
    args, comments = sample_args(params)
    return target + "(" + ", ".join(args) + ")", comments


CONCRETE_RECEIVERS = {
    "String": '"hello"',
    "Int64": "42",
    "Float64": "3.14",
    "Byte": "Byte.from_int64(1)",
    "Char": "'a'",
    "Bool": "true",
    "Bytes": '"hello".to_bytes()',
    "Array[T]": "[1, 2, 3]",
    "Map[K, V]": 'Map.new(("a", 1), ("b", 2))',
    "Box[T]": "Box.new(1)",
    "ArrayBuilder[T]": "ArrayBuilder.new()",
    "List[T]": "List.new([1, 2, 3])",
    "Atomic[T]": "Atomic.new(0)",
}


def method_call_usage(owner_type, m):
    concrete = CONCRETE_RECEIVERS.get(owner_type)
    lines = []
    if concrete is not None:
        lines.append("const recv = " + concrete)
    else:
        lines.append("// recv: %s" % owner_type)
    target = "recv." + m["name"]
    call, comments = call_expr(target, m["params"])
    lines.extend(comments)
    ret = m.get("return_type", "Void")
    rt = m.get("result_tuple")
    if isinstance(rt, list) and len(rt) == 1:
        lines.append("case %s {" % call)
        lines.append("  (R.ok, value) then { println(value) }")
        lines.append("  (R.error, reason) then { println(reason) }")
        lines.append("}")
        return "\n".join(lines)
    if ret == "Void":
        lines.append(call)
    else:
        lines.append("const result = " + call)
    return "\n".join(lines)


def function_usage(call_target, f):
    target = f.get("call_target") or call_target
    call, comments = call_expr(target, f["params"])
    rt = f.get("result_tuple")
    ret = f.get("return_type", "Void")
    lines = []
    if f.get("is_macro"):
        lines.append("// Macro invocation form (expands at compile time):")
    lines.extend(comments)
    if isinstance(rt, list) and len(rt) == 1:
        lines.append("case %s {" % call)
        lines.append("  (R.ok, value) then { println(value) }")
        lines.append("  (R.error, reason) then { println(reason) }")
        lines.append("}")
    elif ret == "Void":
        lines.append(call)
    else:
        lines.append("const result = " + call)
    body = "\n".join(lines)
    imp = None if f.get("no_import") else (f.get("import_name") or (call_target.split(".")[0] if call_target else None))
    if imp and not f.get("is_builtin"):
        return 'import "%s"\n\n%s' % (imp, body)
    return body


def constructor_usage(t):
    params = t["constructor"]["params"]
    args = []
    comments = []
    for p in params:
        e, c = sample_value(p["name"], p["type"])
        args.append("%s: %s" % (p["name"], e))
        if c:
            comments.append(c)
    target = "%s.new(%s)" % (t["qualified"], ", ".join(args))
    lines = list(comments) + ["const value = " + target]
    zero_arg = [m for m in t["methods"] if not m["params"] and not m.get("result_tuple")]
    if zero_arg:
        m0 = zero_arg[0]
        mcall = "value.%s()" % m0["name"]
        lines.extend(["", "// Calling a method:"])
        lines.append(mcall if m0["return_type"] == "Void" else "const result = " + mcall)
    imp = t.get("import_name")
    if imp:
        return 'import "%s"\n\n%s' % (imp, "\n".join(lines))
    return "\n".join(lines)


def make_signature(name, params, ret):
    args = ", ".join("%s %s" % (p["name"], p["type"]) for p in params)
    tail = (" " + ret) if ret != "Void" else ""
    return "def %s(%s)%s" % (name, args, tail)


def sentences(text):
    if not text:
        return []
    flat = re.sub(r"\s+", " ", text).strip()
    pieces = re.split(r"(?<=[.!?])\s+(?=[A-Z`])|\n+", flat)
    return [p.strip() for p in pieces if p.strip()]


def param_description(doc, pname, all_params=None):
    if not doc:
        return None
    for line in doc.splitlines():
        s = line.strip().lstrip("-* ").strip()
        if re.match(r"^`?%s`?\s*[:—–-]\s*\S" % re.escape(pname), s):
            return re.sub(r"^`?%s`?\s*[:—–-]\s*" % re.escape(pname), "", s).strip()
    for sent in sentences(doc):
        if ("`%s`" % pname) in sent and len(sent) <= 260:
            if all_params:
                mentioned = sum(1 for n in all_params if ("`%s`" % n) in sent)
                if mentioned > 1:
                    continue
            return sent
    return None


def return_description(doc, ret):
    if not doc:
        return None
    for sent in sentences(doc):
        low = sent.lower()
        if any(w in low for w in ("return", "returns", "answer", "yield", "respond", "on success")) and len(sent) <= 260:
            return sent
    return None


def strip_markdown_fence(text):
    return text.strip("\n")


def fenced_emo_blocks(text):
    out = []
    lines = text.splitlines()
    i = 0
    while i < len(lines):
        m = re.match(r"^(`{3,})[ \t]*(\S+)?.*$", lines[i])
        if m and (m.group(2) or "") == "emo":
            fence = m.group(1)
            start_line = i + 2
            j = i + 1
            buf = []
            while j < len(lines) and not re.match(r"^%s[ \t]*$" % re.escape(fence), lines[j]):
                buf.append(lines[j])
                j += 1
            out.append((start_line, "\n".join(buf)))
            i = j + 1
        else:
            i += 1
    return out


def _in_comment_or_string(line_prefix):
    quote = None
    i = 0
    n = len(line_prefix)
    while i < n:
        c = line_prefix[i]
        if quote:
            if c == "\\" and quote != "`":
                i += 2
                continue
            if c == quote:
                quote = None
        else:
            if c in ('"', "'", "`"):
                quote = c
            elif c == "/" and i + 1 < n and line_prefix[i + 1] == "/":
                return True
        i += 1
    return quote is not None


def _find_matching_brace(text, open_pos):
    depth = 0
    quote = None
    line_comment = False
    i = open_pos
    n = len(text)
    while i < n:
        c = text[i]
        if line_comment:
            if c == "\n":
                line_comment = False
        elif quote:
            if c == "\\" and quote != "`":
                i += 2
                continue
            if c == quote:
                quote = None
        else:
            if c == "/" and i + 1 < n and text[i + 1] == "/":
                line_comment = True
                i += 1
            elif c in ('"', "'", "`"):
                quote = c
            elif c == "{":
                depth += 1
            elif c == "}":
                depth -= 1
                if depth == 0:
                    return i
        i += 1
    return None


def extract_statement(text, pos):
    line_start = text.rfind("\n", 0, pos) + 1
    if _in_comment_or_string(text[line_start:pos]):
        return None

    # Prefer an enclosing `case <expr> { ... }` when the match sits inside one.
    window_start = max(0, pos - 1200)
    prefix = text[window_start:pos]
    for m in reversed(list(re.finditer(r"\bcase\s+[^\n{]+\{", prefix))):
        brace_abs = window_start + m.end() - 1
        close = _find_matching_brace(text, brace_abs)
        if close is not None and close >= pos:
            snippet = text[window_start + m.start():close + 1]
            ded = textwrap.dedent(snippet).strip()
            if len(ded) <= 1100 and ded.count("\n") <= 24:
                return ded
            return None

    # Otherwise take complete lines that form one expression/statement.
    end_line_end = text.find("\n", pos)
    if end_line_end == -1:
        end_line_end = len(text)
    start = line_start
    for _ in range(6):
        prev_start = text.rfind("\n", 0, start - 1) + 1
        prev = text[prev_start:start].strip()
        if prev and (prev.endswith((".", ",", "(", "=", "+", "&&", "||")) or text[start:end_line_end].lstrip().startswith(".")):
            start = prev_start
        else:
            break
    end = end_line_end
    for _ in range(12):
        tail = text[start:end]
        opens = 0
        quote = None
        in_c = False
        k = 0
        while k < len(tail):
            c = tail[k]
            if in_c:
                if c == "\n":
                    in_c = False
            elif quote:
                if c == "\\":
                    k += 1
                elif c == quote:
                    quote = None
            else:
                if c == "/" and k + 1 < len(tail) and tail[k + 1] == "/":
                    in_c = True
                elif c in ('"', "'", "`"):
                    quote = c
                elif c in "([{":
                    opens += 1
                elif c in ")]}":
                    opens = max(0, opens - 1)
            k += 1
        nxt_end = text.find("\n", end + 1)
        if nxt_end == -1:
            nxt_end = len(text)
        nxt_line = text[end + 1:nxt_end] if end < len(text) else ""
        if opens > 0 or nxt_line.strip().startswith(".") or tail.rstrip().endswith((".", ",", "(", "=")):
            end = nxt_end
        else:
            break
    snippet = text[start:end]
    ded = textwrap.dedent(snippet).strip()
    if not ded or len(ded) > 1000 or ded.count("\n") > 24:
        return None
    return ded


class Corpus:
    def __init__(self, root):
        self.root = root
        self.example_files = []
        examples_root = os.path.join(root, "examples")
        if os.path.isdir(examples_root):
            for dname in sorted(os.listdir(examples_root)):
                dpath = os.path.join(examples_root, dname)
                if not os.path.isdir(dpath) or dname.startswith("."):
                    continue
                for fn in sorted(os.listdir(dpath)):
                    if not fn.endswith(".emo") or fn.startswith("package.emo"):
                        continue
                    fpath = os.path.join(dpath, fn)
                    try:
                        text = open(fpath, encoding="utf-8").read()
                    except OSError:
                        continue
                    rel = os.path.relpath(fpath, root)
                    self.example_files.append((rel, dname, text))

    def snippets_for_package(self, pkg_name, guide_text):
        sources = []
        for rel, label, text in self.example_files:
            if ('import "%s"' % pkg_name) in text or (pkg_name + ".") in text:
                sources.append((0, rel, 0, text, label))
        for start_line, block in fenced_emo_blocks(guide_text):
            sources.append((5, "docs/stdlib/%s.md" % pkg_name, start_line - 1, block, "guide example"))
        return sources


def find_real_examples(sources, patterns):
    found = []
    seen = set()
    for prio, rel, offset, text, label in sources:
        for pat in patterns:
            for m in re.finditer(pat, text):
                snippet = extract_statement(text, m.start())
                if not snippet or snippet in seen:
                    continue
                seen.add(snippet)
                # Estimate source line inside the original file.
                before = text[:m.start()]
                line = offset + before.count("\n") + 1
                score = prio + (0 if 1 <= snippet.count("\n") <= 14 else 4) + (1 if len(snippet) > 450 else 0)
                found.append((score, rel, line, label, snippet))
    found.sort(key=lambda x: (x[0], len(x[4]), x[2]))
    out = []
    for _, rel, line, label, snippet in found:
        if any(snippet == x["code"] for x in out):
            continue
        out.append({"code": snippet, "file": rel, "line": line, "label": label})
        if len(out) >= 2:
            break
    return out


def package_guide_summary(guide_text):
    lines = guide_text.splitlines()
    para = []
    in_code = False
    started = False
    for line in lines:
        if line.startswith("```"):
            in_code = not in_code
            if started and para:
                break
            continue
        if in_code:
            continue
        if line.startswith("# "):
            started = True
            continue
        if started:
            if line.startswith("## "):
                break
            if not line.strip():
                if para:
                    break
            else:
                para.append(line.strip())
    return " ".join(para)


def load_guide(root, rel):
    path = os.path.join(root, rel)
    return open(path, encoding="utf-8").read() if os.path.exists(path) else ""


def enrich_method(m, owner_type, owner_qualified, import_name, source_file):
    out = dict(m)
    out["anchor"] = "method-" + slug(m["qualified"])
    out["owner"] = owner_type
    out["owner_qualified"] = owner_qualified
    out["import_name"] = import_name
    out["file"] = source_file
    out["usage"] = method_call_usage(owner_qualified, m)
    out["real_examples"] = []
    return out


def enrich_function(f, mod, import_name, sources):
    out = dict(f)
    out["anchor"] = ("fn-" if f.get("kind") != "foreign" else "fn-") + slug(f["qualified"])
    out["module_path"] = mod["path"]
    out["import_name"] = import_name
    out["file"] = mod["file"]
    out["usage"] = function_usage(f["qualified"], f)
    mpath = re.escape(mod["path"])
    name = re.escape(f["name"])
    patterns = [r"(?<![\w.])%s\s*\.\s*%s\s*\(" % (mpath, name)]
    out["real_examples"] = find_real_examples(sources, patterns)
    return out


def build_model(data, root):
    corpus = Corpus(root)
    table_docs = load_lang_table_docs(root)
    std_packages = {p["name"] for p in data["packages"]}
    model_packages = []
    type_link_info = {}

    # Wrapper reverse index for runtime doors: package -> source text search.
    door_wrappers = {}
    for p in data["packages"]:
        for m in p["modules"]:
            full = m["file"] if os.path.isabs(m["file"]) else os.path.join(root, m["file"])
            if not os.path.exists(full):
                continue
            src = open(full, encoding="utf-8").read()
            for dm in re.finditer(r"\bemo\.([A-Za-z_][A-Za-z0-9_]*)\s*\(", src):
                door = dm.group(1)
                door_wrappers.setdefault(door, set()).add(p["name"])

    # Enrich packages in two passes: first types (to know links), then functions.
    enriched_by_name = {}
    for p in data["packages"]:
        guide_text = load_guide(root, os.path.join("docs", "stdlib", p["name"] + ".md"))
        sources = corpus.snippets_for_package(p["name"], guide_text)
        modules = []
        for m in p["modules"]:
            import_name = p["name"]
            funcs = [enrich_function(f, m, import_name, sources) for f in m["functions"]]

            structs = []
            for kind_key in ("structs", "classes"):
                for t in m[kind_key]:
                    nt = dict(t)
                    nt["anchor"] = "type-" + slug(t["qualified"])
                    nt["module_path"] = m["path"]
                    nt["import_name"] = import_name
                    nt["usage"] = constructor_usage(nt)
                    ctor_patterns = [
                        r"(?<![\w.])%s\.new\s*\(" % re.escape(t["qualified"]),
                    ]
                    # Bare Type.new(...) in the package's own guide or examples that
                    # import the package and qualify by type name is common.
                    ctor_patterns.append(r"(?<![\w.])%s\.new\s*\(" % re.escape(t["name"]))
                    real = find_real_examples(sources, ctor_patterns)
                    # For bare patterns, only keep snippets that are plausibly tied
                    # to this type name (regex already pins exact TypeName.new).
                    nt["constructor_real_examples"] = real
                    methods = [enrich_method(mm, t["name"], t["qualified"], import_name, m["file"]) for mm in t["methods"]]
                    nt["methods"] = methods
                    nt["type_param_str"] = "[" + ", ".join(t["type_params"]) + "]" if t["type_params"] else ""
                    structs.append(nt)
                    type_link_info[t["qualified"]] = {"pkg": p["name"], "anchor": nt["anchor"], "kind": t["kind"], "name": t["name"]}

            interfaces = []
            for t in m["interfaces"]:
                nt = dict(t)
                nt["anchor"] = "type-" + slug(t["qualified"])
                nt["module_path"] = m["path"]
                nt["import_name"] = import_name
                nt["type_param_str"] = ""
                nt["usage"] = (
                    method_call_usage(t["qualified"], t["methods"][0])
                    if t["methods"] else "// value: " + t["qualified"]
                )
                methods2 = []
                for mm in t["methods"]:
                    m2 = dict(mm)
                    m2["anchor"] = "method-" + slug(mm["qualified"])
                    m2["owner"] = t["name"]
                    m2["owner_qualified"] = t["qualified"]
                    m2["import_name"] = import_name
                    m2["file"] = m["file"]
                    m2["usage"] = method_call_usage(t["qualified"], m2)
                    m2["real_examples"] = []
                    methods2.append(m2)
                nt["methods"] = methods2
                interfaces.append(nt)
                type_link_info[t["qualified"]] = {"pkg": p["name"], "anchor": nt["anchor"], "kind": "interface", "name": t["name"]}

            enums = []
            for t in m["enums"]:
                nt = dict(t)
                nt["anchor"] = "type-" + slug(t["qualified"])
                nt["module_path"] = m["path"]
                nt["import_name"] = import_name
                if t["members"]:
                    nt["usage"] = 'import "%s"\n\nconst value = %s.%s' % (import_name, t["qualified"], t["members"][0]["name"])
                else:
                    nt["usage"] = "const value = " + t["qualified"]
                type_link_info[t["qualified"]] = {"pkg": p["name"], "anchor": nt["anchor"], "kind": "enum", "name": t["name"]}
                enums.append(nt)

            constants = []
            for c in m["constants"]:
                c2 = dict(c)
                c2["anchor"] = "const-" + slug(c["qualified"])
                constants.append(c2)

            groups = []
            for g in m["groups"]:
                g2 = dict(g)
                g2["anchor"] = "group-" + slug(m["path"] + "." + g["name"])
                groups.append(g2)

            m2 = dict(m)
            m2["anchor"] = "module-" + slug(m["path"])
            m2["functions"] = funcs
            m2["structs"] = structs
            m2["classes"] = []
            # Preserve structs/classes separately for category headings.
            m2["structs"] = [t for t in structs if t["kind"] == "struct"]
            m2["classes"] = [t for t in structs if t["kind"] == "class"]
            m2["interfaces"] = interfaces
            m2["enums"] = enums
            m2["constants"] = constants
            m2["groups"] = groups
            modules.append(m2)

        pkg = dict(p)
        pkg["modules"] = modules
        pkg["guide_summary"] = package_guide_summary(guide_text)
        pkg["guide_href"] = "/stdlib/%s/" % p["name"]
        enriched_by_name[p["name"]] = pkg

    # Counts and cross-package constructor collision guard.
    for pkg in enriched_by_name.values():
        for m in pkg["modules"]:
            for t in m["structs"] + m["classes"]:
                # Re-run bare Type.new search only if TypeName is unique in the package.
                same_name = sum(
                    1 for mm in pkg["modules"] for tt in mm["structs"] + mm["classes"]
                    if tt["name"] == t["name"]
                )
                if same_name > 1:
                    t["constructor_real_examples"] = [
                        ex for ex in t["constructor_real_examples"]
                        if (t["qualified"] + ".new") in ex["code"] or ex["label"] == "guide example"
                    ]

    # Reverse index: functions/methods whose return type mentions a declared
    # struct/class/interface/enum type. Most library structs are handed out by
    # factories rather than constructed directly.
    for pkg in enriched_by_name.values():
        callables = []
        for m in pkg["modules"]:
            for f in m["functions"]:
                callables.append((f["return_type"], f["qualified"], f["anchor"]))
            for t in m["structs"] + m["classes"] + m["interfaces"]:
                for mm in t["methods"]:
                    callables.append((mm["return_type"], mm["qualified"], mm["anchor"]))
        for m in pkg["modules"]:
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

    core = build_core_model(data, table_docs, root, std_packages)
    core_types_info = core["type_link_info"]

    # Functions/methods whose delegate points at a sibling top-level function
    # in the same module get a clickable local target resolved in the renderer.
    return {
        "packages": [enriched_by_name[k] for k in sorted(enriched_by_name)],
        "package_map": enriched_by_name,
        "type_link_info": type_link_info,
        "core": core,
        "core_type_link_info": core_types_info,
        "door_wrappers": door_wrappers,
        "raw_memory_builtins": data["raw_memory_builtins"],
        "gc_heap_builtins": data["gc_heap_builtins"],
        "runtime_doors": data["runtime_doors"],
        "builtin_functions_raw": data["builtin_functions"],
    }


CORE_USAGE_OVERRIDES = {
    ("Array", "length"): "const n = [1, 2, 3].length()",
    ("Array", "append"): "const next = [1, 2].append(3)",
    ("Array", "sort"): "const ordered = [3, 1, 2].sort()",
    ("Array", "map"): "const doubled = [1, 2, 3].map(-> (n Int64) { return n * 2 })",
    ("Array", "select"): "const evens = [1, 2, 3].select(-> (n Int64) { return n % 2 == 0 })",
    ("Array", "reduce"): "const total = [1, 2, 3].reduce(0, -> (acc Int64, n Int64) { return acc + n })",
    ("Array", "join"): 'const line = ["a", "b"].join(",")',
    ("Map", "get"): 'const m = Map.new(("a", 1))\nconst v = m.get("a")',
    ("Map", "set"): 'const m = Map.new(("a", 1))\nm.set("b", 2)',
    ("Map", "has"): 'const m = Map.new(("a", 1))\nconst ok = m.has("a")',
    ("Map", "remove"): 'const m = Map.new(("a", 1))\nm.remove("a")',
    ("Map", "length"): 'const m = Map.new(("a", 1))\nconst n = m.length()',
    ("Map", "keys"): 'const m = Map.new(("a", 1))\nconst ks = m.keys()',
    ("Map", "values"): 'const m = Map.new(("a", 1))\nconst vs = m.values()',
    ("List", "push_front"): "const q = List.new([1, 2])\nq.push_front(0)",
    ("List", "push_back"): "const q = List.new([1, 2])\nq.push_back(3)",
    ("List", "pop_front"): "const q = List.new([1, 2])\nconst first = q.pop_front()",
    ("List", "pop_back"): "const q = List.new([1, 2])\nconst last = q.pop_back()",
    ("List", "to_array"): "const q = List.new([1, 2])\nconst arr = q.to_array()",
    ("List", "length"): "const q = List.new([1, 2])\nconst n = q.length()",
    ("Box", "read"): "const b = Box.new(1)\nconst v = b.read()",
    ("Box", "replace"): "const b = Box.new(1)\nb.replace(2)",
    ("Atomic", "load"): "const c = Atomic.new(1)\nconst v = c.load()",
    ("Atomic", "store"): "const c = Atomic.new(1)\nc.store(2)",
    ("Atomic", "exchange"): "const c = Atomic.new(1)\nconst prev = c.exchange(2)",
    ("Atomic", "compare_exchange"): "const c = Atomic.new(1)\nconst (swapped, prev) = c.compare_exchange(1, 2)",
    ("Atomic", "fetch_add"): "const c = Atomic.new(1)\nconst prev = c.fetch_add(2)",
    ("Atomic", "fetch_sub"): "const c = Atomic.new(3)\nconst prev = c.fetch_sub(1)",
    ("Atomic", "fetch_and"): "const c = Atomic.new(3)\nconst prev = c.fetch_and(1)",
    ("Atomic", "fetch_or"): "const c = Atomic.new(2)\nconst prev = c.fetch_or(1)",
    ("Atomic", "fetch_xor"): "const c = Atomic.new(3)\nconst prev = c.fetch_xor(1)",
    ("ArrayBuilder", "push"): "const b = ArrayBuilder.new()\nb.push(10).push(20)",
    ("ArrayBuilder", "length"): "const b = ArrayBuilder.new()\nb.push(10)\nconst n = b.length()",
    ("ArrayBuilder", "get"): "const b = ArrayBuilder.new()\nb.push(10)\nconst first = b.get(0)",
    ("ArrayBuilder", "to_array"): "const b = ArrayBuilder.new()\nb.push(10)\nconst arr = b.to_array()",
}


def build_core_model(data, table_docs, root, std_packages):
    meta = builtin_function_meta()
    functions = []
    for raw in data["builtin_functions"]:
        name = raw["name"]
        info = meta[name]
        params = []
        for p in raw["params"]:
            params.append({"name": p["name"], "type": info.get("param_overrides", {}).get(p["name"], p["type"])})
        ret = info.get("return_display", raw["return_type"])
        out = {
            "kind": "builtin",
            "name": name,
            "qualified": name,
            "params": params,
            "return_type": ret,
            "result_tuple": None,
            "signature": make_signature(name, params, ret if "(" not in ret[:2] and ret.startswith(("(", "String", "Pid", "Void")) else ret),
            "doc": info["doc"],
            "doc_zh": info["doc_zh"],
            "delegate": None,
            "delegate_expr": None,
            "body_preview": None,
            "usage": info["usage"],
            "real_examples": [],
            "is_builtin": True,
            "anchor": "builtin-" + slug(name),
        }
        # Cleaner signature display for special return annotations.
        out["signature"] = "%s(%s)" % (name, ", ".join("%s %s" % (p["name"], p["type"]) for p in params))
        out["signature_ret"] = ret
        functions.append(out)

    types = merge_table_docs(core_types(), table_docs)
    for t in types:
        t["anchor"] = "type-" + slug(t["key"])
        t["is_core"] = True
        for m in t["methods"]:
            m["kind"] = "method"
            m["anchor"] = "method-" + slug(t["key"] + "-" + m["name"])
            m["owner"] = t["name"]
            m["qualified"] = "%s.%s" % (t["key"], m["name"])
            m["signature"] = make_signature(m["name"], m["params"], m["return_type"])
            override = CORE_USAGE_OVERRIDES.get((t["key"], m["name"]))
            if override is not None:
                m["usage"] = override
            elif "usage" not in m or not m["usage"]:
                m["usage"] = method_call_usage(t["name"], m)
            m["real_examples"] = []
            m["result_tuple"] = None
            m["doc_zh"] = m.get("doc_zh") or m["doc"]
        for c in t["constructors"]:
            c["anchor"] = "ctor-" + slug(t["key"] + "-" + c["name"])
            c["owner"] = t["name"]
            c["qualified"] = c["name"]
            # Constructor signatures display as calls with a return type badge.
            c["signature"] = "%s(%s)" % (c["name"], ", ".join(p["name"] for p in c["params"]))
            c["signature_ret"] = c["return_type"]
            if c["name"] == "Map.new":
                # signature already contains variadic pair notation; do not append ret twice
                c["signature_ret"] = None
                c["signature"] = "Map.new((key1, value1), (key2, value2), ...) : Map[K, V]"
            c["kind"] = "constructor"
            c.pop("badge_label", None)
            c["is_core_ctor"] = True
            c["call_target"] = c["name"]
            if "usage" not in c or not c["usage"]:
                args, _ = sample_args(c["params"])
                call = c["name"] + "(" + ", ".join(args) + ")"
                if c["name"].startswith("Exception."):
                    c["usage"] = "raise " + call
                elif c["return_type"] == "Void":
                    c["usage"] = call
                else:
                    c["usage"] = "const value = " + call
            if c["name"] == "Map.new":
                c["signature"] = "Map.new((key1, value1), (key2, value2), ...)"
                c["usage"] = 'const m = Map.new(("a", 1), ("b", 2))'
            elif c["name"] == "Byte.from_int64":
                c["usage"] = "const b = Byte.from_int64(65)"
            elif c["name"] == "Atomic.new":
                c["usage"] = "const value = Atomic.new(0)"
            c["real_examples"] = []
            c["result_tuple"] = None
            c["doc_zh"] = c.get("doc_zh") or c["doc"]
        for i, f in enumerate(t["fields"]):
            f.setdefault("doc_zh", f.get("doc"))

    # Map checker names of core types to the core page anchors.
    core_type_link_info = {}
    for t in types:
        key = t["key"]
        core_type_link_info[key] = {"anchor": t["anchor"], "name": t["name"]}

    type_link_info = {}
    # Additional checker scalar type names map to their cards.
    return {
        "functions": functions,
        "types": types,
        "type_link_info": core_type_link_info,
    }


def core_type_aliases():
    return {
        "TcpConn", "TcpListener", "UdpSocket", "Pid", "Ref", "Byte", "Float64",
        "Int64", "Bool", "Char", "String", "Bytes", "R", "P", "Exception",
    }
