#!/usr/bin/env python3
"""Build the documentation site.

Renders the language tour, language introduction and core-structure
pages, prose standard-library guides, and the compiler-checked Web API
reference (English and Chinese) into a static site. Markdown pages use
the VuePress-like shell with inline CSS/JS; API pages render structured
cards from compiler AST + Emo_check type data.

Requires Python 3 with `markdown`, and dune (for the OCaml API extractor
unless --extractor or --api-data is given):
    python3 -c 'import markdown'

    build-docs-site.py [--out DIR] [--repo URL] [--branch NAME]
"""

import argparse
import hashlib
import html
import json
import os
import posixpath
import re
import shutil
import sys

try:
    import markdown
    from markdown.extensions.toc import slugify_unicode
except ImportError:
    sys.exit("build-docs-site: needs python-markdown (python3 -m pip install markdown)")

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "devtools"))

import api_model
import api_pages
import project_api_model
import project_api_pages

PAGES = [
    {
        "id": "home",
        "src": "docs/main.md",
        "out": "index.html",
        "lang": "en",
        "title": "Emo documentation",
        "description": "The documentation map for Emo: Go's simplicity, C's speed, Ruby's elegance, the language tour, and the EmoUI guide.",
        "switch_href": "/zh/",
        "source_href": "/main.md",
        "source_label": "source",
        "verified": "This map is built from <code>docs/main.md</code>; the guides it links are built from this tree.",
        "links": {
            "docs/intro/tour.md": "/guides/tour/",
            "docs/emo-ui/intro.md": "/guides/emo-ui/intro",
            "docs/zh-CN/README.md": "/zh/",
        },
    },
    {
        "id": "home",
        "src": "docs/zh-CN/main.md",
        "out": "zh/index.html",
        "lang": "zh-CN",
        "title": "Emo 文档",
        "description": "Emo 的文档地图:Go 的简洁、C 的速度、Ruby 的优雅,以及语言导览与 EmoUI 入门。",
        "switch_href": "/",
        "source_href": "/zh/main.md",
        "source_label": "源码",
        "verified": "本页由 <code>docs/zh-CN/main.md</code> 构建;它链接的指南同样由本仓库构建。",
        "links": {
            "docs/zh-CN/intro/tour.md": "/zh/guides/tour/",
            "docs/zh-CN/emo-ui/intro.md": "/zh/guides/emo-ui/intro",
            "docs/zh-CN/README.md": "/zh/",
        },
    },
    {
        "id": "tour",
        "src": "docs/intro/tour.md",
        "out": "guides/tour/index.html",
        "lang": "en",
        "title": "A tour of Emo",
        "description": "A ten-minute tour of Emo: every runnable block is compiled to Wasm and checked against its output.",
        "switch_href": "/zh/guides/tour/",
        "source_href": "/guides/tour/tour.md",
        "source_label": "source",
        "verified": "Every runnable block is compiled to Wasm and checked by <code>just tour</code>.",
    },
    {
        "id": "tour",
        "src": "docs/zh-CN/intro/tour.md",
        "out": "zh/guides/tour/index.html",
        "lang": "zh-CN",
        "title": "Emo 语言导览",
        "description": "十分钟的 Emo 语言导览:每个可运行的代码块都编译为 Wasm,并与输出逐字节核对。",
        "switch_href": "/guides/tour/",
        "source_href": "/zh/guides/tour/tour.md",
        "source_label": "源码",
        "verified": "每个可运行的代码块都编译为 Wasm,并由 <code>just tour</code> 核对。",
    },
    {
        "id": "emo-ui",
        "src": "docs/emo-ui/intro.md",
        "out": "guides/emo-ui/intro.html",
        "lang": "en",
        "title": "Getting started with EmoUI",
        "description": "Build two EmoUI applications from scratch: a Hello, World window and a counter, with complete code.",
        "switch_href": "/zh/guides/emo-ui/intro",
        "source_href": "/guides/emo-ui/intro.md",
        "source_label": "source",
        "verified": "Both programs build against the in-tree EmoUI packages.",
    },
    {
        "id": "emo-ui",
        "src": "docs/zh-CN/emo-ui/intro.md",
        "out": "zh/guides/emo-ui/intro.html",
        "lang": "zh-CN",
        "title": "EmoUI 入门",
        "description": "从零写两个 EmoUI 应用:Hello, World 窗口与计数器,含完整代码。",
        "switch_href": "/guides/emo-ui/intro",
        "source_href": "/zh/guides/emo-ui/intro.md",
        "source_label": "源码",
        "verified": "两个程序都针对仓库内的 EmoUI 包构建。",
    },
]

L10N = {
    "en": {
        "on_this_page": "On this page",
        "sections": "Documentation",
        "menu": "Menu",
        "light": "Switch to light theme",
        "dark": "Switch to dark theme",
        "nav": [
            ("home", "/", "Overview"),
            ("intro", "/intro/", "Language"),
            ("api", "/api/", "API Reference"),
            ("projects", "/projects/", "Projects API"),
            ("stdlib", "/stdlib/", "Stdlib Guide"),
            ("emo-ui", "/guides/emo-ui/intro", "EmoUI"),
        ],
        "sidebar_sections": [
            ("intro", "/intro/", "Language reference"),
            ("lang", "/lang/", "Core types guide"),
            ("api", "/api/", "API Reference"),
            ("projects", "/projects/", "Project API"),
            ("stdlib", "/stdlib/", "Stdlib guides"),
            ("tour", "/guides/tour/", "Language tour"),
            ("emo-ui", "/guides/emo-ui/intro", "EmoUI guide"),
        ],
    },
    "zh-CN": {
        "on_this_page": "本页目录",
        "sections": "文档导航",
        "menu": "菜单",
        "light": "切换到浅色主题",
        "dark": "切换到深色主题",
        "nav": [
            ("home", "/zh/", "概览"),
            ("intro", "/zh/intro/", "语言"),
            ("api", "/zh/api/", "API 参考"),
            ("projects", "/zh/projects/", "项目 API"),
            ("stdlib", "/zh/stdlib/", "标准库指南"),
            ("emo-ui", "/zh/guides/emo-ui/intro", "EmoUI"),
        ],
        "sidebar_sections": [
            ("intro", "/zh/intro/", "语言参考"),
            ("lang", "/zh/lang/", "核心类型指南"),
            ("api", "/zh/api/", "API 参考"),
            ("projects", "/zh/projects/", "项目 API 参考"),
            ("stdlib", "/zh/stdlib/", "标准库指南"),
            ("tour", "/zh/guides/tour/", "语言导览"),
            ("emo-ui", "/zh/guides/emo-ui/intro", "EmoUI 指南"),
        ],
    },
}

