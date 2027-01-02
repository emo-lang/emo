"""HTML rendering and search index for the /projects/ API reference."""

import html
import os
import re

import api_pages
from api_model import slug


T = {
    "en": {
        "title": "Project API Reference",
        "lead": "API reference for the reusable packages and project module trees under projects/ — extracted from the compiler AST and checked by Emo_check. Test-only corpus, golden, probe, and standalone demo packages are omitted.",
        "projects": "Projects",
        "packages": "Project packages & module sets",
        "package": "Package",
        "project": "Project",
        "import": "Import",
        "root_modules": "Project root modules (no external package import)",
        "targets": "Targets",
        "summary": "Summary",
        "counts": "functions · methods · types",
        "sections": "Package and module groups",
        "modules": "Modules",
        "back": "All projects",
        "all_projects": "All projects",
        "deps": "Dependencies",
        "source_dir": "Source directory",
        "readme": "README",
        "readme_zh": "中文 README",
        "search_other": "Search core and stdlib API →",
        "usage_ctx_root": "These are project-local modules of the project root package. Snippets show a local call inside the declaring module; sibling modules qualify by module path (for example cron_expr.parse).",
        "import_section": "Import the package from another package that pins it:",
        "sections_count": "groups",
    },
    "zh-CN": {
        "title": "项目 API 参考文档",
        "lead": "projects/ 目录下可复用包与项目模块树的 API 文档——从编译器 AST 提取并经 Emo_check 类型检查。测试专用的 corpus、golden、probe 和独立 demo 工程不混入公开 API。",
        "projects": "项目列表",
        "packages": "项目包与模块集合索引",
        "package": "包名",
        "project": "所属项目",
        "import": "导入方式",
        "root_modules": "项目根模块（不作为外部包 import）",
        "targets": "支持目标",
        "summary": "简介",
        "counts": "个函数 · 个方法 · 个类型",
        "sections": "包与模块分组",
        "modules": "模块",
        "back": "返回项目 API 总览",
        "all_projects": "全部项目",
        "deps": "依赖包",
        "source_dir": "源码目录",
        "readme": "README",
        "readme_zh": "中文 README",
        "search_other": "搜索核心语言与标准库 API →",
        "usage_ctx_root": "以下是该项目根包内部的项目模块。示例展示声明模块内的局部调用；同项目其它模块可通过模块路径（如 cron_expr.parse）限定调用。",
        "import_section": "其它已声明依赖的包通过以下方式导入：",
        "sections_count": "个分组",
    },
}


def zh(lang):
    return lang == "zh-CN"


def t(lang):
    return T[lang]


def projects_href(lang):
    return ("/zh" if zh(lang) else "") + "/projects/"


def project_href(lang, pid):
    return projects_href(lang) + pid + "/"


def _all_types_on_project(project):
    out = []
    for s in project["sections"]:
        for m in s["modules"]:
            for trow in m["structs"] + m["classes"] + m["interfaces"] + m["enums"]:
                out.append(trow)
    return out


def _build_type_map(project, stdlib_model, project_model, lang):
    type_map = api_pages.build_type_href_map(stdlib_model, lang)
    for q, info in project_model["cross_types"].items():
        type_map[q] = project_href(lang, info["project_id"]) + "#" + info["anchor"]
    # Local declarations take precedence with same-page anchors.
    for s in project["sections"]:
        for m in s["modules"]:
            for trow in m["structs"] + m["classes"] + m["interfaces"] + m["enums"]:
                type_map[trow["qualified"]] = "#" + trow["anchor"]
    return type_map


