"""HTML rendering for the static Web API reference pages."""

import html
import json
import os
import re

import markdown

from api_model import make_signature, function_usage, sample_value, slug


T = {
    "en": {
        "api_reference": "API Reference",
        "core_api": "Core language",
        "std_packages": "Standard library",
        "packages": "Packages",
        "language_guide": "Language guide",
        "core_types": "Core types & methods",
        "builtins": "Built-in functions",
        "runtime": "The built-in `emo` namespace",
        "raw_memory": "Raw memory builtins (`riscv64`)",
        "gc_memory": "GC heap builtins (`c`, `riscv64`, interpreter)",
        "functions": "Functions",
        "structs": "Structs",
        "classes": "Classes",
        "interfaces": "Interfaces",
        "enums": "Enums",
        "constants": "Constants",
        "groups": "Function groups",
        "methods_on": "Methods on",
        "fields": "Fields",
        "constructor": "Constructor",
        "params": "Parameters",
        "param": "Parameter",
        "type_col": "Type",
        "desc": "Description",
        "no_params": "Takes no parameters.",
        "no_fields": "Declares no instance fields.",
        "returns": "Return type",
        "usage": "Usage",
        "usage_note": "Pattern generated from the exact signature; replace sample arguments and placeholder values with your own.",
        "real_examples": "Real examples in this repository",
        "implementation": "Implementation",
        "delegates_to": "Delegates to",
        "source": "source",
        "guide_link": "Usage guide",
        "api_guide_note": "Prose guide with end-to-end examples:",
        "version": "Version",
        "targets": "Targets",
        "deps": "Dependencies",
        "none_deps": "None (self-contained)",
        "providers": "Functions and methods returning this type",
        "more": "more",
        "members": "Members",
        "member": "Member",
        "value": "Initializer",
        "filter_placeholder": "Filter symbols…",
        "global_filter_placeholder": "Filter packages by name, summary, or target (e.g. json, wasm, crypto)…",
        "search_placeholder": "Search all functions, methods, structs, classes, enums…",
        "search_hint": "Press / to focus search · click any result to jump to its signature, parameters, return type, and usage.",
        "search_all_link": "Search across every package →",
        "filter_on_page": "Filter on this page",
        "all_packages": "All packages",
        "module": "Module",
        "root_module": "Package entry module",
        "struct_note": "Immutable value type: fields cannot be assigned after construction, equality is structural, and transforming methods return values.",
        "class_note": "Mutable reference type: fields are writable on the instance and equality compares object identity. Use `P.none` for optional references (`Class?`).",
        "interface_note": "Structural contract: any struct or class providing these methods satisfies the interface automatically (no `implements` clause).",
        "enum_note": "Closed set of members. Match exhaustively with `case` or access a member as `EnumName.member`.",
        "macro_note": "Macro (`// #macro`): runs at compile time and is erased after expansion.",
        "foreign_note": "Foreign definition: bound to a native C symbol through the C ABI on targets with native linking.",
        "result_tuple_note": "Returns `(R.ok, value)` on success and `(R.error, reason)` on failure (`reason` is a `String`). Match both arms with `case`.",
        "source_comment_en": "source comment (EN)",
        "generated_from": "Signatures, field types, parameter types, and return types are extracted from the compiler AST and checked by Emo_check; source links point to the exact declaration line.",
        "no_params_short": "None",
        "entries_found": "matching entries",
        "types_label": "Types",
        "stateless_init": "Declares no `init`; `Type.new()` takes no arguments.",
        "ctor_params_desc_from_field": "Same as the field of the same name.",
        "binding_door_note": "Low-level runtime door. Prefer the corresponding standard-library package wrapper where one exists; target support follows the wrapper's target list.",
        "raw_mem_note": "Admitted only on `riscv64`, where the program owns the address space; referencing them on hosted targets is refused at compile time (E4028). See docs/raw-memory.md.",
        "gc_mem_note": "Admitted on `c`, `riscv64`, and the interpreter (`interpreter` run target). See docs/gc-heap.md.",
        "view_all": "View",
        "counts_functions": "functions",
        "counts_methods": "methods",
        "counts_types": "types",
        "core_cards": {
            "builtins": ("Built-in functions", "Functions every program can call without any import or dependency pin."),
            "types": ("Core types, containers, and handles", "Strings, numbers, Bytes, Array, Map, List, ArrayBuilder, Box, Atomic, Tuple, R, P, Exception, and socket handles."),
            "runtime": ("The `emo` namespace", "Exact signatures for the compiler's built-in runtime doors, plus the standard-library packages that wrap them."),
            "memory": ("Memory and GC builtins", "Target-gated raw memory (`riscv64`) and collector heap accessors (`c`, `riscv64`, interpreter)."),
        },
    },
    "zh-CN": {
        "api_reference": "API 参考文档",
        "core_api": "核心语言",
        "std_packages": "标准库",
        "packages": "包列表",
        "language_guide": "语言指南",
        "core_types": "核心类型与方法",
        "builtins": "内建函数",
        "runtime": "内置 `emo` 命名空间",
        "raw_memory": "原始内存内建（`riscv64`）",
        "gc_memory": "GC 堆内建（`c`、`riscv64`、解释器）",
        "functions": "函数",
        "structs": "Structs（结构体）",
        "classes": "Classes（类）",
        "interfaces": "Interfaces（接口）",
        "enums": "Enums（枚举）",
        "constants": "常量",
        "groups": "函数组",
        "methods_on": "方法 ·",
        "fields": "字段",
        "constructor": "构造器",
        "params": "参数",
        "param": "参数名",
        "type_col": "类型",
        "desc": "说明",
        "no_params": "无参数。",
        "no_fields": "没有实例字段。",
        "returns": "返回值类型",
        "usage": "用法示例",
        "usage_note": "按精确签名生成的调用模式；请把示例参数和占位变量替换为实际值。",
        "real_examples": "仓库中的真实调用示例",
        "implementation": "实现摘要",
        "delegates_to": "委托给",
        "source": "源码",
        "guide_link": "使用指南",
        "api_guide_note": "带完整示例的文字指南：",
        "version": "版本",
        "targets": "支持目标",
        "deps": "依赖包",
        "none_deps": "无（自包含）",
        "providers": "返回此类型的函数与方法",
        "more": "个更多",
        "members": "枚举成员",
        "member": "成员",
        "value": "初始值",
        "filter_placeholder": "过滤符号或类型…",
        "global_filter_placeholder": "按名称、简介或目标平台过滤包（如 json、wasm、crypto）…",
        "search_placeholder": "搜索所有函数、方法、struct、class、enum…",
        "search_hint": "按 / 聚焦搜索框 · 点击结果跳转到签名、参数类型、返回值类型和用法示例。",
        "search_all_link": "跨全部包搜索 →",
        "filter_on_page": "本页过滤",
        "all_packages": "全部包",
        "module": "模块",
        "root_module": "包入口模块",
        "struct_note": "不可变值类型：构造后字段不能赋值，相等按结构比较，转换方法返回新值。",
        "class_note": "可变引用类型：实例字段可写，`==` 比较对象身份。可选引用（`Class?`）用 `P.none` 表示空值。",
        "interface_note": "结构化契约：任何 struct 或 class 只要具备这些方法就自动满足接口（无需 `implements` 子句）。",
        "enum_note": "封闭的枚举值集合：用 `case` 做穷尽匹配，或用 `EnumName.member` 访问成员。",
        "macro_note": "宏（`// #macro`）：在编译期运行，展开后从程序中移除。",
        "foreign_note": "外部函数定义（foreign def）：在支持原生链接的目标上通过 C ABI 绑定 C 符号。",
        "result_tuple_note": "成功返回 `(R.ok, value)`，失败返回 `(R.error, reason)`（`reason` 是 `String`）。用 `case` 同时匹配两个分支。",
        "source_comment_en": "源码注释（英文）",
        "generated_from": "签名、字段类型、参数类型和返回值类型均由编译器 AST 提取并经 Emo_check 类型检查确认；源码链接指向声明所在行。",
        "no_params_short": "无",
        "entries_found": "个匹配项",
        "types_label": "类型",
        "stateless_init": "未声明 `init`；`Type.new()` 不接受参数。",
        "ctor_params_desc_from_field": "与同名结构字段相同。",
        "binding_door_note": "底层运行时门。存在对应标准库包装函数时优先使用公开包 API；目标平台支持范围以包装包声明的 targets 为准。",
        "raw_mem_note": "仅在 `riscv64` 目标放行（程序自己管理地址空间）；在托管目标引用会在编译期被拒绝（E4028）。详见 docs/raw-memory.md。",
        "gc_mem_note": "在 `c`、`riscv64` 和解释器（`interpreter`）目标放行。详见 docs/gc-heap.md。",
        "view_all": "查看",
        "counts_functions": "个函数",
        "counts_methods": "个方法",
        "counts_types": "个类型",
        "core_cards": {
            "builtins": ("内建函数", "无需 import 或依赖声明即可直接调用的函数。"),
            "types": ("核心类型、容器与句柄", "字符串、数值、Bytes、Array、Map、List、ArrayBuilder、Box、Atomic、元组、R、P、Exception 和套接字句柄。"),
            "runtime": ("`emo` 命名空间", "编译器内置运行时门的精确签名，以及包装这些门的标准库包。"),
            "memory": ("内存与 GC 内建", "按目标平台放行的原始内存（`riscv64`）与收集器堆访问接口（`c`、`riscv64`、解释器）。"),
        },
    },
}

