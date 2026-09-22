# Design tokens

Where every number in this app's look comes from, so the three RealInvoice
surfaces can be kept in step deliberately instead of drifting apart again.

| Layer | Source of truth | Ported from |
|---|---|---|
| **Typography** — type scale, weights, line heights | [twentyhq/twenty](https://github.com/twentyhq/twenty) `packages/twenty-ui/src/theme/constants/Theme{Light,Dark}.ts` + `packages/twenty-front/src/index.css` | commit `a144b2f` (2026-09-22) |
| **Text colour ladder** — the five steps below | same file, `font.color` | commit `a144b2f` |
| **Font files** — Inter, two woff2 subsets | [phravins/realinvoice](https://github.com/phravins/realinvoice) `desktop/frontend/fonts/` | commit `660f4f5` (2026-09-13) |
| **Palette** — accent, surfaces, borders, radii | this repo, `assets/css/app.css` | OSWORKS house palette (see *Not yet aligned*) |

Everything lives in one block at the top of `assets/css/app.css`. Change a value
there and nowhere else; if you change one of the imported values, change it in
the repo named above **first**, then bring it across.

---

## Typography

Twenty sets its document root to **13px** and sizes everything in `rem` off
that. We keep a 16px root — Tailwind's spacing scale is `rem`-based, so moving
the root would shrink every margin, control and icon with it — and express the
same ladder in absolute terms. **The rendered pixel sizes are identical to
Twenty's**; only the arithmetic differs.

| Our utility | Twenty token | Twenty rem | Rendered | Used for |
|---|---|---|---|---|
| `text-2xs` | `font.size.xs` | 0.85rem | **11px** | caps labels — sidebar section titles, stat-card labels, `<.section_heading>` |
| `text-xs` | `font.size.sm` | 0.92rem | **12px** | captions, hints, the line under a page title |
| `text-sm` | `font.size.md` | 1rem | **13px** | **body** — tables, forms, nav, buttons. The default; `body` sets it, so nothing needs to opt in |
| `text-base` | `font.size.lg` | 1.23rem | **16px** | a figure that carries weight — a grand total |
| `text-lg` | `font.size.xl` | 1.54rem | **20px** | — |
| `text-xl` | `font.size.xxl` | 1.85rem | **24px** | stat figures, the sign-in title |
| `text-2xl` | *(above Twenty's ladder)* | — | 28px | nothing should need it |

> **Read the names by role, not by Tailwind's default pixel values.** `text-sm`
> is body text here, exactly as SaladUI and shadcn use it. That is what lets the
> vendored SaladUI components — which hardcode `text-sm` — land on Twenty's 13px
> without patching the dependency.

Weights are Twenty's three: `font-normal` 400, `font-medium` 500,
`font-semibold` 600. Line height is 1.5 for body and captions (Twenty's
`text.lineHeight.lg`), tighter on the display steps.

The font is **Inter**, self-hosted from `priv/static/fonts/` — the same two
woff2 subsets the Office Console ships, copied from that repo rather than
re-cut. The `latin-ext` subset is what carries the rupee sign, which every
amount in this app uses, so it is not optional.

Digits are `tabular-nums` inside every `<table>` and every `<.detail_list>`, so
amounts, quantities and tax rates line up down a column.

## The text colour ladder

Hierarchy in this app is carried by **colour, not size**: a body line, a caption
and a column header are all 13px and differ only in how far down this ladder
they sit. These are Twenty's `font.color` values verbatim.

| Step | Utility | Light | Dark | Used for |
|---|---|---|---|---|
| primary | `text-foreground` | `#333333` | `#ebebeb` | body text, table cells, active nav |
| secondary | `text-muted-foreground` | `#666666` | `#b3b3b3` | supporting copy, row labels, inactive nav |
| tertiary | `text-tertiary-foreground` | `#999999` | `#818181` | table column headers, page subtitles, hints |
| light | `text-faint-foreground` | `#b3b3b3` | `#666666` | caps section labels, placeholders |
| extraLight | `text-disabled-foreground` | `#cccccc` | `#4c4c4c` | disabled text |

Twenty writes these as `color(display-p3 0.2 0.2 0.2)` and so on. For neutral
greys the display-p3 and sRGB values coincide, so `0.2 → #333333` exactly; the
hex above is the same colour, in a form Tailwind and the rest of this file can
use.

### Role assignments taken from Twenty

| Element | Spec | Twenty's source |
|---|---|---|
| Page title | 13px / 500 / primary | `PageHeader.tsx` |
| Nav item, inactive | 13px / 400 / secondary | `NavigationDrawerItem.tsx` |
| Nav item, active | 13px / 500 / primary | same |
| Sidebar section label | 11px / 600 / light, uppercase | `Label.module.scss` (`.label` + `.default`) |
| Table column header | 13px / 400 / tertiary | `RecordTableHeaderCellContainer.tsx` |
| Table cell | 13px / 400 / primary | inherits the 13px root |

## Spacing and radius

Spacing is Tailwind's default 4px step (`--spacing: 0.25rem` against a 16px
root), which is the 4/8/12/16/24/32 scale both reference apps use — Twenty's
`themeSpacing` is literally `multiplicator * 4px`.

Radius comes from `--radius: 0.375rem` (6px) and the `--radius-*` steps derived
from it in `@theme inline`. Twenty's ladder is 2/4/8/16/20px and the Office
Console's is 6/6/8px; ours sits between them and has **not** been changed by
this pass.

## Not yet aligned

Stated plainly so nobody reads this document as a claim of full parity:

  * **Palette.** The accent is still the OSWORKS rust `#c1571f` on warm cream;
    Twenty's is a blue on neutral grey, and the Office Console's is a near-black
    "primary" on zinc. Only the *text* ladder above was taken from Twenty.
  * **Density.** Twenty's table rows are 32px; ours are taller, and the filter
    bar and page padding are ours.
  * **Structure.** The top bar, sidebar footer, and the Nodes admin screen's
    table-vs-rows treatment have not been reworked.