SIDEBAR_CSS = """
.sidebar-sections { margin-bottom: 0.5rem; }
.sidebar-sections a { font-size: 0.79rem; }
"""

STYLE = r"""
:root {
  --bg: #ffffff;
  --panel: #f6f8fa;
  --sunk: #f6f8fa;
  --line: #eaecef;
  --text: #2c3e50;
  --dim: #6a737d;
  --accent: #3eaf7c;
  --accent-dim: #c6e8d8;
  --header-bg: rgba(255, 255, 255, 0.92);
  --code-text: #476582;
  --strong: #2c3e50;
  --out-bg: #f0f9f4;
  --out-text: #2d6a4f;
  --on-accent: #ffffff;
  --sidebar-bg: #f7f8fa;
  --navbar-h: 3.2rem;
  --mono: "SF Mono", Menlo, Consolas, "Liberation Mono", monospace;
  --sans: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto,
    "PingFang SC", "Noto Sans CJK SC", "Microsoft YaHei", Arial, sans-serif;
  color-scheme: light;
}
[data-theme="dark"] {
  --bg: #1e1e20;
  --panel: #252529;
  --sunk: #252529;
  --line: #3a3a3f;
  --text: #eaecef;
  --dim: #9da5b0;
  --accent: #4fc08d;
  --accent-dim: #2f6b4f;
  --header-bg: rgba(30, 30, 32, 0.92);
  --code-text: #c8d3e0;
  --strong: #ffffff;
  --out-bg: #1e2a24;
  --out-text: #a8d8c2;
  --on-accent: #0b120e;
  --sidebar-bg: #202024;
  color-scheme: dark;
}
* { box-sizing: border-box; }
html { scroll-behavior: smooth; }
body {
  margin: 0;
  background: var(--bg);
  color: var(--text);
  font-family: var(--sans);
  font-size: 14px;
  line-height: 1.65;
  -webkit-font-smoothing: antialiased;
}
a { color: var(--accent); text-decoration: none; }
a:hover { text-decoration: underline; }

/* ---- navbar ---- */
.navbar {
  position: sticky;
  top: 0;
  z-index: 40;
  height: var(--navbar-h);
  display: flex;
  align-items: center;
  gap: 1rem;
  padding: 0 1.5rem;
  background: var(--header-bg);
  backdrop-filter: blur(6px);
  border-bottom: 1px solid var(--line);
}
.site-name {
  font-size: 1.15rem;
  font-weight: 700;
  letter-spacing: -0.01em;
  color: var(--text);
  white-space: nowrap;
}
.site-name span { color: var(--accent); }
.site-name:hover { text-decoration: none; }
.nav-links { display: flex; align-items: center; gap: 1.2rem; margin-left: 1rem; font-size: 0.82rem; }
.nav-link { color: var(--text); }
.nav-link:hover { color: var(--accent); text-decoration: none; }
.nav-link.active { color: var(--accent); font-weight: 600; }
.nav-controls { margin-left: auto; display: flex; align-items: center; gap: 0.5rem; }
.menu-toggle {
  display: none;
  align-items: center;
  justify-content: center;
  width: 1.85rem;
  height: 1.85rem;
  padding: 0;
  color: var(--dim);
  background: transparent;
  border: 1px solid var(--line);
  border-radius: 6px;
  cursor: pointer;
}
.menu-toggle svg { width: 1.1rem; height: 1.1rem; }
.lang-toggle {
  display: inline-flex;
  align-items: center;
  border: 1px solid var(--line);
  border-radius: 6px;
  overflow: hidden;
  font-family: var(--mono);
  font-size: 0.7rem;
  line-height: 1;
}
.lang-toggle .lang { display: inline-block; padding: 0.35rem 0.5rem; color: var(--dim); }
.lang-toggle a.lang:hover { color: var(--text); background: var(--panel); text-decoration: none; }
.lang-toggle .lang.active { color: var(--on-accent); background: var(--accent); font-weight: 600; }
.theme-toggle {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 2rem;
  height: 2rem;
  padding: 0;
  color: var(--dim);
  background: transparent;
  border: 1px solid var(--line);
  border-radius: 6px;
  cursor: pointer;
}
.theme-toggle:hover { color: var(--accent); }
.theme-toggle svg { width: 0.9rem; height: 0.9rem; display: block; }
.github-link {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 2rem;
  height: 2rem;
  color: var(--dim);
  border-radius: 6px;
}
.github-link:hover { color: var(--text); background: var(--panel); text-decoration: none; }
.github-link svg { width: 0.95rem; height: 0.95rem; display: block; }
.theme-toggle .icon-sun { display: none; }
.theme-toggle .icon-moon { display: block; }
[data-theme="dark"] .theme-toggle .icon-sun { display: block; }
[data-theme="dark"] .theme-toggle .icon-moon { display: none; }

/* ---- page: sidebar + content ---- */
.page { display: grid; grid-template-columns: 14.4rem minmax(0, 1fr); align-items: start; }
.sidebar {
  position: sticky;
  top: var(--navbar-h);
  height: calc(100vh - var(--navbar-h));
  overflow-y: auto;
  padding: 1.25rem 0.75rem 1.75rem;
  background: var(--sidebar-bg);
  border-right: 1px solid var(--line);
  font-size: 0.82rem;
}
.sidebar-group { margin-bottom: 1.75rem; }
.sidebar-heading {
  margin: 0.2rem 0 0.4rem 0.6rem;
  font-size: 0.68rem;
  font-weight: 700;
  letter-spacing: 0.06em;
  text-transform: uppercase;
  color: var(--dim);
}
.page-toc { list-style: none; margin: 0; padding: 0; }
.page-toc ul { list-style: none; margin: 0; padding-left: 0.85rem; }
.page-toc li { margin: 0.15rem 0; }
.page-toc a {
  display: block;
  padding: 0.18rem 0.6rem;
  color: var(--dim);
  font-size: 0.76rem;
  line-height: 1.4;
}
.page-toc a:hover { color: var(--accent); text-decoration: none; }
.page-toc a.active { color: var(--accent); font-weight: 600; }
.sidebar-mask { display: none; }

/* ---- content ---- */
.content {
  min-width: 0;
  max-width: 700px;
  margin: 0 auto;
  padding: 1.75rem 2rem 3.5rem;
  overflow-wrap: break-word;
}
.content h1 { font-size: 1.85rem; line-height: 1.3; margin: 0 0 0.8rem; }
.content h2 {
  font-size: 1.35rem;
  line-height: 1.35;
  margin: 2rem 0 0.75rem;
  padding-bottom: 0.3rem;
  border-bottom: 1px solid var(--line);
}
.content h3 { font-size: 1.1rem; margin: 1.5rem 0 0.6rem; }
.content h1, .content h2, .content h3 { font-weight: 600; }
.content h1, .content h2, .content h3 { scroll-margin-top: calc(var(--navbar-h) + 0.75rem); }
.content p { margin: 0.8rem 0; }
.content ul, .content ol { margin: 0.8rem 0; padding-left: 1.4rem; }
.content li { margin: 0.25rem 0; }
.content strong { font-weight: 600; color: var(--strong); }
.content img { max-width: 100%; }
code {
  font-family: var(--mono);
  font-size: 0.82em;
  color: var(--code-text);
  background: var(--panel);
  padding: 0.2rem 0.4rem;
  border-radius: 3px;
}
pre {
  position: relative;
  margin: 0.9rem 0;
  padding: 1rem 1.25rem;
  background: var(--sunk);
  border: 1px solid var(--line);
  border-radius: 6px;
  overflow: auto;
}
pre code {
  display: block;
  padding: 0;
  background: none;
  border: 0;
  color: var(--code-text);
  font-size: 0.78rem;
  line-height: 1.6;
  white-space: pre;
}
pre.output { background: var(--out-bg); border-color: var(--accent-dim); }
pre.output code { color: var(--out-text); }
pre .copy {
  position: absolute;
  top: 0.5rem;
  right: 0.5rem;
  padding: 0.15rem 0.45rem;
  font-family: var(--mono);
  font-size: 0.65rem;
  color: var(--dim);
  background: var(--panel);
  border: 1px solid var(--line);
  border-radius: 4px;
  cursor: pointer;
  opacity: 0;
  transition: opacity 120ms;
}
pre:hover .copy { opacity: 1; }
pre .copy:hover { color: var(--accent); }
table { width: 100%; border-collapse: collapse; margin: 0.9rem 0; font-size: 0.8rem; }
th, td { border: 1px solid var(--line); padding: 0.5em 0.8em; text-align: left; vertical-align: top; }
th { background: var(--panel); font-weight: 600; }
blockquote {
  margin: 1rem 0;
  padding: 0.2rem 0.9rem;
  border-left: 0.2rem solid var(--line);
  color: var(--dim);
}
hr { border: 0; border-top: 1px solid var(--line); margin: 2rem 0; }
.header-anchor {
  float: left;
  margin-left: -1em;
  color: var(--accent);
  opacity: 0;
  text-decoration: none;
}
.content h2:hover .header-anchor, .content h3:hover .header-anchor { opacity: 1; text-decoration: none; }
.page-footer {
  margin-top: 3rem;
  padding-top: 1rem;
  border-top: 1px solid var(--line);
  color: var(--dim);
  font-size: 0.75rem;
}
.page-footer p { margin: 0.25rem 0; }

@media (max-width: 900px) {
  .nav-links { display: none; }
  .menu-toggle { display: inline-flex; }
  .navbar { padding: 0 1rem; gap: 0.6rem; }
  .site-name { font-size: 1.05rem; }
  .page { grid-template-columns: 1fr; }
  .sidebar {
    position: fixed;
    top: var(--navbar-h);
    left: 0;
    width: 80%;
    max-width: 20rem;
    height: calc(100vh - var(--navbar-h));
    transform: translateX(-100%);
    transition: transform 0.25s ease;
    z-index: 30;
    box-shadow: 2px 0 8px rgba(0, 0, 0, 0.12);
  }
  body.sidebar-open .sidebar { transform: none; }
  .sidebar-mask {
    display: none;
    position: fixed;
    inset: var(--navbar-h) 0 0;
    background: rgba(0, 0, 0, 0.4);
    z-index: 25;
  }
  body.sidebar-open .sidebar-mask { display: block; }
  .content { padding: 1.25rem 1rem 2.5rem; }
  .content h1 { font-size: 1.6rem; }
  table { display: block; overflow-x: auto; }
  th, td { overflow-wrap: anywhere; }
}
"""