KIND_BADGES = {
    "en": {
        "def": "def", "foreign": "foreign def", "method": "method",
        "struct": "struct", "class": "class", "interface": "interface",
        "enum": "enum", "builtin": "builtin", "field": "field", "package": "package", "constructor": "constructor",
    },
    "zh-CN": {
        "def": "函数", "foreign": "foreign", "method": "方法",
        "struct": "struct", "class": "class", "interface": "interface",
        "enum": "enum", "builtin": "内建", "field": "字段", "package": "包", "constructor": "构造器",
    },
}

API_STYLE = r"""
/* ---- API reference ---- */
html:has(.api-content) { scroll-behavior: auto; }
.content.api-content { width: 100%; min-width: 0; max-width: 1080px; margin: 0 auto; }
@media (max-width: 900px) {
  html:has(.api-content) .page { grid-template-columns: minmax(0, 1fr); }
}
.sidebar-sections a.active { font-weight: 600; }
.api-filter-box { margin: 0 0 0.9rem 0; padding: 0 0.35rem; }
.api-filter-input, .api-search-input {
  width: 100%; padding: 0.5rem 0.7rem; font: inherit; font-size: 0.85rem;
  color: var(--text); background: var(--bg); border: 1px solid var(--line);
  border-radius: 6px; outline: none;
}
.api-filter-input:focus, .api-search-input:focus { border-color: var(--accent); box-shadow: 0 0 0 2px var(--accent-dim); }
.api-filter-count { font-size: 0.72rem; color: var(--dim); margin: 0.35rem 0 0; min-height: 1em; }
.sidebar-details { margin: 0.5rem 0 0; }
.sidebar-details summary { cursor: pointer; color: var(--dim); font-size: 0.78rem; padding: 0.2rem 0.6rem; }
.sidebar-details ul { list-style: none; padding: 0.2rem 0 0 0.5rem; margin: 0; max-height: 22rem; overflow-y: auto; }
.sidebar-details li { margin: 0; }
.sidebar-details a { display: block; padding: 0.15rem 0.55rem; font-size: 0.74rem; color: var(--dim); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.sidebar-details a:hover, .sidebar-details a.active { color: var(--accent); text-decoration: none; }
.api-hero { padding: 0.25rem 0 1rem; }
.api-hero h1 { margin-bottom: 0.5rem; }
.api-lead { font-size: 0.95rem; color: var(--dim); max-width: 50rem; }
.api-big-search { margin: 1.2rem 0 0.4rem; position: relative; }
.api-big-search .api-search-input { font-size: 1rem; padding: 0.8rem 1rem; background: var(--panel); }
.api-search-results { margin: 0.6rem 0 1.4rem; border: 1px solid var(--line); border-radius: 8px; overflow: hidden; }
.api-search-results:empty { display: none; }
.api-search-hit { display: flex; align-items: baseline; gap: 0.65rem; padding: 0.55rem 0.85rem; border-bottom: 1px solid var(--line); color: var(--text); }
.api-search-hit:last-child { border-bottom: none; }
.api-search-hit:hover { background: var(--panel); text-decoration: none; }
.api-search-hit code { background: none; padding: 0; color: var(--text); font-weight: 600; flex-shrink: 0; }
.api-search-hit .hit-kind { font-size: 0.68rem; color: var(--accent); border: 1px solid var(--accent-dim); border-radius: 4px; padding: 0 0.35rem; white-space: nowrap; }
.api-search-hit .hit-summary { color: var(--dim); font-size: 0.76rem; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; min-width: 0; }
.api-hint { color: var(--dim); font-size: 0.78rem; margin: 0.4rem 0 1rem; }
.api-grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(250px, 1fr)); gap: 0.85rem; margin: 1rem 0 1.6rem; }
.api-pkg-card { display: flex; flex-direction: column; border: 1px solid var(--line); border-radius: 8px; padding: 0.9rem 1rem; background: var(--bg); transition: border-color 120ms; }
.api-pkg-card:hover { border-color: var(--accent); text-decoration: none; }
.api-pkg-card .pkg-title { font-family: var(--mono); font-weight: 700; font-size: 0.98rem; color: var(--text); }
.api-pkg-card .pkg-summary { color: var(--dim); font-size: 0.78rem; line-height: 1.5; margin: 0.45rem 0 0.6rem; flex: 1; }
.api-pkg-card .pkg-stats { color: var(--dim); font-size: 0.7rem; }
.api-badges { display: inline-flex; flex-wrap: wrap; align-items: center; gap: 0.35rem; margin-left: 0.2rem; vertical-align: middle; }
.badge { display: inline-block; font-family: var(--sans); font-size: 0.66rem; font-weight: 600; line-height: 1.5; padding: 0.05rem 0.42rem; border-radius: 4px; background: var(--panel); color: var(--dim); border: 1px solid var(--line); white-space: nowrap; }
.badge-struct { color: var(--accent); border-color: var(--accent-dim); background: var(--out-bg); }
.badge-class { color: #7c5cfc; border-color: rgba(124, 92, 252, 0.3); }
.badge-target { font-family: var(--mono); font-weight: 500; }
.badge-note { font-weight: 400; }
.api-meta-row { display: flex; flex-wrap: wrap; align-items: center; gap: 0.5rem; margin: 0.4rem 0 0.8rem; color: var(--dim); font-size: 0.78rem; }
.api-meta-row code { font-size: 0.78rem; }
.api-card { border: 1px solid var(--line); border-radius: 8px; padding: 1rem 1.2rem; margin: 0.9rem 0; background: var(--bg); scroll-margin-top: calc(var(--navbar-h) + 1rem); }
.api-card[hidden], .api-type-block[hidden], .api-kind-group[hidden] { display: none !important; }
.api-card-head { display: flex; flex-wrap: wrap; align-items: baseline; justify-content: space-between; gap: 0.5rem; margin-bottom: 0.45rem; }
.api-card h4 { margin: 0; font-size: 1rem; font-weight: 600; font-family: var(--mono); scroll-margin-top: calc(var(--navbar-h) + 1rem); overflow-wrap: anywhere; }
.api-card h4 .owner-name { color: var(--dim); font-weight: 500; }
.api-type-head h3, .api-type-card h4 { font-size: 1.08rem; }
.api-signature { margin: 0.55rem 0 0.75rem; padding: 0.65rem 0.85rem; background: var(--sunk); border: 1px solid var(--line); border-left: 3px solid var(--accent); border-radius: 6px; overflow-x: auto; font-family: var(--mono); font-size: 0.8rem; line-height: 1.6; white-space: pre; color: var(--code-text); }
.type-ref { color: var(--accent); text-decoration: none; font-weight: 500; }
.type-ref:hover { text-decoration: underline; }
.api-return { margin: 0.55rem 0; font-size: 0.86rem; }
.api-return .ret-label { font-weight: 600; color: var(--strong); margin-right: 0.45rem; }
.api-return-note { display: block; color: var(--dim); font-size: 0.78rem; margin-top: 0.25rem; }
.api-table { font-size: 0.8rem; }
.api-table code { white-space: nowrap; }
.api-table td p { margin: 0.1rem 0; }
.api-muted { color: var(--dim); font-size: 0.8rem; }
.api-usage-title { font-size: 0.76rem; font-weight: 600; color: var(--dim); text-transform: uppercase; letter-spacing: 0.04em; margin: 0.85rem 0 0.25rem; }
.api-card pre { margin: 0.45rem 0 0.2rem; }
.api-subtle-block { border-left: 2px solid var(--line); padding-left: 0.9rem; margin: 0.9rem 0; }
.api-methods-heading { margin: 1.3rem 0 0.4rem; font-size: 0.95rem; font-weight: 600; color: var(--dim); }
.api-cat-heading { margin: 1.35rem 0 0.5rem; font-size: 1.08rem; font-weight: 600; }
.api-dep-links a { margin-right: 0.35rem; }
.api-kind-group { margin-bottom: 1.8rem; }
.api-kind-group > h3 { scroll-margin-top: calc(var(--navbar-h) + 0.8rem); }
.api-type-block { margin-bottom: 1.5rem; }
.api-module-head { margin-top: 2.4rem; padding-top: 0.8rem; border-top: 2px solid var(--line); }
.api-module-head:first-of-type { border-top: none; }
details.real-examples { margin: 0.6rem 0 0.2rem; font-size: 0.8rem; }
details.real-examples summary { cursor: pointer; color: var(--accent); font-weight: 500; }
details.real-examples .ex-source { font-size: 0.72rem; color: var(--dim); margin: 0.6rem 0 0.2rem; }
details.api-doc-notes { margin: 0.5rem 0; }
details.api-doc-notes summary { cursor: pointer; color: var(--accent); font-size: 0.8rem; }
.api-doc-prose { font-size: 0.86rem; line-height: 1.65; }
.api-doc-prose p { margin: 0.45rem 0; }
.api-doc-prose ul, .api-doc-prose ol { margin: 0.4rem 0; }
.api-providers { font-size: 0.78rem; color: var(--dim); margin: 0.6rem 0; line-height: 1.8; }
.api-providers a { font-family: var(--mono); font-size: 0.74rem; margin-right: 0.35rem; }
.api-source-link { font-size: 0.72rem; color: var(--dim); white-space: nowrap; font-weight: 400; font-family: var(--sans); }
.api-source-link:hover { color: var(--accent); }
.page-toc .api-toc-type { font-family: var(--mono); font-size: 0.73rem; }
@media (max-width: 900px) {
  .api-grid { grid-template-columns: 1fr; }
  .api-search-hit .hit-summary { display: none; }
}
"""