def _build_refs(project, stdlib_model, project_model, lang):
    refs = dict(api_pages.build_global_ref_map(stdlib_model, lang))
    for q, info in project_model["cross_types"].items():
        refs[q] = project_href(lang, info["project_id"]) + "#" + info["anchor"]
    # Local functions/types/methods with same-page anchors.
    fn_counts = {}
    type_counts = {}
    for s in project["sections"]:
        for m in s["modules"]:
            for f in m["functions"]:
                fn_counts[f["name"]] = fn_counts.get(f["name"], 0) + 1
    for trow in _all_types_on_project(project):
        type_counts[trow["name"]] = type_counts.get(trow["name"], 0) + 1
    for s in project["sections"]:
        for m in s["modules"]:
            for f in m["functions"]:
                href = "#" + f["anchor"]
                refs[f["qualified"]] = href
                if fn_counts[f["name"]] == 1:
                    refs[f["name"]] = href
    for trow in _all_types_on_project(project):
        href = "#" + trow["anchor"]
        refs[trow["qualified"]] = href
        if type_counts[trow["name"]] == 1:
            refs[trow["name"]] = href
        for mm in trow.get("methods") or []:
            mhref = "#" + mm["anchor"]
            refs[mm["qualified"]] = mhref
            refs[trow["name"] + "." + mm["name"]] = mhref
    return refs


def _section_type_rows(s):
    rows = []
    for m in s["modules"]:
        for trow in m["structs"] + m["classes"] + m["interfaces"] + m["enums"]:
            rows.append(trow)
    return rows


def _deps_html(s, project_model, stdlib_names, lang):
    out = []
    for dep in s["deps"]:
        if dep in project_model["section_by_name"]:
            info = project_model["section_by_name"][dep]
            url = project_href(lang, info["project_id"]) + "#" + info["anchor"]
            out.append('<a href="%s"><code>%s</code></a>' % (html.escape(url, quote=True), html.escape(dep)))
        elif dep in stdlib_names:
            url = api_pages.pkg_href(lang, dep)
            out.append('<a href="%s"><code>%s</code></a>' % (html.escape(url, quote=True), html.escape(dep)))
        else:
            out.append("<code>%s</code>" % html.escape(dep))
    return " · ".join(out) if out else t(lang)["root_modules"]


def project_sidebar(project_model, current_project, lang):
    tr = t(lang)
    out = [
        '<p class="api-muted" style="padding:0 .5rem;margin:.2rem 0 .5rem"><a href="%s">← %s</a></p>' % (projects_href(lang), tr["back"])
    ]
    if current_project is not None:
        out.append(
            '<div class="api-filter-box"><input class="api-filter-input" type="search" data-api-page-filter placeholder="%s" aria-label="Filter"><p class="api-filter-count"></p></div>'
            % html.escape(api_pages.t(lang)["filter_placeholder"], quote=True)
        )
        out.append('<p class="sidebar-heading">%s</p><ul class="page-toc">' % tr["sections"])
        for s in current_project["sections"]:
            label = s["name"] if not s["is_root_project"] else ("项目根模块" if zh(lang) else "Root modules")
            out.append('<li><a href="#%s">%s</a>' % (s["anchor"], html.escape(label)))
            if len(s["modules"]) > 1:
                out.append('<ul class="page-toc">')
                for m in s["modules"]:
                    out.append('<li><a href="#%s">%s</a></li>' % (m["anchor"], html.escape(m["path"])))
                out.append("</ul>")
            out.append("</li>")
        out.append("</ul>")
        types = []
        for trow in _all_types_on_project(current_project):
            types.append((trow["name"] + trow.get("type_param_str", ""), trow["anchor"]))
        if types:
            out.append('<details class="sidebar-details"><summary>%s (%d)</summary><ul>' % (api_pages.t(lang)["types_label"], len(types)))
            for label, anchor in sorted(types):
                out.append('<li><a class="api-toc-type" href="#%s">%s</a></li>' % (anchor, html.escape(label)))
            out.append("</ul></details>")

    out.append('<details class="sidebar-details"%s><summary>%s (%d)</summary><ul>' % (
        " open" if current_project is None else "", tr["all_projects"], len(project_model["projects"])
    ))
    for p in project_model["projects"]:
        cls = ' class="active"' if current_project and p["id"] == current_project["id"] else ""
        out.append('<li><a%s href="%s">%s</a></li>' % (cls, project_href(lang, p["id"]), html.escape(p["title"])))
    out.append("</ul></details>")
    return "".join(out)