SCRIPT = r"""
document.querySelectorAll('pre').forEach(function (pre) {
  if (pre.classList.contains('output')) return;
  var code = pre.querySelector('code');
  if (!code) return;
  var button = document.createElement('button');
  button.className = 'copy';
  button.type = 'button';
  button.textContent = 'copy';
  button.addEventListener('click', function () {
    navigator.clipboard.writeText(code.innerText).then(function () {
      button.textContent = 'copied';
      setTimeout(function () { button.textContent = 'copy'; }, 1200);
    });
  });
  pre.appendChild(button);
});

(function () {
  var root = document.documentElement;

  var btn = document.querySelector('.theme-toggle');
  if (btn) {
    var lightLabel = btn.getAttribute('data-label-light') || 'Switch to light theme';
    var darkLabel = btn.getAttribute('data-label-dark') || 'Switch to dark theme';
    function isDark() { return root.getAttribute('data-theme') === 'dark'; }
    function label() {
      var next = isDark() ? lightLabel : darkLabel;
      btn.setAttribute('aria-label', next);
      btn.title = next;
    }
    btn.addEventListener('click', function () {
      if (isDark()) {
        root.removeAttribute('data-theme');
        try { localStorage.setItem('emo-theme', 'light'); } catch (e) {}
      } else {
        root.setAttribute('data-theme', 'dark');
        try { localStorage.setItem('emo-theme', 'dark'); } catch (e) {}
      }
      label();
    });
    label();
  }

  var menu = document.querySelector('.menu-toggle');
  var mask = document.querySelector('.sidebar-mask');
  function closeSidebar() {
    document.body.classList.remove('sidebar-open');
    if (menu) menu.setAttribute('aria-expanded', 'false');
  }
  if (menu) {
    menu.addEventListener('click', function () {
      var open = document.body.classList.toggle('sidebar-open');
      menu.setAttribute('aria-expanded', open ? 'true' : 'false');
    });
  }
  if (mask) mask.addEventListener('click', closeSidebar);
  document.querySelectorAll('.sidebar a').forEach(function (a) {
    a.addEventListener('click', closeSidebar);
  });

  document.querySelectorAll('.content h2[id], .content h3[id]').forEach(function (h) {
    if (h.querySelector('.header-anchor')) return;
    var a = document.createElement('a');
    a.className = 'header-anchor';
    a.href = '#' + h.id;
    a.textContent = '#';
    a.setAttribute('aria-hidden', 'true');
    h.insertBefore(a, h.firstChild);
  });

  var tocLinks = Array.prototype.slice.call(document.querySelectorAll('.page-toc a'));
  if (tocLinks.length && 'IntersectionObserver' in window) {
    var byId = {};
    tocLinks.forEach(function (a) {
      var id = decodeURIComponent(a.getAttribute('href').slice(1));
      byId[id] = a;
    });
    var current = null;
    var observer = new IntersectionObserver(function (entries) {
      entries.forEach(function (entry) {
        if (!entry.isIntersecting) return;
        var link = byId[entry.target.id];
        if (!link || link === current) return;
        if (current) current.classList.remove('active');
        link.classList.add('active');
        current = link;
      });
    }, { rootMargin: '-70px 0px -75% 0px' });
    document.querySelectorAll('.content h2[id], .content h3[id]').forEach(function (h) {
      observer.observe(h);
    });
  }
})();
"""