API_SCRIPT = r"""
(function () {
  var lang = document.documentElement.lang === 'zh-CN' ? 'zh' : 'en';
  function normalize(s) { return (s || '').toLowerCase(); }

  document.querySelectorAll('[data-api-page-filter]').forEach(function (input) {
    var countEl = input.parentElement.querySelector('.api-filter-count');
    var cards = Array.prototype.slice.call(document.querySelectorAll('.api-entry'));
    var groups = Array.prototype.slice.call(document.querySelectorAll('.api-type-block, .api-kind-group'));
    function apply() {
      var q = normalize(input.value.trim());
      var shown = 0;
      cards.forEach(function (card) {
        var hay = card.getAttribute('data-search') || normalize(card.textContent);
        var ok = !q || q.split(/\s+/).every(function (w) { return hay.indexOf(w) !== -1; });
        card.hidden = !ok;
        if (ok) shown++;
      });
      groups.forEach(function (g) {
        var items = g.querySelectorAll('.api-entry');
        var any = false;
        for (var i = 0; i < items.length; i++) {
          if (!items[i].hidden) { any = true; break; }
        }
        g.hidden = !any;
      });
      if (countEl) countEl.textContent = q ? (shown + ' ' + (lang === 'zh' ? '个匹配项' : 'matching entries')) : '';
    }
    input.addEventListener('input', apply);
  });

  document.querySelectorAll('[data-api-package-filter]').forEach(function (input) {
    var cards = Array.prototype.slice.call(document.querySelectorAll('[data-pkg-card]'));
    function apply() {
      var q = normalize(input.value.trim());
      cards.forEach(function (card) {
        var hay = normalize(card.getAttribute('data-pkg-search') || '');
        card.hidden = !(q.split(/\s+/).every(function (w) { return hay.indexOf(w) !== -1; }));
      });
    }
    input.addEventListener('input', apply);
  });

  var index = window.EMO_API_INDEX || [];
  document.querySelectorAll('[data-api-global-search]').forEach(function (input) {
    var results = document.querySelector('.api-search-results');
    var items = [];
    var active = -1;
    function clearActive() {
      items.forEach(function (a) { a.style.background = ''; });
      active = -1;
    }
    function render() {
      if (!results) return;
      var q = normalize(input.value.trim());
      results.textContent = '';
      items = [];
      active = -1;
      if (!q) return;
      var words = q.split(/\s+/).filter(Boolean);
      var scored = [];
      for (var i = 0; i < index.length; i++) {
        var e = index[i];
        var hay = normalize(e[0] + ' ' + e[1] + ' ' + e[3] + ' ' + e[2]);
        var ok = true;
        for (var w = 0; w < words.length; w++) {
          if (hay.indexOf(words[w]) === -1) { ok = false; break; }
        }
        if (!ok) continue;
        var name = normalize(e[0]);
        var score = 10;
        if (name === q || normalize(e[1]) === q) score = 0;
        else if (name.indexOf(q) === 0) score = 2;
        else if (normalize(e[1]).indexOf(q) === 0) score = 3;
        else if (name.indexOf(q) !== -1) score = 5;
        scored.push([score, e]);
        if (scored.length > 400) break;
      }
      scored.sort(function (a, b) { return a[0] - b[0] || a[1][0].length - b[1][0].length; });
      scored.slice(0, 60).forEach(function (pair) {
        var e = pair[1];
        var a = document.createElement('a');
        a.className = 'api-search-hit';
        a.href = (lang === 'zh' && e[6]) ? e[6] : e[5];
        var code = document.createElement('code');
        code.textContent = e[1] || e[0];
        var kind = document.createElement('span');
        kind.className = 'hit-kind';
        kind.textContent = e[2];
        a.appendChild(code);
        a.appendChild(kind);
        if (e[4]) {
          var sum = document.createElement('span');
          sum.className = 'hit-summary';
          sum.textContent = e[4];
          a.appendChild(sum);
        }
        results.appendChild(a);
        items.push(a);
      });
    }
    input.addEventListener('input', render);
    input.addEventListener('keydown', function (ev) {
      if (!items.length) return;
      if (ev.key === 'ArrowDown' || ev.key === 'ArrowUp') {
        ev.preventDefault();
        clearActive();
        active = ev.key === 'ArrowDown' ? (active + 1) % items.length : (active <= 0 ? items.length - 1 : active - 1);
        items[active].style.background = 'var(--panel)';
        items[active].scrollIntoView({ block: 'nearest' });
      } else if (ev.key === 'Enter') {
        ev.preventDefault();
        window.location.href = items[Math.max(0, active)].href;
      }
    });
  });

  document.addEventListener('keydown', function (ev) {
    if (ev.key !== '/' || ev.ctrlKey || ev.metaKey || ev.altKey) return;
    var tag = (document.activeElement && document.activeElement.tagName) || '';
    if (tag === 'INPUT' || tag === 'TEXTAREA') return;
    var box = document.querySelector('[data-api-global-search]') || document.querySelector('[data-api-page-filter]');
    if (box) { ev.preventDefault(); box.focus(); }
  });
})();
"""


_MD = markdown.Markdown(extensions=["fenced_code", "tables", "sane_lists"])
TYPE_TOKEN_RE = re.compile(r"[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*")


def t(lang):
    return T[lang]


def kb(lang):
    return KIND_BADGES[lang]


def is_zh(lang):
    return lang == "zh-CN"


def api_prefix(lang):
    return "/zh" if is_zh(lang) else ""


def pkg_href(lang, pkg):
    return api_prefix(lang) + "/api/%s/" % pkg


def core_href(lang):
    return api_prefix(lang) + "/api/core/"


def api_index_href(lang):
    return api_prefix(lang) + "/api/"


def guide_pkg_href(lang, pkg):
    return api_prefix(lang) + "/stdlib/%s/" % pkg


def doc_href_local(lang, href):
    if not href:
        return None
    return api_prefix(lang) + href


def gh_blob(repo, branch, path, line=None):
    url = "%s/blob/%s/%s" % (repo.rstrip("/"), branch, path)
    if line and line > 0:
        url += "#L%d" % line
    return url


def gh_tree(repo, branch, path):
    return "%s/tree/%s/%s" % (repo.rstrip("/"), branch, path)


def plain_summary(text, limit=190):
    s = re.sub(r"`([^`]+)`", r"\1", text or "")
    s = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", s)
    s = re.sub(r"\s+", " ", s).strip()
    if len(s) > limit:
        s = s[: limit - 1].rsplit(" ", 1)[0] + "…"
    return s


def link_code_refs(rendered_html, refs):
    if not refs:
        return rendered_html
    parts = re.split(r"(<pre>.*?</pre>)", rendered_html, flags=re.S)

    def repl(m):
        inner = m.group(1)
        raw = html.unescape(inner)
        href = refs.get(raw)
        if not href:
            return m.group(0)
        return '<a class="doc-ref" href="%s"><code>%s</code></a>' % (
            html.escape(href, quote=True), inner
        )

    out = []
    for i, part in enumerate(parts):
        if i % 2 == 1:
            out.append(part)
        else:
            out.append(re.sub(r"<code>([^<]+)</code>", repl, part))
    return "".join(out)


