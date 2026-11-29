# Step 106 — Theme and placed style

**Milestone:** M46 — EmoUI v3: the production surface · **Prereq:**
step 105 (text layout) · **Related:** `docs/emo-ui.md` (§3, Layer 4),
`docs/emo-ui-missing.md` (§2, §3), `projects/emo-ui/` · **Status:**
landed (2026-11-29) — T106.1–T106.6.

## Why this step exists

Colour, type and borders landed in step 100, but they are six values an
application threads by hand into every `Style`. A screen with forty
controls decides its ink and fill forty times, and a dark variant means
editing all forty. The assessment names the gap (`docs/emo-ui-missing.md`
§3): "there is still no theme or cascade — a palette is a value the
application threads, not a `Theme` the core merges". It names two more
paint and placement gaps beside it: no corner radius, visibility or
opacity, and no element placed at explicit coordinates beyond the
overlay's shared frame.

## Goal

A **`Theme` value** the core merges at `view` time, so a palette is said
once; `radius`, `opacity` and `visible` as paint properties on `Style`;
and **explicit placement as a style**, so a child floats at a point
inside its container without a new node class.

## Decisions settled here

- **A theme is a value merged in `view`, not a cascade.** `Theme` maps a
  small set of role names (`ink`, `fill`, `muted`, `accent`, `danger`)
  onto `Look` values. `ui.with_theme(theme, root)` walks the tree once at
  build time and resolves each node's role-bearing `Look` into the
  concrete one it already carries, so every backend paints what it
  painted before and learns nothing. There is no selector matching, no
  implicit inheritance and no ambient theme: a component still takes its
  theme as an argument, and the tree the reader sees is the tree the
  backend paints.
- **Paint properties go on `Style`, placement among them.** `Style`
  grows `with_radius`, `with_opacity` and `with_visible`, each a paint
  fact the backend maps — CSS `border-radius`/`opacity`/`visibility`,
  AppKit's `cornerRadius` and `alphaValue`, GTK's CSS provider, the
  framebuffer's own blend. A radius the terminal cannot draw is merely
  not drawn; there is no error for an honored-in-part property, because
  every backend already accepts that split.
- **Explicit placement is a style, not a node.** `with_float(x, y)` takes
  a child out of its container's flow and places it at a logical point
  inside the container's frame — the one placement the overlay's
  shared-frame rule cannot express (`docs/emo-ui-missing.md` §2). A
  `Float` node would duplicate child handling, layout and the diff for a
  point; a style is what the placement is. Backends map it to absolute
  positioning inside their frame.
- **Visibility keeps identity.** `with_visible(false)` paints nothing and
  still occupies the node's place in the diff, so a hidden node that
  returns keeps its element, its focus and its scroll position. This is
  the difference from dropping the child from the tree, which the diff
  already handles and which loses that identity.
- **The theme does not ship a component library.** `theme_light` and
  `theme_dark` are two values the corpus pins; a richer palette is an
  application's own `Theme`. This step adds no visual identity of its
  own, only the mechanism an identity is said through.

## The surface

```emo
class Theme {
  def ink() ui.Look
  def fill() ui.Look
  def muted() ui.Look
  def accent() ui.Look
  def danger() ui.Look
  def with_ink(l ui.Look) Theme
  // ... one copy per role
}

def ui.theme_light() Theme
def ui.theme_dark() Theme

// Resolve role-bearing Looks into concrete ones, once, at build time.
def ui.with_theme(t Theme, root ui.Node) ui.Node

def with_radius(r Float64) ui.Style
def with_opacity(a Float64) ui.Style
def with_visible(on Bool) ui.Style
def with_float(x Float64, y Float64) ui.Style
```

## Acceptance

- A theme corpus renders one screen under `theme_light` and
  `theme_dark`; its debug form and SVG are byte-identical on the
  interpreter and all five compiled targets, because the resolution
  leaves concrete `Look`s in the tree.
- A placement corpus floats a child at a point inside an overlay and
  another inside a column; the terminal and the text legs pin the
  resolved positions, and each raster backend pins its own.
- `with_visible(false)` keeps a node's element across a patch: the
  retained browser golden shows the hidden node continuing, not replaced.
- `dune build` and `@fmt` clean; `no_wrap`-era goldens byte-unchanged
  where no theme is used.

## Tasks

- [x] **T106.1** — `Theme` with its five roles and the `with_*` copies;
  `theme_light`/`theme_dark`; core assertions for the copy and the
  defaults.
- [x] **T106.2** — `ui.with_theme`: one pre-order walk that resolves
  role-bearing `Look`s into concrete ones, with no backend change; a
  test that the tree's bytes change exactly at the roles.
- [x] **T106.3** — `with_radius`, `with_opacity`, `with_visible` on
  `Style`; `css.emo` maps them; the terminal ignores radius and pins the
  rest.
- [x] **T106.4** — `with_float(x, y)`: the diff keeps identity by
  position; each backend places the floated child inside its frame; the
  framebuffer and Wayland hit tables learn the offset.
- [x] **T106.5** — The theme corpus and the placement corpus, pinned on
  the interpreter and all five targets, wired into the umbrella gate.
- [x] **T106.6** — The package references EN and zh,
  `docs/emo-ui-missing.md` §2/§3 revised, the plan and task trackers, the
  milestone close, and `CHECK.md`'s record.

## Risks

- **A theme that resolves at build time re-runs the walk.** `with_theme`
  walks the tree once per `view`. The retained diff still compares the
  resolved tree, so nothing downstream changes, but a very large tree
  pays one extra walk; the alternative — a role node the backends
  resolve — puts the palette in every backend, which is worse.
- **Opacity blends a child over what is behind it.** The framebuffer and
  the text legs have no compositor; the terminal cannot blend at all.
  Each backend paints what it honors, and the corpus says which is which
  rather than promising a pixel-identical result.
- **A floated child in a GTK box.** GTK's box model has no absolute
  placement; the backend may need a `GtkFixed` overlay or a margin
  approximation. The risk is named here because it is the one backend
  whose placement will not be exact without an extra container.
- **Hiding a focused node.** `visible(false)` on the focused field leaves
  focus on a node that paints nothing; the application owns focus, and
  this step does not reassign it. The reference says so, and the focus
  model's next round can decide whether a hidden node may hold focus.