THEME_SCRIPT = """<script>
(function () {
  try {
    if (localStorage.getItem('emo-theme') === 'dark') {
      document.documentElement.setAttribute('data-theme', 'dark');
    }
  } catch (e) {}
})();
</script>"""

TEMPLATE = """<!doctype html>
<html lang="{lang}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{title}</title>
<meta name="description" content="{description}">
<link rel="icon" href="/logo.png">
{theme_script}
<style>{style}</style>
</head>
<body>
<header class="navbar">
  <button class="menu-toggle" type="button" aria-label="{menu_label}" aria-expanded="false">
    <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><path d="M3 6h18M3 12h18M3 18h18"/></svg>
  </button>
  <a class="site-name" href="{home_href}">emo<span>.docs</span></a>
  <nav class="nav-links">{nav_links}</nav>
  <div class="nav-controls">
    <div class="lang-toggle" role="group" aria-label="Language">{toggle_html}</div>
    <button class="theme-toggle" type="button" aria-label="{theme_label_dark}" title="{theme_label_dark}" data-label-light="{theme_label_light}" data-label-dark="{theme_label_dark}">
      <svg class="icon-sun" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><circle cx="12" cy="12" r="4"/><path d="M12 2v2M12 20v2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4M2 12h2M20 12h2M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4"/></svg>
      <svg class="icon-moon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M21 12.8A9 9 0 1 1 11.2 3a7 7 0 0 0 9.8 9.8z"/></svg>
    </button>
    <a class="github-link" href="https://github.com/emo-lang/emo" target="_blank" rel="noopener noreferrer" aria-label="GitHub" title="GitHub">
      <svg viewBox="0 0 16 16" aria-hidden="true"><path fill="currentColor" d="M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82.64-.18 1.32-.27 2-.27.68 0 1.36.09 2 .27 1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.012 8.012 0 0 0 16 8c0-4.42-3.58-8-8-8z"/></svg>
    </a>
  </div>
</header>
<div class="page">
  <aside class="sidebar" id="sidebar">
    {toc_group}
  </aside>
  <div class="sidebar-mask"></div>
  <main class="{main_class}">
{body}
    <footer class="page-footer">
      <p>{verified}</p>
      <p><a href="{source_href}">{source_label}</a> · <a href="https://github.com/emo-lang/emo">GitHub</a> · MIT License</p>
    </footer>
  </main>
</div>
<script>{script}</script>
{extra_scripts}
</body>
</html>
"""


def rewrite_links(body, src_rel, repo, branch, links):
    """Point relative Markdown/directory links at the GitHub source."""
    base = posixpath.dirname(src_rel)

    def one(m):
        href = m.group(1)
        if href.startswith(("/", "#", "http://", "https://", "mailto:", "//")):
            return m.group(0)
        path, sep, frag = href.partition("#")
        target = posixpath.normpath(posixpath.join(base, path)) if path else src_rel
        if target in links:
            url = links[target]
        else:
            fs = os.path.join(ROOT, target)
            kind = "tree" if os.path.isdir(fs) else "blob"
            url = "%s/%s/%s/%s" % (repo.rstrip("/"), kind, branch, target)
        if sep:
            url += "#" + frag
        return 'href="%s"' % url

    return re.sub(r'href="([^"]*)"', one, body)


def strip_fence_info(text):
    """python-markdown's fenced_code takes one word, not the tour's
    `emo run id=...` attributes; the page only needs the language."""
    out = []
    inside = False
    for line in text.split("\n"):
        m = re.match(r"^(`{3,})[ \t]*(\S+)(.*)$", line)
        if not inside and m:
            line = m.group(1) + m.group(2)
            inside = True
        elif inside and re.match(r"^`{3,}[ \t]*$", line):
            inside = False
        out.append(line)
    return "\n".join(out)