def render_md(text, refs=None):
    if not text:
        return ""
    _MD.reset()
    out = _MD.convert(text)
    return link_code_refs(out, refs)


def render_inline(text, refs=None):
    if not text:
        return ""
    out = render_md(text, refs).strip()
    m = re.match(r"^<p>(.*)</p>$", out, flags=re.S)
    if m and "</p>" not in m.group(1):
        out = m.group(1)
    return out


def link_type_html(type_str, type_href_map):
    s = type_str or ""
    out = []
    last = 0
    for m in TYPE_TOKEN_RE.finditer(s):
        out.append(html.escape(s[last:m.start()]))
        tok = m.group(0)
        href = type_href_map.get(tok)
        if tok == "P.none" and "P" in type_href_map:
            href = type_href_map["P"]
        if href:
            out.append('<a class="type-ref" href="%s">%s</a>' % (html.escape(href, quote=True), html.escape(tok)))
        else:
            out.append(html.escape(tok))
        last = m.end()
    out.append(html.escape(s[last:]))
    return "".join(out)


def build_type_href_map(model, lang):
    out = {}
    for q, info in model["type_link_info"].items():
        out[q] = pkg_href(lang, info["pkg"]) + "#" + info["anchor"]
    for key, info in model["core_type_link_info"].items():
        out[key] = core_href(lang) + "#" + info["anchor"]
    return out


def build_global_ref_map(model, lang):
    refs = {}
    for q, info in model["type_link_info"].items():
        refs[q] = pkg_href(lang, info["pkg"]) + "#" + info["anchor"]
    for key, info in model["core_type_link_info"].items():
        refs.setdefault(key, core_href(lang) + "#" + info["anchor"])
    for pkg in model["packages"]:
        for m in pkg["modules"]:
            for f in m["functions"]:
                refs[f["qualified"]] = pkg_href(lang, pkg["name"]) + "#" + f["anchor"]
    for f in model["core"]["functions"]:
        refs[f["qualified"]] = core_href(lang) + "#" + f["anchor"]
    return refs


def source_link(repo, branch, path, line, lang, label=None):
    if not path:
        return ""
    url = gh_blob(repo, branch, path, line)
    text = label or ("%s" % (("L%d" % line) if line else t(lang)["source"]))
    return '<a class="api-source-link" href="%s" target="_blank" rel="noopener noreferrer">%s</a>' % (
        html.escape(url, quote=True), html.escape(text)
    )


def data_search_attr(parts):
    text = " ".join(str(p) for p in parts if p).lower()
    return html.escape(text[:2500], quote=True)


def return_block(f, type_map, lang):
    ret = f.get("return_type", "Void")
    rt = f.get("result_tuple")
    notes = []
    if isinstance(rt, list) and len(rt) == 1:
        notes.append(render_inline(t(lang)["result_tuple_note"]))
    out = [
        '<div class="api-return"><span class="ret-label">%s</span>' % t(lang)["returns"],
        '<code class="type-code">%s</code>' % link_type_html(ret, type_map),
    ]
    if notes:
        out.append('<span class="api-return-note">%s</span>' % " ".join(notes))
    out.append("</div>")
    return "".join(out)


def params_table(f, type_map, refs, lang, field_fallback=None):
    ps = f.get("params") or []
    if not ps:
        return '<p class="api-muted">%s</p>' % t(lang)["no_params"]
    field_docs = {}
    if field_fallback:
        for fld in field_fallback:
            fd = fld.get("doc")
            field_docs[fld["name"]] = fd
    doc = f.get("doc_zh") if is_zh(lang) and f.get("doc_zh") else f.get("doc")
    from api_model import param_description
    rows = ['<table class="api-table"><thead><tr><th>%s</th><th>%s</th><th>%s</th></tr></thead><tbody>' % (
        t(lang)["param"], t(lang)["type_col"], t(lang)["desc"]
    )]
    for p in ps:
        pd = param_description(doc, p["name"], [x["name"] for x in ps])
        if not pd and field_fallback and p["name"] in field_docs and field_docs[p["name"]]:
            pd = field_docs[p["name"]]
        if not pd and f.get("is_core_ctor") and field_fallback:
            pd = t(lang)["ctor_params_desc_from_field"]
        desc_html = render_inline(pd, refs) if pd else '<span class="api-muted">—</span>'
        rows.append("<tr><td><code>%s</code></td><td><code>%s</code></td><td>%s</td></tr>" % (
            html.escape(p["name"]), link_type_html(p["type"], type_map), desc_html
        ))
    rows.append("</tbody></table>")
    return "".join(rows)


def code_block(code):
    return '<pre><code class="language-emo">%s</code></pre>' % html.escape(code.strip("\n"))


def real_examples_block(examples, repo, branch, lang):
    if not examples:
        return ""
    labels = t(lang)["real_examples"]
    out = ['<details class="real-examples"><summary>%s (%d)</summary>' % (labels, len(examples))]
    for ex in examples:
        out.append('<div class="ex-source"><a href="%s" target="_blank" rel="noopener noreferrer">%s</a> · %s</div>' % (
            html.escape(gh_blob(repo, branch, ex["file"], ex["line"]), quote=True),
            html.escape(ex["file"]),
            html.escape(ex["label"]),
        ))
        out.append(code_block(ex["code"]))
    out.append("</details>")
    return "".join(out)


def delegate_html(f, pkg, lang, refs):
    if f.get("doc"):
        doc = f.get("doc_zh") if is_zh(lang) and f.get("doc_zh") else f.get("doc")
        label = '<span class="badge badge-note">%s</span> ' % t(lang)["source_comment_en"] if (is_zh(lang) and not f.get("doc_zh") and not f.get("is_core")) else ""
        return '<div class="api-doc-prose">%s%s</div>' % (label, render_md(doc, refs))
    delegate = f.get("delegate")
    if delegate:
        link = refs.get(delegate)
        target = '<a href="%s"><code>%s</code></a>' % (html.escape(link, quote=True), html.escape(delegate)) if link else "<code>%s</code>" % html.escape(delegate)
        expr = f.get("delegate_expr")
        extra = " — <code>%s</code>" % html.escape(expr) if expr and len(expr) <= 160 else ""
        return '<p class="api-muted">%s: %s%s</p>' % (t(lang)["delegates_to"], target, extra)
    preview = f.get("body_preview")
    if preview and "\n" not in preview:
        return '<p class="api-muted">%s: <code>%s</code></p>' % (t(lang)["implementation"], html.escape(preview))
    return ""


def usage_block(f, lang):
    usage = f.get("usage")
    if not usage:
        return ""
    return '<div class="api-usage"><div class="api-usage-title">%s</div>%s</div>' % (t(lang)["usage"], code_block(usage))


def func_card(f, pkg, type_map, refs, repo, branch, lang, extra_badges=None):
    kind = f.get("kind", "def")
    badge_text = f.get("badge_label") or kb(lang).get(kind, kind)
    badge_cls = "badge-struct" if kind == "struct" else ("badge-class" if kind == "class" else "")
    badges = ['<span class="badge %s">%s</span>' % (badge_cls, badge_text)]
    if extra_badges:
        badges.extend(extra_badges)
    if f.get("is_macro"):
        badges.append('<span class="badge badge-target">macro</span>')
    owner = f.get("owner")
    heading_name = f["name"]
    title_html = ('<span class="owner-name">%s.</span>%s' % (html.escape(owner), html.escape(heading_name))) if owner else html.escape(heading_name)
    sig = f.get("signature") or make_signature(f["name"], f.get("params", []), f.get("return_type", "Void"))
    if f.get("signature_ret"):
        sig += " " + f["signature_ret"]

    parts = [f["qualified"], heading_name, owner or "", f.get("return_type", ""), f.get("doc") or ""]
    for p in f.get("params", []):
        parts.extend([p["name"], p["type"]])
    src = source_link(repo, branch, f.get("file"), f.get("line"), lang)
    head = [
        '<article class="api-card api-entry" id="%s" data-search="%s">' % (html.escape(f["anchor"], quote=True), data_search_attr(parts)),
        '<div class="api-card-head"><h4>%s</h4><div><div class="api-badges">%s</div> %s</div></div>' % (
            title_html, "".join(badges), src
        ),
        '<div class="api-signature"><code>%s</code></div>' % link_type_html(sig, type_map),
    ]
    if f.get("is_macro"):
        head.append('<p class="api-muted">%s</p>' % t(lang)["macro_note"])
    elif kind == "foreign":
        head.append('<p class="api-muted">%s</p>' % t(lang)["foreign_note"])
    dhtml = delegate_html(f, pkg, lang, refs)
    if dhtml:
        head.append(dhtml)
    head.append(return_block(f, type_map, lang))
    head.append(params_table(f, type_map, refs, lang, f.get("field_fallback")))
    head.append(usage_block(f, lang))
    head.append(real_examples_block(f.get("real_examples"), repo, branch, lang))
    head.append(f.get("extra_html") or "")
    head.append("</article>")
    return "".join(head)