def render_project(project_model, project, stdlib_model, repo, branch, lang):
    tr = t(lang)
    is_zh_lang = zh(lang)
    type_map = _build_type_map(project, stdlib_model, project_model, lang)
    refs = _build_refs(project, stdlib_model, project_model, lang)
    stdlib_names = {p["name"] for p in stdlib_model["packages"]}
    summary = (project["summary_zh"] if is_zh_lang and project["summary_zh"] else project["summary_en"]) or ""

    body = ['<div class="api-hero">']
    body.append('<h1><code>projects/%s</code></h1>' % html.escape(project["id"]))
    body.append('<p class="api-lead">%s</p>' % html.escape(summary))
    targets_html = "".join('<span class="badge badge-target">%s</span>' % html.escape(tg) for tg in project["targets"])
    body.append('<div class="api-meta-row"><div class="api-badges"><span class="badge">%d %s</span>%s</div></div>' % (
        len(project["sections"]), tr["sections_count"], targets_html
    ))
    links = [
        '<a href="%s" target="_blank" rel="noopener noreferrer">%s</a>' % (
            html.escape(api_pages.gh_tree(repo, branch, project["project_dir"]), quote=True), tr["source_dir"]
        )
    ]
    if project["readme_en"]:
        links.append('<a href="%s" target="_blank" rel="noopener noreferrer">%s</a>' % (
            html.escape(api_pages.gh_blob(repo, branch, project["readme_en"]), quote=True), tr["readme"]
        ))
    if project["readme_zh"]:
        links.append('<a href="%s" target="_blank" rel="noopener noreferrer">%s</a>' % (
            html.escape(api_pages.gh_blob(repo, branch, project["readme_zh"]), quote=True), tr["readme_zh"]
        ))
    links.append('<a href="%s">%s</a>' % (api_pages.api_index_href(lang), tr["search_other"]))
    body.append('<p class="api-meta-row">%s</p>' % " · ".join(links))
    body.append('<p class="api-hint">%s</p>' % api_pages.t(lang)["generated_from"])
    body.append("</div>")

    for s in project["sections"]:
        body.append('<section class="api-kind-group">')
        title_html = "<code>%s</code>" % html.escape(s["name"])
        if s["is_root_project"]:
            body.append('<h2 id="%s">%s <span class="api-muted">(%s)</span></h2>' % (s["anchor"], title_html, html.escape(s["dir"])))
            body.append('<p class="api-muted">%s</p>' % tr["usage_ctx_root"])
        else:
            body.append('<h2 id="%s">%s</h2>' % (s["anchor"], title_html))
        body.append('<div class="api-meta-row api-dep-links">%s %s · %s</div>' % (
            api_pages.t(lang)["deps"], _deps_html(s, project_model, stdlib_names, lang),
            " · ".join('<span class="badge badge-target">%s</span>' % html.escape(tg) for tg in s["targets"])
        ))
        if not s["is_root_project"]:
            body.append('<div class="api-meta-row"><span class="api-muted">%s</span></div>' % tr["import_section"])
            body.append(api_pages.code_block('import "%s"' % s["import_name"]))

        for m in s["modules"]:
            body.append('<section class="api-module">')
            body.append('<h3 id="%s">%s <code>%s</code> %s</h3>' % (
                m["anchor"],
                ("模块" if is_zh_lang else "Module"),
                html.escape(m["path"]),
                api_pages.source_link(repo, branch, m["file"], 1, lang, label=os.path.basename(m["file"])),
            ))
            if m.get("doc"):
                body.append('<div class="api-doc-prose">%s</div>' % api_pages.render_md(m["doc"], refs))
            pkg_ctx = {"name": s["import_name"] or ""} if s["import_name"] else None

            cats = [
                ("functions", m["functions"], api_pages.t(lang)["functions"]),
                ("structs", m["structs"], api_pages.t(lang)["structs"]),
                ("classes", m["classes"], api_pages.t(lang)["classes"]),
                ("interfaces", m["interfaces"], api_pages.t(lang)["interfaces"]),
                ("enums", m["enums"], api_pages.t(lang)["enums"]),
                ("constants", m["constants"], api_pages.t(lang)["constants"]),
                ("groups", m["groups"], api_pages.t(lang)["groups"]),
            ]
            for key, vals, label in cats:
                if not vals:
                    continue
                body.append('<div><h4 class="api-cat-heading">%s (%d)</h4>' % (html.escape(label), len(vals)))
                if key == "functions":
                    for f in vals:
                        body.append(api_pages.func_card(f, pkg_ctx, type_map, refs, repo, branch, lang))
                elif key in ("structs", "classes", "interfaces", "enums"):
                    for trow in vals:
                        body.append(api_pages.type_block(trow, type_map, refs, repo, branch, m["file"], pkg_ctx, lang))
                elif key == "constants":
                    rows = ['<table class="api-table"><thead><tr><th>%s</th><th>%s</th><th>%s</th><th>%s</th></tr></thead><tbody>' % (
                        api_pages.t(lang)["param"], api_pages.t(lang)["type_col"], api_pages.t(lang)["value"], api_pages.t(lang)["desc"]
                    )]
                    for c in vals:
                        dhtml = api_pages.render_inline(c.get("doc"), refs) if c.get("doc") else '<span class="api-muted">—</span>'
                        search = api_pages.data_search_attr([c["qualified"], c["type"], c.get("value") or "", c.get("doc") or ""])
                        rows.append(
                            '<tr class="api-entry" id="%s" data-search="%s"><td><code>%s</code> %s</td><td><code>%s</code></td><td><code>%s</code></td><td>%s</td></tr>'
                            % (html.escape(c["anchor"], quote=True), search, html.escape(c["name"]),
                               api_pages.source_link(repo, branch, m["file"], c["line"], lang),
                               api_pages.link_type_html(c["type"], type_map), html.escape(c.get("value") or "—"), dhtml)
                        )
                    rows.append("</tbody></table>")
                    body.append("".join(rows))
                elif key == "groups":
                    for g in vals:
                        body.append('<article class="api-card" id="%s"><h4><code>%s</code></h4>%s' % (
                            g["anchor"], html.escape(g["name"]), api_pages.render_md(g.get("doc"), refs) if g.get("doc") else ""
                        ))
                        for gf in g["functions"]:
                            gf2 = dict(gf)
                            gf2["file"] = m["file"]
                            body.append(api_pages.func_card(gf2, pkg_ctx, type_map, refs, repo, branch, lang))
                        body.append("</article>")
                body.append("</div>")
            body.append("</section>")
        body.append("</section>")
    return "".join(body), project_sidebar(project_model, project, lang)


