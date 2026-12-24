# Design: “Ivory & Petrol”

The app gets a calm character from the materials of a piano instead of gray, black and white. A preview of the color
profiles is in [design/color-profiles-preview.html](design/color-profiles-preview.html).

## Principles

- While practicing, only score, keyboard and controls are visible. A learning path always shows **one** next step.
- Explanations go behind a small ⓘ instead of standing on the page as gray text.
- The system accent color replaces the accent color of an app on macOS. The character therefore comes from
  `Theme.Palette`, not from `.accentColor` or `.tint`.
- Correct and wrong are never shown by color alone, always with ✓/✕ or a shape. Text is at least 12 pt with a contrast of
  at least 4.5 : 1.
- No imitation of other apps: no mascots, no foreign brand colors.

## Colors (`Theme.Palette`)

| Role | Token | Light | Dark |
|---|---|---|---|
| Page background | `page` | #F6F2EA | #15181A |
| Sidebar | `sidebar` | #EDE7DB | #1B1F22 |
| Card | `card` | #FFFDF9 | #20262A |
| Raised area (popover, hover) | `raised` | #FFFFFF | #262D32 |
| Lines, borders | `line` | #E4DCCD | #2E363B |
| Track (empty progress bar) | `track` | #E9E2D5 | #2E363B |
| Selected segment on `track` | `segmentSelected` | #FFFFFF | #46525A |
| Text | `ink` | #1E1C19 | #EEE8DC |
| Secondary text | `inkSoft` | #6A6258 | #A39B8E |
| Pale text (disabled only) | `inkFaint` | #9A9184 | #6F6A62 |
| Text of disabled buttons | `inkDisabled` | #807769 | #8A847A |
| **Petrol**: main button, selection, next key | `brand` | #1F6E78 | #5DB7C2 |
| Text on petrol | `onBrand` | #FFFFFF | #0E2226 |
| Soft petrol area | `brandSoft` | 12% | 18% |
| **Brass**: stars, medals, reward | `brass` | #B08A3E | #D9B26A |
| **Ochre**: due items | `attention` / `attentionSoft` | #A4561E | #E89A5C |
| Record button | `record` / `onRecord` | #C23A4D | #B83A4A |
| Correct (with ✓) | `correct` / `correctInk` | #2E8B57 / #22744A | #5BC08A / #7BD3A2 |
| Wrong (with ✕) | `wrong` / `wrongInk` | #C2453A / #A8382E | #EB7A6E / #F29B90 |
| Heard (neutral) | `heard` | #8A8378 | #9C958A |
| White key | `ivoryKey` | #FFFDF7 | #EEE8DC |
| Edge of a key | `keyLine` | #D8D0C2 | #9C958A |
| Black key | `ebonyKey` | #1E1C19 | #0B0C0D |
| Right / left hand | `rightHand` / `leftHand` | `brand` / #B7791F | `brand` / #E2A855 |

Petrol is reserved for the one main button of a page, the selection and “next”. Brass is only for rewards, ochre only for
due items, green and red only for feedback. The older semantic names (`Theme.correct`, `Theme.warm` …) remain as aliases;
new code uses `Theme.Palette`.

## Type (`Theme.Typo`, system fonts only)

| Role | Token | Font |
|---|---|---|
| Page title | `display` | New York, 30 pt, semibold |
| Section and piece titles | `title` | New York, 22 pt, semibold |
| Titles in header bars | `titleSmall` | New York, 18 pt, semibold |
| Card title | `heading` | SF Pro, 16 pt, semibold |
| Body text | `body` | SF Pro, 15 pt |
| Secondary | `meta` | SF Pro, 13 pt, `inkSoft` |
| Small (minimum) | `small` | SF Pro, 12 pt |
| Numbers | `number` | SF Rounded, bold, monospaced digits |
| Buttons | `button` | SF Rounded, 14 pt, semibold |

Scores use Bravura.

## Components (`App/Pianostride/Design/`)

- `PageHeader`: serif title, at most one short subtitle, optionally an ⓘ (`InfoTip`) and one action on the right.
- `.card()`: `card` area, `line` border, corner radius 14.
- Buttons: `.twPrimary` (petrol, one per page), `.twSecondary` (border), `.twQuiet` (text only), `.tw(.link)`,
  `.tw(.inline)`, `.tw(.record)`.
- `TwSegmented`, `TwProgressBar`, `TwBadge`, `SectionTitle`, `StatTileRow`, `EmptyState`.
- `TwDivider` instead of `Divider()`; the latter only in menus.
- `.twSheet()` frames every sheet.
- `AppSidebar`: ivory area, selection as a petrol pill, profile at the bottom.

## Rules for a page

1. One serif title that is not repeated in the toolbar.
2. No permanent tip banners. `InfoBanner` only if something has to be done.
3. Explanations go behind the ⓘ, or are left out if the page is clear without them.
4. At most one `inkSoft` line per card; nothing important below 12 pt.
5. One main button per page.
6. Empty pages use `EmptyState`.

## Lessons, practice and games

They open in the whole app window instead of a sheet (`AppModel.activity`, `ActivityHost`), without sidebar and toolbar.
“End” at the top left leaves the activity. The page below stays as it was. The app never switches to macOS full screen on
its own.