def field_anchor(type_q, fname):
    return "field-" + slug(type_q + "." + fname)


def type_display_full(trow):
    return trow["name"] + trow.get("type_param_str", "")


def fields_table(trow, type_map, repo, branch, file, lang):
    fields = trow.get("fields") or []
    if not fields:
        return '<p class="api-muted">%s</p>' % t(lang)["no_fields"]
    is_core = trow.get("is_core")
    rows = [
        '<table class="api-table"><thead><tr><th>%s</th><th>%s</th><th>%s</th></tr></thead><tbody>'
        % (t(lang)["field"] if "field" in t(lang) else ("字段" if is_zh(lang) else "Field"), t(lang)["type_col"], t(lang)["desc"])
    ]
    for fld in fields:
        fd = fld.get("doc_zh") if is_zh(lang) and fld.get("doc_zh") else fld.get("doc")
        fid = field_anchor(trow.get("qualified", trow["name"]), fld["name"])
        src = "" if is_core else source_link(repo, branch, file, fld.get("line"), lang)
        desc_html = render_inline(fd, None) if fd else '<span class="api-muted">—</span>'
        rows.append(
            '<tr id="%s"><td><code>%s</code> %s</td><td><code>%s</code></td><td>%s</td></tr>'
            % (html.escape(fid, quote=True), html.escape(fld["name"]), src, link_type_html(fld["type"], type_map), desc_html)
        )
    rows.append("</tbody></table>")
    return "".join(rows)


def doc_prose_for_type(trow, refs, lang):
    doc = trow.get("doc_zh") if is_zh(lang) and trow.get("doc_zh") else trow.get("doc")
    if not doc:
        return ""
    label = ""
    if is_zh(lang) and not trow.get("doc_zh") and not trow.get("is_core"):
        label = '<span class="badge badge-note">%s</span> ' % t(lang)["source_comment_en"]
    return '<div class="api-doc-prose">%s%s</div>' % (label, render_md(doc, refs))


def type_card(trow, type_map, refs, repo, branch, file, pkg, lang):
    is_core = trow.get("is_core")
    kind = trow.get("kind", "struct")
    kind_label = kb(lang).get(kind, kind if is_core else kind)
    if is_core:
        kind_label = "type" if kind not in ("enum", "struct") else kind_label
        if kind == "enum":
            kind_label = kb(lang)["enum"]
    badge_cls = "badge-struct" if kind == "struct" else ("badge-class" if kind == "class" else "")
    qname = trow.get("qualified") or trow["name"]
    display_name = trow["name"] if is_core else (trow["name"] + trow.get("type_param_str", ""))
    title_code = html.escape(display_name)
    src = "" if is_core else source_link(repo, branch, file, trow.get("line"), lang)

    parts = [qname, trow["name"], kind, trow.get("summary") or "", trow.get("doc") or ""]
    for fld in trow.get("fields") or []:
        parts.extend([fld["name"], fld["type"]])

    out = [
        '<article class="api-card api-entry" id="%s" data-search="%s">' % (
            html.escape(trow["anchor"], quote=True), data_search_attr(parts)
        ),
        '<div class="api-card-head"><h4><code>%s</code></h4><div><div class="api-badges"><span class="badge %s">%s</span></div> %s</div></div>' % (
            title_code, badge_cls, html.escape(kind_label), src
        ),
    ]
    if is_core:
        out.append('<div class="api-signature"><code>%s</code></div>' % link_type_html(trow["name"], type_map))
        summary = trow.get("summary_zh") if is_zh(lang) and trow.get("summary_zh") else trow.get("summary")
        if summary:
            out.append('<div class="api-doc-prose">%s</div>' % render_md(summary, refs))
        if trow.get("note"):
            out.append('<p class="api-muted">%s</p>' % render_inline(trow["note"], refs))
        dh = doc_href_local(lang, trow.get("doc_href"))
        if dh:
            out.append('<p class="api-muted"><a href="%s">%s →</a></p>' % (html.escape(dh, quote=True), t(lang)["language_guide"]))
    else:
        decl = "%s %s%s" % (kind, qname, ("[" + ", ".join(trow.get("type_params") or []) + "]") if trow.get("type_params") else "")
        out.append('<div class="api-signature"><code>%s</code></div>' % html.escape(decl))
        out.append(doc_prose_for_type(trow, refs, lang))
        note_key = {"struct": "struct_note", "class": "class_note", "interface": "interface_note", "enum": "enum_note"}.get(kind)
        if note_key:
            out.append('<p class="api-muted">%s</p>' % t(lang)[note_key])

    if trow.get("forms"):
        f_label = "Form" if not is_zh(lang) else "写法"
        r_label = "Result" if not is_zh(lang) else "返回"
        out.append('<table class="api-table"><thead><tr><th>%s</th><th>%s</th><th>%s</th></tr></thead><tbody>' % (f_label, r_label, t(lang)["desc"]))
        for form, ret, desc, desc_zh in trow["forms"]:
            d = desc_zh if (is_zh(lang) and desc_zh) else desc
            out.append('<tr><td><code>%s</code></td><td><code>%s</code></td><td>%s</td></tr>' % (
                html.escape(form), link_type_html(ret, type_map), render_inline(d, refs)
            ))
        out.append("</tbody></table>")

    if kind in ("struct", "class") or trow.get("fields"):
        out.append('<div class="api-usage-title">%s</div>' % t(lang)["fields"])
        out.append(fields_table(trow, type_map, repo, branch, file, lang))

    if trow.get("members"):
        out.append('<div class="api-usage-title">%s</div>' % t(lang)["members"])
        out.append('<table class="api-table"><thead><tr><th>%s</th><th>%s</th><th></th></tr></thead><tbody>' % (t(lang)["member"], t(lang)["desc"]))
        qfor_member = qname if not is_core else trow["key"]
        for mem in trow["members"]:
            mdoc = mem.get("doc_zh") if is_zh(lang) and mem.get("doc_zh") else mem.get("doc")
            msrc = source_link(repo, branch, file, mem.get("line"), lang) if not is_core else ""
            out.append('<tr><td><code>%s.%s</code></td><td>%s</td><td>%s</td></tr>' % (
                html.escape(qfor_member), html.escape(mem["name"]), render_inline(mdoc, refs) if mdoc else "—", msrc
            ))
        out.append("</tbody></table>")
        first = trow["members"][0]["name"]
        access = "%s.%s" % (qfor_member, first)
        code = trow.get("enum_usage") or (('import "%s"\n\n' % pkg["name"] if pkg else "") + "const value = " + access)
        out.append('<div class="api-usage"><div class="api-usage-title">%s</div>%s</div>' % (t(lang)["usage"], code_block(code)))

    # Constructor block for stdlib struct/class types.
    ctor = trow.get("constructor")
    if ctor is not None:
        out.append('<div class="api-subtle-block"><div class="api-usage-title">%s</div>' % t(lang)["constructor"])
        ps = ctor["params"]
        named_args = ", ".join("%s %s" % (p["name"], p["type"]) for p in ps)
        ctor_sig = "%s.new(%s)" % (qname, named_args)
        out.append('<div class="api-signature"><code>%s</code></div>' % link_type_html(ctor_sig, type_map))
        ret_str = qname + (trow.get("type_param_str") or "")
        out.append('<div class="api-return"><span class="ret-label">%s</span><code>%s</code></div>' % (
            t(lang)["returns"], link_type_html(ret_str, type_map)
        ))
        if not ctor.get("has_init"):
            out.append('<p class="api-muted">%s</p>' % t(lang)["stateless_init"])
        out.append(params_table({"params": ps, "doc": ctor.get("doc")}, type_map, refs, lang, trow.get("fields")))
        out.append(usage_block(trow, lang))
        out.append(real_examples_block(trow.get("constructor_real_examples"), repo, branch, lang))
        out.append("</div>")

    providers = trow.get("providers") or []
    if providers:
        links = " ".join('<a href="#%s">%s</a>' % (html.escape(p["anchor"], quote=True), html.escape(p["label"])) for p in providers)
        more = ""
        if trow.get("provider_count", 0) > len(providers):
            if is_zh(lang):
                more = " · …（另有 %d 个）" % (trow["provider_count"] - len(providers))
            else:
                more = " · and %d more" % (trow["provider_count"] - len(providers))
        out.append('<div class="api-providers"><strong>%s:</strong> %s%s</div>' % (t(lang)["providers"], links, more))

    out.append("</article>")
    return "".join(out)