def render_toc(tokens):
    roots = tokens
    if roots and roots[0].get("level") == 1:
        roots = roots[0].get("children", [])
    if not roots:
        return ""

    def walk(items):
        out = ['<ul class="page-toc">']
        for t in items:
            out.append('<li><a href="#%s">%s</a>' % (t["id"], html.escape(t["name"])))
            if t.get("children"):
                out.append(walk(t["children"]))
            out.append("</li>")
        out.append("</ul>")
        return "".join(out)

    return walk(roots)


def render(page, repo, branch):
    md = None
    if "body_html" in page:
        body = page["body_html"]
    else:
        if page.get("markdown_text") is not None:
            raw_text = page["markdown_text"]
        else:
            with open(os.path.join(ROOT, page["src"]), encoding="utf-8") as f:
                raw_text = f.read()
        text = strip_fence_info(raw_text)
        md = markdown.Markdown(
            extensions=["fenced_code", "tables", "toc", "sane_lists"],
            extension_configs={"toc": {"permalink": False, "slugify": slugify_unicode}},
        )
        body = md.convert(text)
        links = page.get("links", {})
        body = rewrite_links(body, page["src"], repo, branch, links)
        body = body.replace(
            '<pre><code class="language-output">',
            '<pre class="output"><code class="language-output">',
        )

    l10n = L10N[page["lang"]]
    active_key = page.get("nav_id") or page.get("id", "")
    nav_links = "".join(
        '<a class="nav-link%s" href="%s">%s</a>'
        % (" active" if key == active_key else "", href, html.escape(label))
        for key, href, label in l10n["nav"]
    )
    section_items = []
    for key, href, label in l10n["sidebar_sections"]:
        active = active_key == key or (key == "intro" and page.get("section") == "tour")
        section_items.append(
            '<li><a class="%s" href="%s">%s</a></li>'
            % ("active" if active else "", href, html.escape(label))
        )
    section_group = (
        '<div class="sidebar-group"><p class="sidebar-heading">%s</p><ul class="page-toc sidebar-sections">%s</ul></div>'
        % (html.escape(l10n["sections"]), "".join(section_items))
    )

    if page.get("sidebar_html") is not None:
        toc_group = page["sidebar_html"] + section_group
    else:
        toc = render_toc(getattr(md, "toc_tokens", []))
        outline_group = (
            '<div class="sidebar-group"><p class="sidebar-heading">%s</p>%s</div>'
            % (html.escape(l10n["on_this_page"]), toc)
            if toc
            else ""
        )
        toc_group = section_group + outline_group

    target = html.escape(page["switch_href"], quote=True)
    if page["lang"] == "en":
        toggle_html = (
            '<span class="lang active" aria-current="true">EN</span>'
            '<a class="lang" href="%s">\u4e2d\u6587</a>' % target
        )
    else:
        toggle_html = (
            '<a class="lang" href="%s">EN</a>'
            '<span class="lang active" aria-current="true">\u4e2d\u6587</span>' % target
        )

    extra_scripts = ""
    if page.get("api_page"):
        search_js = page.get("search_js_src", "/api/search-index.js")
        extra_scripts = (
            '<script src="%s"></script>\n<script>%s</script>'
            % (html.escape(search_js, quote=True), api_pages.API_SCRIPT)
        )

    return TEMPLATE.format(
        lang=page["lang"],
        title=html.escape(page["title"]),
        description=html.escape(page["description"]),
        theme_script=THEME_SCRIPT,
        menu_label=html.escape(l10n["menu"]),
        home_href="/" if page["lang"] == "en" else "/zh/",
        nav_links=nav_links,
        toggle_html=toggle_html,
        theme_label_light=html.escape(l10n["light"]),
        theme_label_dark=html.escape(l10n["dark"]),
        toc_group=toc_group,
        main_class=page.get("main_class", "content"),
        body=body,
        source_href=page["source_href"],
        source_label=html.escape(page["source_label"]),
        verified=page["verified"],
        style=STYLE + SIDEBAR_CSS + (api_pages.API_STYLE if page.get("api_page") else ""),
        script=SCRIPT,
        extra_scripts=extra_scripts,
    )


def _first_heading(text, fallback):
    for line in text.splitlines():
        if line.startswith("# "):
            return line[2:].strip()
    return fallback


def _first_para(text):
    lines = text.splitlines()
    started = False
    in_code = False
    para = []
    for line in lines:
        if line.startswith("```"):
            in_code = not in_code
            continue
        if in_code:
            continue
        if line.startswith("# "):
            started = True
            continue
        if started:
            if line.startswith("#"):
                break
            if not line.strip():
                if para:
                    break
            else:
                para.append(line.strip())
    return " ".join(para)


def build_doc_links_map():
    links = {
        "docs/main.md": "/",
        "docs/zh-CN/main.md": "/zh/",
        "docs/emo-ui/intro.md": "/guides/emo-ui/intro",
        "docs/zh-CN/emo-ui/intro.md": "/zh/guides/emo-ui/intro",
        "docs/intro/tour.md": "/guides/tour/",
        "docs/zh-CN/intro/tour.md": "/zh/guides/tour/",
        "docs/stdlib.md": "/stdlib/",
        "docs/zh-CN/stdlib.md": "/zh/stdlib/",
    }

    def md_stems(rel_dir):
        full = os.path.join(ROOT, rel_dir)
        return sorted(
            f[:-3] for f in os.listdir(full)
            if f.endswith(".md") and os.path.isfile(os.path.join(full, f))
        )

    for stem in md_stems("docs/intro"):
        if stem != "tour":
            links["docs/intro/%s.md" % stem] = "/intro/%s/" % stem
            links["docs/zh-CN/intro/%s.md" % stem] = "/zh/intro/%s/" % stem
    for stem in md_stems("docs/lang"):
        links["docs/lang/%s.md" % stem] = "/lang/%s/" % stem
        links["docs/zh-CN/lang/%s.md" % stem] = "/zh/lang/%s/" % stem
    for pkg in sorted(model_pkg_names_cached()):
        links["docs/stdlib/%s.md" % pkg] = "/stdlib/%s/" % pkg
        links["docs/zh-CN/stdlib/%s.md" % pkg] = "/zh/stdlib/%s/" % pkg
    return links