def render_projects_index(project_model, lang):
    tr = t(lang)
    projects = project_model["projects"]
    body = [
        '<div class="api-hero"><h1>%s</h1>' % tr["title"],
        '<p class="api-lead">%s</p>' % tr["lead"],
        '<div class="api-big-search"><input class="api-search-input" type="search" data-api-global-search placeholder="%s" aria-label="Search project API" autocomplete="off"></div>' % (
            "搜索项目函数、方法、struct、class、enum…" if zh(lang) else "Search project functions, methods, structs, classes, enums…"
        ),
        '<p class="api-hint">%s</p><div class="api-search-results"></div>' % api_pages.t(lang)["search_hint"],
        '<p><a href="%s">%s</a></p>' % (api_pages.api_index_href(lang), tr["search_other"]),
        "</div>",
        '<h2 id="project-list">%s (%d)</h2><div class="api-grid">' % (tr["projects"], len(projects)),
    ]
    for p in projects:
        summary = p["summary_zh"] if (zh(lang) and p["summary_zh"]) else p["summary_en"]
        tg_html = " ".join('<span class="badge badge-target">%s</span>' % html.escape(tg) for tg in p["targets"])
        c = p["counts"]
        if zh(lang):
            stats = "%d 个分组 · %d 个模块 · %d 个函数/方法" % (c["sections"], c["modules"], c["functions"] + c["methods"])
        else:
            stats = "%d groups · %d modules · %d functions/methods" % (c["sections"], c["modules"], c["functions"] + c["methods"])
        body.append(
            '<a class="api-pkg-card" href="%s"><span class="pkg-title">%s</span><div class="api-badges" style="margin:0.2rem 0 0">%s</div><span class="pkg-summary">%s</span><span class="pkg-stats">%s</span></a>'
            % (project_href(lang, p["id"]), html.escape(p["title"]), tg_html, html.escape(summary), html.escape(stats))
        )
    body.append("</div>")

    body.append('<h2 id="package-index">%s</h2>' % tr["packages"])
    rows = ['<table class="api-table"><thead><tr><th>%s</th><th>%s</th><th>%s</th><th>%s</th><th>%s</th></tr></thead><tbody>' % (
        tr["package"], tr["project"], tr["import"], tr["targets"], tr["summary"]
    )]
    for p in projects:
        for s in p["sections"]:
            label = s["name"]
            if s["is_root_project"]:
                label = s["name"] + ("（根模块）" if zh(lang) else " (root modules)")
            imp = ('<code>import "%s"</code>' % html.escape(s["import_name"])) if s["import_name"] else '<span class="api-muted">—</span>'
            tgs = " ".join('<code>%s</code>' % html.escape(x) for x in s["targets"])
            summary = next((m["doc"] for m in s["modules"] if m.get("doc")), "") or p["summary_zh" if zh(lang) and p["summary_zh"] else "summary_en"]
            rows.append('<tr><td><a href="%s#%s"><code>%s</code></a></td><td><a href="%s">%s</a></td><td>%s</td><td>%s</td><td>%s</td></tr>' % (
                project_href(lang, p["id"]), s["anchor"], html.escape(label),
                project_href(lang, p["id"]), html.escape(p["title"]),
                imp, tgs, html.escape(api_pages.plain_summary(summary, 110))
            ))
    rows.append("</tbody></table>")
    body.append("".join(rows))

    side = [
        '<ul class="page-toc"><li><a href="#project-list">%s</a></li><li><a href="#package-index">%s</a></li></ul>' % (tr["projects"], tr["packages"]),
        '<ul class="page-toc">' + "".join('<li><a href="%s">%s</a></li>' % (project_href(lang, p["id"]), html.escape(p["title"])) for p in projects) + "</ul>",
    ]
    return "".join(body), "".join(side)