def type_block(trow, type_map, refs, repo, branch, file, pkg, lang):
    out = ['<div class="api-type-block">']
    out.append(type_card(trow, type_map, refs, repo, branch, file, pkg, lang))
    is_core = trow.get("is_core")
    for c in trow.get("constructors") or []:
        if is_core:
            out.append(func_card(c, pkg, type_map, refs, repo, branch, lang))
    methods = trow.get("methods") or []
    if methods:
        out.append('<div class="api-methods-heading">%s %s (%d)</div>' % (
            t(lang)["methods_on"], html.escape(trow["name"]), len(methods)
        ))
        for m in methods:
            out.append(func_card(m, pkg, type_map, refs, repo, branch, lang))
    out.append("</div>")
    return "".join(out)


def pkg_counts(pkg):
    c = {"functions": 0, "methods": 0, "structs": 0, "classes": 0, "interfaces": 0, "enums": 0, "constants": 0}
    for m in pkg["modules"]:
        c["functions"] += len(m["functions"])
        c["constants"] += len(m["constants"])
        for key in ("structs", "classes", "interfaces", "enums"):
            c[key] += len(m[key])
        for trow in m["structs"] + m["classes"] + m["interfaces"]:
            c["methods"] += len(trow["methods"])
    c["types"] = c["structs"] + c["classes"] + c["interfaces"] + c["enums"]
    return c


def packages_details_nav(model, lang, current=None):
    tr = t(lang)
    out = ['<details class="sidebar-details"><summary>%s (%d)</summary><ul>' % (
        tr["packages"], len(model["packages"])
    )]
    for p in model["packages"]:
        cls = ' class="active"' if p["name"] == current else ""
        out.append('<li><a%s href="%s">%s</a></li>' % (cls, pkg_href(lang, p["name"]), html.escape(p["name"])))
    out.append("</ul></details>")
    return "".join(out)


def package_sidebar(model, pkg, lang):
    tr = t(lang)
    out = [
        '<div class="api-filter-box"><input class="api-filter-input" type="search" data-api-page-filter placeholder="%s" aria-label="%s"><p class="api-filter-count"></p></div>'
        % (html.escape(tr["filter_placeholder"], quote=True), tr["filter_on_page"])
    ]
    mods = sorted(pkg["modules"], key=lambda m: (not m["is_root"], m["path"]))
    multi = len(mods) > 1
    links = ['<ul class="page-toc">']
    for m in mods:
        href = "#" + m["anchor"]
        label = m["path"]
        links.append('<li><a href="%s">%s</a>' % (href, html.escape(label)))
        cats = [
            ("functions", m["functions"]),
            ("structs", m["structs"]),
            ("classes", m["classes"]),
            ("interfaces", m["interfaces"]),
            ("enums", m["enums"]),
            ("constants", m["constants"]),
            ("groups", m["groups"]),
        ]
        non_empty = [(k, v) for k, v in cats if v]
        if non_empty and multi:
            links.append('<ul class="page-toc">')
            for key, vals in non_empty:
                sec_id = "sec-%s-%s" % (slug(m["path"]), key)
                links.append('<li><a href="#%s">%s (%d)</a></li>' % (sec_id, tr[key], len(vals)))
            links.append("</ul>")
        links.append("</li>")
    links.append("</ul>")
    out.append("".join(links))

    type_links = []
    for m in mods:
        for trow in m["structs"] + m["classes"] + m["interfaces"] + m["enums"]:
            type_links.append((trow["name"] + trow.get("type_param_str", ""), trow["anchor"]))
    if type_links:
        out.append('<details class="sidebar-details"><summary>%s (%d)</summary><ul>' % (tr["types_label"], len(type_links)))
        for label, anchor in sorted(type_links):
            out.append('<li><a class="api-toc-type" href="#%s">%s</a></li>' % (anchor, html.escape(label)))
        out.append("</ul></details>")
    out.append(packages_details_nav(model, lang, current=pkg["name"]))
    return "".join(out)


def render_package_api(model, pkg, repo, branch, lang):
    tr = t(lang)
    type_map = build_type_href_map(model, lang)
    global_refs = build_global_ref_map(model, lang)
    refs = pkg_refs(pkg, model, lang, global_refs)
    name = pkg["name"]
    zh = is_zh(lang)

    body = []
    body.append('<div class="api-hero" id="package-overview">')
    body.append('<h1><code>%s</code> — %s</h1>' % (html.escape(name), tr["api_reference"]))
    badges = ['<span class="badge">%s %s</span>' % (tr["version"], html.escape(pkg["version"]))]
    for target in pkg["targets"]:
        badges.append('<span class="badge badge-target">%s</span>' % html.escape(target))
    body.append('<div class="api-meta-row"><div class="api-badges">%s</div></div>' % "".join(badges))
    deps_html = []
    for dep in pkg["deps"]:
        if dep in model["package_map"]:
            deps_html.append('<a href="%s"><code>%s</code></a>' % (pkg_href(lang, dep), html.escape(dep)))
        else:
            deps_html.append("<code>%s</code>" % html.escape(dep))
    body.append('<p class="api-muted">%s: %s</p>' % (tr["deps"], " · ".join(deps_html) if deps_html else tr["none_deps"]))
    body.append('<p><a href="%s"><strong>%s →</strong></a></p>' % (guide_pkg_href(lang, name), tr["guide_link"]))
    body.append('<p class="api-hint">%s</p>' % tr["generated_from"])
    if pkg.get("guide_summary"):
        body.append('<div class="api-doc-prose">%s</div>' % render_md(pkg["guide_summary"], refs))

    manifest_block = 'deps {\n  "%s" = "%s"\n}' % (name, pkg["version"])
    body.append('<div class="api-meta-row"><strong>package.emo</strong></div>')
    body.append(code_block(manifest_block))
    body.append('<div class="api-meta-row"><strong>import</strong></div>')
    body.append(code_block('import "%s"' % name))
    body.append("</div>")

    mods = sorted(pkg["modules"], key=lambda m: (not m["is_root"], m["path"]))
    for m in mods:
        mpath = m["path"]
        body.append('<section class="api-module">')
        title = mpath if (len(mods) == 1 or not m["is_root"]) else mpath
        subtitle = "" if not m["is_root"] else (' <span class="api-muted">(%s)</span>' % tr["root_module"])
        body.append('<div class="api-module-head"><h2 id="%s">%s%s</h2>' % (m["anchor"], html.escape(title), subtitle))
        if m.get("doc") and m["doc"] != pkg.get("guide_summary"):
            open_attr = " open" if len(m["doc"]) < 500 else ""
            summary_label = "模块说明" if zh else "Module notes"
            body.append('<details class="api-doc-notes"%s><summary>%s</summary><div class="api-doc-prose">%s</div></details>' % (
                open_attr, summary_label, render_md(m["doc"], refs)
            ))
        body.append("</div>")

        cats = [
            ("functions", m["functions"]),
            ("structs", m["structs"]),
            ("classes", m["classes"]),
            ("interfaces", m["interfaces"]),
            ("enums", m["enums"]),
            ("constants", m["constants"]),
            ("groups", m["groups"]),
        ]
        for key, vals in cats:
            if not vals:
                continue
            sec_id = "sec-%s-%s" % (slug(mpath), key)
            body.append('<section class="api-kind-group" id="%s-group"><h3 id="%s">%s (%d)</h3>' % (sec_id, sec_id, tr[key], len(vals)))
            if key in ("functions",):
                for f in vals:
                    body.append(func_card(f, pkg, type_map, refs, repo, branch, lang))
            elif key in ("structs", "classes", "interfaces"):
                for trow in vals:
                    body.append(type_block(trow, type_map, refs, repo, branch, m["file"], pkg, lang))
            elif key == "enums":
                for trow in vals:
                    body.append(type_block(trow, type_map, refs, repo, branch, m["file"], pkg, lang))
            elif key == "constants":
                rows = ['<table class="api-table"><thead><tr><th>%s</th><th>%s</th><th>%s</th><th>%s</th></tr></thead><tbody>' % (
                    tr["param"], tr["type_col"], tr["value"], tr["desc"]
                )]
                for c in vals:
                    dhtml = render_inline(c.get("doc"), refs) if c.get("doc") else '<span class="api-muted">—</span>'
                    search = data_search_attr([c["qualified"], c["type"], c.get("value") or "", c.get("doc") or ""])
                    rows.append(
                        '<tr class="api-entry" id="%s" data-search="%s"><td><code>%s</code> %s</td><td><code>%s</code></td><td><code>%s</code></td><td>%s</td></tr>'
                        % (html.escape(c["anchor"], quote=True), search, html.escape(c["name"]),
                           source_link(repo, branch, m["file"], c["line"], lang),
                           link_type_html(c["type"], type_map), html.escape(c.get("value") or "—"), dhtml)
                    )
                rows.append("</tbody></table>")
                body.append("".join(rows))
            elif key == "groups":
                for g in vals:
                    body.append('<article class="api-card" id="%s"><h4><code>%s</code></h4>%s' % (
                        g["anchor"], html.escape(g["name"]), render_md(g.get("doc"), refs) if g.get("doc") else ""
                    ))
                    for gf in g["functions"]:
                        gf2 = dict(gf)
                        gf2["file"] = m["file"]
                        body.append(func_card(gf2, pkg, type_map, refs, repo, branch, lang))
                    body.append("</article>")
            body.append("</section>")
        body.append("</section>")
    return "".join(body), package_sidebar(model, pkg, lang)