def model_pkg_names_cached():
    std_dir = os.path.join(ROOT, "docs", "stdlib")
    return [f[:-3] for f in os.listdir(std_dir) if f.endswith(".md")]


def md_spec(src, out, lang, nav_id, links, section=None):
    full = os.path.join(ROOT, src)
    raw = open(full, encoding="utf-8").read()
    title = _first_heading(raw, posixpath.basename(src))
    summary = api_pages.plain_summary(_first_para(raw), 160) or title
    prefix = "/zh" if lang == "zh-CN" else ""
    if out == "index.html":
        switch_href = "/zh/"
    elif out == "zh/index.html":
        switch_href = "/"
    elif out.startswith("zh/"):
        switch_href = "/" + out[3:].rsplit("/", 1)[0] + "/"
    else:
        switch_href = "/zh/" + out.rsplit("/", 1)[0] + "/"
    source_href = "/" + posixpath.join(posixpath.dirname(out), posixpath.basename(src))
    page = {
        "src": src,
        "out": out,
        "lang": lang,
        "nav_id": nav_id,
        "title": title,
        "description": summary,
        "switch_href": switch_href,
        "source_href": source_href,
        "source_label": "源码" if lang == "zh-CN" else "source",
        "verified": (
            "本页由 <code>%s</code> 构建，英文与中文镜像同步发布。" % src
            if lang == "zh-CN"
            else "Built from <code>%s</code>; the Chinese mirror is published alongside it." % src
        ),
        "links": links,
    }
    if section:
        page["section"] = section
    return page


def markdown_index_text(subdir, lang):
    zh = lang == "zh-CN"
    base_dir = os.path.join("docs", subdir) if not zh else os.path.join("docs", "zh-CN", subdir)
    url_prefix = ("/zh/" if zh else "/") + subdir + "/"
    lines = []
    if subdir == "intro":
        lines.append("# %s" % ("语言指南" if zh else "Language guide"))
        lines.append("")
        lines.append(
            "Emo 语言的完整参考：语法、类型系统、模块与包、并发、网络、测试、原生构建与宏。入门可以先读十分钟的[语言导览](tour.md)，或直接进入 [Web API 参考](%s)。" % (
                api_pages.api_index_href(lang)
            ) if zh else
            "Complete reference for the Emo language: syntax, the type system, modules and packages, concurrency, networking, testing, native builds, and macros. New to Emo? Start with the [ten-minute language tour](/guides/tour/) or jump straight to the [Web API reference](/api/)."
        )
        lines.append("")
    else:
        lines.append("# %s" % ("核心类型指南" if zh else "Core Types Guide"))
        lines.append("")
        lines.append(
            "内置容器与核心数据结构的行为说明。精确的方法签名、参数类型和返回值类型请查阅 [核心语言 API](/zh/api/core/#types)。"
            if zh else
            "Behavioral reference for the built-in containers and core structures. For exact method signatures, parameter types, and return types, see the [Core Language API](/api/core/#types)."
        )
        lines.append("")
    full = os.path.join(ROOT, base_dir)
    for fn in sorted(os.listdir(full)):
        if not fn.endswith(".md") or (subdir == "intro" and fn == "tour.md"):
            continue
        raw = open(os.path.join(full, fn), encoding="utf-8").read()
        title = _first_heading(raw, fn[:-3])
        para = api_pages.plain_summary(_first_para(raw), 180)
        lines.append("- [%s](%s.md) — %s" % (title, fn[:-3], para))
    lines.append("")
    return "\n".join(lines)