def build_project_search_index(project_model):
    entries = []

    def add(name, qual, kind, group, summary, en_href, zh_href):
        entries.append([
            name or "", qual or name or "", kind, group or "",
            api_pages.plain_summary(summary or "", 140), en_href, zh_href,
        ])

    for p in project_model["projects"]:
        pid = p["id"]
        en_base = project_href("en", pid)
        zh_base = project_href("zh-CN", pid)
        add(p["title"], p["project_dir"], "project", p["project_dir"], p["summary_en"], en_base, zh_base)
        for s in p["sections"]:
            group = s["name"]
            s_en = en_base + "#" + s["anchor"]
            s_zh = zh_base + "#" + s["anchor"]
            add(s["name"], s["name"], "package", group, "package section", s_en, s_zh)
            for m in s["modules"]:
                for f in m["functions"]:
                    add(f["name"], f["qualified"], "fn", group, f.get("doc"), en_base + "#" + f["anchor"], zh_base + "#" + f["anchor"])
                for trow in m["structs"] + m["classes"] + m["interfaces"] + m["enums"]:
                    en_t = en_base + "#" + trow["anchor"]
                    zh_t = zh_base + "#" + trow["anchor"]
                    add(trow["name"], trow["qualified"], trow["kind"], group, trow.get("doc"), en_t, zh_t)
                    for mm in trow.get("methods") or []:
                        add(mm["name"], mm["qualified"], "method", group, mm.get("doc"), en_base + "#" + mm["anchor"], zh_base + "#" + mm["anchor"])
                    for fld in trow.get("fields") or []:
                        fa = api_pages.field_anchor(trow["qualified"], fld["name"])
                        add(fld["name"], trow["qualified"] + "." + fld["name"], "field", group, fld.get("doc"), en_base + "#" + fa, zh_base + "#" + fa)
                for c in m["constants"]:
                    add(c["name"], c["qualified"], "const", group, c.get("doc"), en_base + "#" + c["anchor"], zh_base + "#" + c["anchor"])
    return entries