def pkg_refs(pkg, model, lang, global_refs):
    refs = dict(global_refs)
    type_counts = {}
    fn_counts = {}
    for m in pkg["modules"]:
        for trow in m["structs"] + m["classes"] + m["interfaces"] + m["enums"]:
            type_counts[trow["name"]] = type_counts.get(trow["name"], 0) + 1
        for f in m["functions"]:
            fn_counts[f["name"]] = fn_counts.get(f["name"], 0) + 1
    base = pkg_href(lang, pkg["name"])
    for m in pkg["modules"]:
        for trow in m["structs"] + m["classes"] + m["interfaces"] + m["enums"]:
            href = base + "#" + trow["anchor"]
            refs[trow["qualified"]] = href
            if type_counts[trow["name"]] == 1:
                refs[trow["name"]] = href
            for mm in trow.get("methods") or []:
                mhref = base + "#" + mm["anchor"]
                refs[mm["qualified"]] = mhref
                refs[trow["name"] + "." + mm["name"]] = mhref
        for f in m["functions"]:
            href = base + "#" + f["anchor"]
            refs[f["qualified"]] = href
            if fn_counts[f["name"]] == 1:
                refs[f["name"]] = href
    return refs


def binding_line_map(root):
    text = open(os.path.join(root, "src", "emo_check", "emo_check.ml"), encoding="utf-8").read()
    lines = text.splitlines()
    out = {}
    for i, line in enumerate(lines):
        m = re.match(r'^\s*\(\s*"([a-zA-Z0-9_]+)"\s*,\s*$', line)
        if m and m.group(1) not in out:
            out[m.group(1)] = i + 1
    return out


def binding_to_card(binding, owner, note_text, target_badges, anchor_prefix, extra_html, line, lang):
    name = binding["name"]
    params = binding["params"]
    ret = binding["return_type"]
    call_name = (owner + "." + name) if owner else name
    sig_args = ", ".join("%s %s" % (p["name"], p["type"]) for p in params)
    f = {
        "kind": "builtin",
        "badge_label": "door" if owner else "builtin",
        "name": name,
        "owner": owner,
        "qualified": call_name,
        "params": params,
        "return_type": ret,
        "result_tuple": binding.get("result_tuple"),
        "signature": "%s(%s)" % (call_name, sig_args),
        "signature_ret": None if ret == "Void" else ret,
        "doc": note_text,
        "doc_zh": note_text,
        "is_core": True,
        "is_builtin": True,
        "delegate": None,
        "delegate_expr": None,
        "body_preview": None,
        "file": "src/emo_check/emo_check.ml" if line else None,
        "line": line or 0,
        "anchor": "%s-%s" % (anchor_prefix, slug(name)),
        "extra_html": extra_html or "",
    }
    from api_model import function_usage
    f["usage"] = function_usage(call_name, f)
    return f, target_badges


def render_core_api(model, root, repo, branch, lang):
    tr = t(lang)
    zh = is_zh(lang)
    type_map = build_type_href_map(model, lang)
    refs = build_global_ref_map(model, lang)
    # Add core method refs by exact backticked name where unambiguous.
    core_types = model["core"]["types"]
    method_hrefs = {}
    for ct in core_types:
        for m in ct["methods"]:
            method_hrefs.setdefault(m["qualified"], []).append(core_href(lang) + "#" + m["anchor"])
    for q, urls in method_hrefs.items():
        if len(urls) == 1:
            refs[q] = urls[0]

    line_map = binding_line_map(root)
    body = [
        '<div class="api-hero"><h1>%s</h1><p class="api-lead">%s</p><p class="api-hint">%s</p>' % (
            tr["core_types"] if zh else "Core Language API",
            "内置函数、核心类型与容器的方法、内置运行时 `emo` 命名空间以及内存/GC 门。" if zh else
            "Built-in functions, core types and container methods, the built-in `emo` runtime namespace, and target-gated memory and GC doors.",
            tr["generated_from"],
        ),
        '<p><a href="%s">%s</a> · <a href="%s">%s</a></p>' % (
            api_prefix(lang) + "/intro/", tr["language_guide"],
            api_prefix(lang) + "/lang/", tr["core_types"],
        ),
        "</div>",
        '<div class="api-filter-box"><input class="api-filter-input" type="search" data-api-page-filter placeholder="%s" aria-label="%s"><p class="api-filter-count"></p></div>' % (
            html.escape(tr["filter_placeholder"], quote=True), tr["filter_on_page"]
        ),
    ]
    side = [
        '<div class="api-filter-box"><input class="api-filter-input" type="search" data-api-page-filter placeholder="%s" aria-label="%s"><p class="api-filter-count"></p></div>' % (
            html.escape(tr["filter_placeholder"], quote=True), tr["filter_on_page"]
        ),
        '<ul class="page-toc">',
        '<li><a href="#builtins">%s (%d)</a></li>' % (tr["builtins"], len(model["core"]["functions"])),
        '<li><a href="#types">%s (%d)</a></li>' % (tr["core_types"], len(core_types)),
        '<li><a href="#runtime">%s (%d)</a></li>' % (tr["runtime"].replace("`", ""), len(model["runtime_doors"])),
        '<li><a href="#memory">%s</a></li>' % ("内存与 GC 门" if zh else "Memory and GC doors"),
        "</ul>",
        '<details class="sidebar-details"><summary>%s (%d)</summary><ul>' % (tr["types_label"], len(core_types)),
    ]
    for ct in core_types:
        side.append('<li><a class="api-toc-type" href="#%s">%s</a></li>' % (ct["anchor"], html.escape(ct["name"])))
    side.append("</ul></details>")
    side.append(packages_details_nav(model, lang))

    # Built-in functions.
    body.append('<section class="api-kind-group"><h2 id="builtins">%s (%d)</h2>' % (tr["builtins"].replace("`", ""), len(model["core"]["functions"])))
    for f in model["core"]["functions"]:
        f2 = dict(f)
        f2["file"] = "src/emo_check/emo_check.ml"
        f2["line"] = line_map.get(f["name"], 0)
        body.append(func_card(f2, None, type_map, refs, repo, branch, lang))
    body.append("</section>")

    # Core types and methods.
    body.append('<section class="api-kind-group"><h2 id="types">%s</h2>' % tr["core_types"])
    for ct in core_types:
        body.append(type_block(ct, type_map, refs, repo, branch, None, None, lang))
    body.append("</section>")

    # emo namespace doors.
    body.append('<section class="api-kind-group"><h2 id="runtime">%s</h2>' % render_inline(tr["runtime"]))
    body.append('<p class="api-muted">%s</p>' % tr["binding_door_note"])
    door_note_en = "Low-level door in the built-in `emo` namespace (no `import` or manifest pin needed). Prefer the public package wrapper where one exists."
    door_note_zh = "内置 `emo` 命名空间中的底层运行时门（无需 `import` 或 manifest 依赖声明）。有对应公开包包装函数时优先使用公开包 API。"
    for b in model["runtime_doors"]:
        door = b["name"]
        wrappers = sorted(model["door_wrappers"].get(door, []))
        if wrappers:
            links = " ".join('<a href="%s"><code>%s</code></a>' % (pkg_href(lang, w), html.escape(w)) for w in wrappers)
            label = "包装包 / Wrappers" if zh else "Used in packages"
            extra_html = '<p class="api-providers">%s: %s</p>' % (label, links)
        else:
            extra_html = ""
        f2, _ = binding_to_card(
            b, "emo", door_note_zh if zh else door_note_en, [],
            "door", extra_html, line_map.get(door), lang
        )
        body.append(func_card(f2, None, type_map, refs, repo, branch, lang))
    body.append("</section>")

    # Memory and GC builtins.
    body.append('<section class="api-kind-group"><h2 id="memory">%s</h2>' % ("内存与 GC 内建" if zh else "Memory and GC builtins"))
    body.append('<h3 id="raw-memory">%s</h3><p class="api-muted">%s</p>' % (render_inline(tr["raw_memory"]), tr["raw_mem_note"]))
    raw_b = ['<span class="badge badge-target">riscv64</span>']
    for b in model["raw_memory_builtins"]:
        f2, _ = binding_to_card(b, None, tr["raw_mem_note"], raw_b, "builtin", "", line_map.get(b["name"]), lang)
        body.append(func_card(f2, None, type_map, refs, repo, branch, lang, extra_badges=raw_b))
    body.append('<h3 id="gc-memory">%s</h3><p class="api-muted">%s</p>' % (render_inline(tr["gc_memory"]), tr["gc_mem_note"]))
    gc_b = ['<span class="badge badge-target">c</span>', '<span class="badge badge-target">riscv64</span>', '<span class="badge badge-target">interpreter</span>']
    for b in model["gc_heap_builtins"]:
        f2, _ = binding_to_card(b, None, tr["gc_mem_note"], gc_b, "builtin", "", line_map.get(b["name"]), lang)
        body.append(func_card(f2, None, type_map, refs, repo, branch, lang, extra_badges=gc_b))
    body.append("</section>")
    return "".join(body), "".join(side)