def build_all_pages(model, data, args, links):
    pages = []
    for p in PAGES:
        q = dict(p)
        q["links"] = dict(links, **p.get("links", {}))
        pages.append(q)

    # Prose standard-library overview and one page per package guide.
    pages.append(md_spec("docs/stdlib.md", "stdlib/index.html", "en", "stdlib", links))
    pages.append(md_spec("docs/zh-CN/stdlib.md", "zh/stdlib/index.html", "zh-CN", "stdlib", links))
    for pkg in sorted(model_pkg_names_cached()):
        pages.append(md_spec("docs/stdlib/%s.md" % pkg, "stdlib/%s/index.html" % pkg, "en", "stdlib", links))
        pages.append(md_spec("docs/zh-CN/stdlib/%s.md" % pkg, "zh/stdlib/%s/index.html" % pkg, "zh-CN", "stdlib", links))

    # Language introduction and core-structure pages (tour keeps its existing URL).
    intro_dir = os.path.join(ROOT, "docs", "intro")
    for fn in sorted(os.listdir(intro_dir)):
        if not fn.endswith(".md") or fn == "tour.md":
            continue
        stem = fn[:-3]
        pages.append(md_spec("docs/intro/%s.md" % stem, "intro/%s/index.html" % stem, "en", "intro", links))
        pages.append(md_spec("docs/zh-CN/intro/%s.md" % stem, "zh/intro/%s/index.html" % stem, "zh-CN", "intro", links))
    lang_dir = os.path.join(ROOT, "docs", "lang")
    for fn in sorted(os.listdir(lang_dir)):
        if not fn.endswith(".md"):
            continue
        stem = fn[:-3]
        pages.append(md_spec("docs/lang/%s.md" % stem, "lang/%s/index.html" % stem, "en", "lang", links))
        pages.append(md_spec("docs/zh-CN/lang/%s.md" % stem, "zh/lang/%s/index.html" % stem, "zh-CN", "lang", links))

    # Section indexes for /intro/ and /lang/ (and their Chinese mirrors).
    for subdir, nav_id, label_en, label_zh in (
        ("intro", "intro", "Language guide", "语言指南"),
        ("lang", "lang", "Core types guide", "核心类型指南"),
    ):
        for lang, out, title, switch in (
            ("en", "%s/index.html" % subdir, label_en, "/zh/%s/" % subdir),
            ("zh-CN", "zh/%s/index.html" % subdir, label_zh, "/%s/" % subdir),
        ):
            pages.append({
                "src": (
                    ("docs/zh-CN/" if lang == "zh-CN" else "docs/") + subdir + "/index.md"
                ),
                "markdown_text": markdown_index_text(subdir, lang),
                "out": out,
                "lang": lang,
                "nav_id": nav_id,
                "title": title,
                "description": title,
                "switch_href": switch,
                "source_href": "%s/tree/%s/docs/%s" % (args.repo.rstrip("/"), args.branch, subdir),
                "source_label": "源码" if lang == "zh-CN" else "source",
                "verified": "Section index generated from the Markdown files in <code>docs/%s/</code>." % subdir,
                "links": links,
            })

    # Compiler-checked Web API reference.
    for lang in ("en", "zh-CN"):
        zh = lang == "zh-CN"
        pfx = "/zh" if zh else ""

        idx_body, idx_side = api_pages.render_api_index(model, lang)
        pages.append({
            "id": "api-index",
            "out": "api/index.html" if not zh else "zh/api/index.html",
            "lang": lang,
            "nav_id": "api",
            "api_page": True,
            "main_class": "content api-content",
            "body_html": idx_body,
            "sidebar_html": idx_side,
            "title": "Emo API Reference" if not zh else "Emo API 参考文档",
            "description": "Complete API reference for Emo's core language and 43 standard library packages." if not zh else "Emo 核心语言与 43 个标准库包的完整 API 参考文档。",
            "switch_href": "/zh/api/" if not zh else "/api/",
            "source_href": "%s/tree/%s/stdlib/registry" % (args.repo.rstrip("/"), args.branch),
            "source_label": "包源码" if zh else "package source",
            "verified": (
                "类型签名由编译器 AST 和 Emo_check 提取与检查。" if zh else
                "Signatures extracted from the compiler AST and checked by Emo_check."
            ),
            "links": links,
        })

        core_body, core_side = api_pages.render_core_api(model, ROOT, args.repo, args.branch, lang)
        pages.append({
            "id": "api-core",
            "out": "api/core/index.html" if not zh else "zh/api/core/index.html",
            "lang": lang,
            "nav_id": "api",
            "api_page": True,
            "main_class": "content api-content",
            "body_html": core_body,
            "sidebar_html": core_side,
            "title": "Core Language API — Emo" if not zh else "核心语言 API — Emo",
            "description": "Built-in functions, core types and methods, the emo runtime namespace, and memory/GC builtins." if not zh else "内建函数、核心类型与方法、内置 emo 命名空间和内存/GC 内建接口。",
            "switch_href": "/zh/api/core/" if not zh else "/api/core/",
            "source_href": "%s/blob/%s/src/emo_check/emo_check.ml" % (args.repo.rstrip("/"), args.branch),
            "source_label": "类型检查器源码" if zh else "checker source",
            "verified": (
                "方法、内建函数与运行时门签名与 src/emo_check/emo_check.ml 对照生成。" if zh else
                "Method, builtin, and runtime-door signatures mirror src/emo_check/emo_check.ml."
            ),
            "links": links,
        })

        for pkg in model["packages"]:
            name = pkg["name"]
            body_html, side_html = api_pages.render_package_api(model, pkg, args.repo, args.branch, lang)
            nfuncs = sum(len(m["functions"]) for m in pkg["modules"])
            pages.append({
                "id": "api-" + name,
                "out": ("api/%s/index.html" % name) if not zh else ("zh/api/%s/index.html" % name),
                "lang": lang,
                "nav_id": "api",
                "api_page": True,
                "main_class": "content api-content",
                "body_html": body_html,
                "sidebar_html": side_html,
                "title": "%s package API — Emo" % name if not zh else "%s 包 API — Emo" % name,
                "description": api_pages.plain_summary(pkg.get("guide_summary") or name, 160),
                "switch_href": ("/zh/api/%s/" % name) if not zh else ("/api/%s/" % name),
                "source_href": "%s/tree/%s/%s" % (args.repo.rstrip("/"), args.branch, pkg["dir"]),
                "source_label": "包源码" if zh else "package source",
                "verified": (
                    "本页 %d 个模块入口、%d 个顶层函数的签名与全部类型方法、字段均由编译器提取并经 Emo_check 检查。" % (len(pkg["modules"]), nfuncs)
                    if zh else
                    "Signatures across %d module(s) and %d top-level functions, plus every method and field type, extracted from the compiler AST and checked by Emo_check." % (len(pkg["modules"]), nfuncs)
                ),
                "links": links,
            })
    return pages


def build_project_pages(project_model, args, links):
    pages = []
    for lang in ("en", "zh-CN"):
        is_zh = lang == "zh-CN"
        idx_body, idx_side = project_api_pages.render_projects_index(project_model, lang)
        pages.append({
            "id": "projects-index",
            "out": "projects/index.html" if not is_zh else "zh/projects/index.html",
            "lang": lang,
            "nav_id": "projects",
            "api_page": True,
            "project_page": True,
            "main_class": "content api-content",
            "body_html": idx_body,
            "sidebar_html": idx_side,
            "title": "Project API Reference — Emo" if not is_zh else "项目 API 参考文档 — Emo",
            "description": "API reference for reusable packages and module trees under projects/ in Emo." if not is_zh else "projects/ 目录下可复用包与模块树的 Emo API 参考文档。",
            "switch_href": "/zh/projects/" if not is_zh else "/projects/",
            "source_href": "%s/tree/%s/projects" % (args.repo.rstrip("/"), args.branch),
            "source_label": "项目源码" if is_zh else "projects source",
            "verified": (
                "签名从编译器 AST 提取并经 Emo_check 检查；demo/corpus/golden/probe 测试工程不计入公开 API。" if is_zh else
                "Signatures extracted from the compiler AST and checked by Emo_check; test-only demo, corpus, golden, and probe packages are excluded."
            ),
            "links": links,
        })
        for p in project_model["projects"]:
            pid = p["id"]
            body_html, side_html = project_api_pages.render_project(project_model, p, args.stdlib_model, args.repo, args.branch, lang)
            c = p["counts"]
            pages.append({
                "id": "project-" + pid,
                "out": ("projects/%s/index.html" % pid) if not is_zh else ("zh/projects/%s/index.html" % pid),
                "lang": lang,
                "nav_id": "projects",
                "api_page": True,
                "project_page": True,
                "main_class": "content api-content",
                "body_html": body_html,
                "sidebar_html": side_html,
                "title": ("%s project API — Emo" % pid) if not is_zh else ("%s 项目 API — Emo" % pid),
                "description": api_pages.plain_summary(p.get("summary_en") or pid, 160),
                "switch_href": ("/zh/projects/%s/" % pid) if not is_zh else ("/projects/%s/" % pid),
                "source_href": "%s/tree/%s/%s" % (args.repo.rstrip("/"), args.branch, p["project_dir"]),
                "source_label": "项目源码" if is_zh else "project source",
                "verified": (
                    "本页 %d 个公开分组、%d 个模块、%d 个函数/方法签名均经编译器提取与 Emo_check 检查。" % (c["sections"], c["modules"], c["functions"] + c["methods"])
                    if is_zh else
                    "Signatures for %d public groups across %d modules (%d functions/methods) extracted from the compiler AST and checked by Emo_check." % (c["sections"], c["modules"], c["functions"] + c["methods"])
                ),
                "links": links,
            })
    return pages