def render_api_index(model, lang):
    tr = t(lang)
    zh = is_zh(lang)
    pkgs = model["packages"]
    total_symbols = 0
    for p in pkgs:
        c = pkg_counts(p)
        total_symbols += c["functions"] + c["methods"] + c["types"] + c["constants"]

    body = [
        '<div class="api-hero"><h1>%s</h1>' % tr["api_reference"],
        '<p class="api-lead">%s</p>' % (
            "完整的 Emo 语言核心接口与 43 个标准库包的 API 参考：每个函数、方法、struct、class、interface 和 enum 的参数类型、返回值类型、字段、用法示例与源码位置。" if zh else
            "Complete API reference for Emo's core language and %d standard library packages: every function, method, struct, class, interface, and enum with parameter types, return types, fields, usage examples, and source links." % len(pkgs)
        ),
        '<div class="api-big-search"><input class="api-search-input" type="search" data-api-global-search placeholder="%s" aria-label="%s" autocomplete="off"></div>' % (
            html.escape(tr["search_placeholder"], quote=True), tr["search_placeholder"]
        ),
        '<p class="api-hint">%s</p><div class="api-search-results"></div>' % tr["search_hint"],
        '<p><a href="%s">%s</a></p>' % (
            api_prefix(lang) + "/projects/",
            "项目 API（projects/）→" if zh else "Project API reference under projects/ →",
        ),
        "</div>",
        '<h2 id="core-api">%s</h2><div class="api-grid">' % tr["core_api"],
    ]
    for key, anchor in (("builtins", "builtins"), ("types", "types"), ("runtime", "runtime"), ("memory", "memory")):
        title, desc = tr["core_cards"][key]
        body.append('<a class="api-pkg-card" href="%s#%s"><span class="pkg-title">%s</span><span class="pkg-summary">%s</span></a>' % (
            core_href(lang), anchor, html.escape(title.replace("`", "")), html.escape(desc.replace("`", ""))
        ))
    body.append("</div>")

    body.append('<h2 id="packages">%s (%d)</h2>' % (tr["std_packages"], len(pkgs)))
    body.append('<p><a href="%s">%s</a></p>' % (api_prefix(lang) + "/stdlib/", tr["guide_link"] if zh else "Browse the prose package guides →"))
    body.append('<div class="api-filter-box" style="max-width:36rem;padding-left:0"><input class="api-filter-input" type="search" data-api-package-filter placeholder="%s" aria-label="Filter packages"></div>' % html.escape(tr["global_filter_placeholder"], quote=True))
    body.append('<div class="api-grid">')
    for p in pkgs:
        c = pkg_counts(p)
        summary = plain_summary(p.get("guide_summary") or p.get("doc") or "")
        targets = " ".join('<span class="badge badge-target">%s</span>' % html.escape(tg) for tg in p["targets"])
        search = html.escape((p["name"] + " " + plain_summary(p.get("guide_summary") or p.get("doc") or "", 400) + " " + " ".join(p["targets"])).lower(), quote=True)
        stats = "%d %s · %d %s · %d %s" % (c["functions"], tr["counts_functions"], c["methods"], tr["counts_methods"], c["types"], tr["counts_types"])
        body.append(
            '<a class="api-pkg-card" data-pkg-card data-pkg-search="%s" href="%s"><span class="pkg-title">%s</span><div class="api-badges" style="margin:0.2rem 0 0">%s</div><span class="pkg-summary">%s</span><span class="pkg-stats">%s</span></a>'
            % (search, pkg_href(lang, p["name"]), html.escape(p["name"]), targets, html.escape(summary), html.escape(stats))
        )
    body.append("</div>")
    body.append('<p class="api-hint">%s</p>' % (
        ("已收录 %d 个标准库声明（另有核心类型、方法与运行时门可在搜索框直接检索）。" % total_symbols) if zh else
        ("%d standard-library declarations indexed, plus core types, methods, and runtime doors — use the search box above." % total_symbols)
    ))

    side = ['<ul class="page-toc">',
            '<li><a href="#core-api">%s</a></li>' % tr["core_api"],
            '<li><a href="#packages">%s</a></li>' % tr["std_packages"],
            "</ul>"]
    side.append(packages_details_nav(model, lang))
    return "".join(body), "".join(side)


def build_search_index(model):
    entries = []

    def add(name, qual, kind, group, summary, en_href, zh_href):
        entries.append([
            name or "", qual or name or "", kind, group or "",
            plain_summary(summary or "", 140), en_href, zh_href,
        ])

    for p in model["packages"]:
        pn = p["name"]
        summary = plain_summary(p.get("guide_summary") or p.get("doc") or "")
        add(pn, pn, "package", "stdlib", summary, pkg_href("en", pn), pkg_href("zh-CN", pn))
        for m in p["modules"]:
            for f in m["functions"]:
                en = pkg_href("en", pn) + "#" + f["anchor"]
                zh = pkg_href("zh-CN", pn) + "#" + f["anchor"]
                add(f["name"], f["qualified"], "fn", pn, f.get("doc"), en, zh)
            for trow in m["structs"] + m["classes"] + m["interfaces"] + m["enums"]:
                kind = trow["kind"]
                en = pkg_href("en", pn) + "#" + trow["anchor"]
                zh = pkg_href("zh-CN", pn) + "#" + trow["anchor"]
                add(trow["name"], trow["qualified"], kind, pn, trow.get("doc") or trow.get("summary"), en, zh)
                for mm in trow.get("methods") or []:
                    men = pkg_href("en", pn) + "#" + mm["anchor"]
                    mzh = pkg_href("zh-CN", pn) + "#" + mm["anchor"]
                    add(mm["name"], mm["qualified"], "method", pn, mm.get("doc"), men, mzh)
                for fld in trow.get("fields") or []:
                    fa = field_anchor(trow["qualified"], fld["name"])
                    add(fld["name"], trow["qualified"] + "." + fld["name"], "field", pn, fld.get("doc"),
                        pkg_href("en", pn) + "#" + fa, pkg_href("zh-CN", pn) + "#" + fa)
            for c in m["constants"]:
                add(c["name"], c["qualified"], "const", pn, c.get("doc"),
                    pkg_href("en", pn) + "#" + c["anchor"], pkg_href("zh-CN", pn) + "#" + c["anchor"])

    ch_en = core_href("en")
    ch_zh = core_href("zh-CN")
    for f in model["core"]["functions"]:
        add(f["name"], f["name"], "builtin", "core", f["doc"], ch_en + "#" + f["anchor"], ch_zh + "#" + f["anchor"])
    for ct in model["core"]["types"]:
        add(ct["key"], ct["name"], "type", "core", ct["summary"], ch_en + "#" + ct["anchor"], ch_zh + "#" + ct["anchor"])
        for m in ct["methods"]:
            add(m["name"], ct["key"] + "." + m["name"], "method", "core", m.get("doc"), ch_en + "#" + m["anchor"], ch_zh + "#" + m["anchor"])
        for c in ct.get("constructors") or []:
            add(c["name"], c["name"], "ctor", "core", c.get("doc"), ch_en + "#" + c["anchor"], ch_zh + "#" + c["anchor"])
    for b in model["runtime_doors"]:
        anchor = "door-" + slug(b["name"])
        add(b["name"], "emo." + b["name"], "door", "emo", "emo namespace runtime door", ch_en + "#" + anchor, ch_zh + "#" + anchor)
    for b in model["raw_memory_builtins"] + model["gc_heap_builtins"]:
        anchor = "builtin-" + slug(b["name"])
        add(b["name"], b["name"], "builtin", "memory", "Target-gated memory builtin", ch_en + "#" + anchor, ch_zh + "#" + anchor)
    return entries