def make_search_js(entries, public_path):
    js = "window.EMO_API_INDEX=" + json.dumps(
        entries, ensure_ascii=False, separators=(",", ":")
    ).replace("</", "<\\/") + ";\n"
    src = public_path + "?v=" + hashlib.sha256(js.encode("utf-8")).hexdigest()[:12]
    return js, src


def main():
    ap = argparse.ArgumentParser(description="Build the Emo documentation site.")
    ap.add_argument("--out", default=os.path.join(ROOT, "_build", "docs-site"))
    ap.add_argument("--repo", default="https://github.com/emo-lang/emo")
    ap.add_argument("--branch", default="develop")
    ap.add_argument("--extractor", default=None, help="path to a prebuilt extract_api executable")
    ap.add_argument("--api-data", default=None, help="read pre-extracted API JSON from a file instead of running the extractor")
    ap.add_argument("--project-api-data", default=None, help="read pre-extracted project API JSON from a file")
    ap.add_argument("--registry", default="stdlib/registry", help="stdlib registry root passed to the extractor")
    args = ap.parse_args()

    if args.api_data:
        with open(args.api_data, encoding="utf-8") as f:
            data = json.load(f)
        errors = data.get("errors") or []
        if errors:
            sys.exit("build-docs-site: %d type-check error(s) in %s" % (len(errors), args.api_data))
    else:
        data = api_model.run_extractor(ROOT, args.extractor, args.registry)

    plan = project_api_model.build_project_plan(ROOT)
    if args.project_api_data:
        with open(args.project_api_data, encoding="utf-8") as f:
            pdata = json.load(f)
    else:
        pdata = project_api_model.run_project_extractor(ROOT, plan, extractor_exe=args.extractor)

    model = api_model.build_model(data, ROOT)
    args.stdlib_model = model
    project_model = project_api_model.build_project_model(pdata, plan, ROOT, model)
    links = build_doc_links_map()
    index_js, search_js_src = make_search_js(api_pages.build_search_index(model), "/api/search-index.js")
    project_index_js, project_search_js_src = make_search_js(
        project_api_pages.build_project_search_index(project_model), "/projects/search-index.js"
    )
    pages = build_all_pages(model, data, args, links) + build_project_pages(project_model, args, links)
    for p in pages:
        if p.get("project_page"):
            p["search_js_src"] = project_search_js_src
        elif p.get("api_page"):
            p["search_js_src"] = search_js_src

    out = os.path.abspath(args.out)
    # Write pages in place without deleting the output tree (safe to run
    # repeatedly; publish uploads add/replace files as well).
    os.makedirs(out, exist_ok=True)

    built = 0
    for page in pages:
        dest = os.path.join(out, page["out"])
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        rendered_html = render(page, args.repo, args.branch)
        with open(dest, "w", encoding="utf-8") as f:
            f.write(rendered_html)
        built += 1
        # Keep a directory-index copy of the slash-less EmoUI guide URL so
        # /guides/emo-ui/intro resolves on plain static hosts too.
        if page["out"] in ("guides/emo-ui/intro.html", "zh/guides/emo-ui/intro.html"):
            alias_dir = os.path.join(out, page["out"][:-len(".html")])
            os.makedirs(alias_dir, exist_ok=True)
            with open(os.path.join(alias_dir, "index.html"), "w", encoding="utf-8") as f:
                f.write(rendered_html)
            built += 1
        src_path = os.path.join(ROOT, page.get("src", ""))
        if page.get("src") and os.path.isfile(src_path) and not page.get("markdown_text"):
            with open(src_path, encoding="utf-8") as f:
                raw = f.read()
            copy_dir = os.path.join(out, os.path.dirname(page["out"]))
            os.makedirs(copy_dir, exist_ok=True)
            copy = os.path.join(copy_dir, os.path.basename(page["src"]))
            with open(copy, "w", encoding="utf-8") as f:
                f.write(raw)

    search_js_path = os.path.join(out, "api", "search-index.js")
    os.makedirs(os.path.dirname(search_js_path), exist_ok=True)
    with open(search_js_path, "w", encoding="utf-8") as f:
        f.write(index_js)
    built += 1

    project_search_js_path = os.path.join(out, "projects", "search-index.js")
    os.makedirs(os.path.dirname(project_search_js_path), exist_ok=True)
    with open(project_search_js_path, "w", encoding="utf-8") as f:
        f.write(project_index_js)
    built += 1

    logo = os.path.join(ROOT, "public", "assets", "logo.png")
    if os.path.exists(logo):
        shutil.copyfile(logo, os.path.join(out, "logo.png"))
        built += 1

    print("built %d files into %s (%d packages, EN+ZH)" % (built, os.path.relpath(out, ROOT), len(model["packages"])))


if __name__ == "__main__":
    main()
