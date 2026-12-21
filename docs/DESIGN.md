# Agent Sweeper — Interface design

Source: the "Agent Sweeper — GUI" canvas on claude.ai (private). The markup of each screen is copied into `docs/design/*.dc.html` — opening them in a browser will **not** render them correctly (the runtime is missing), so **read the markup** to get the exact layout, colors, spacing and copy. Screen 16 (`Onboarding.dc.html`) holds every EN/VI string of the onboarding and the light/dark palettes in its `<script>`.

Style: **console**: near-black background, amber accent, monospaced labels, small corner radii, uppercase mono status labels. In SwiftUI: build the interface from the tokens below, never from default system colors.

**Dark contrast.** The dark values are lighter than the original artboards: body text (`text`, `body`, `secondary`, `muted`) stays at 4.5:1 or more on every background it sits on (`muted` on `accentSoft` included), `faint` (also the outline of an unticked checkbox in dark) stays at 3:1 on `surface`, and cards (`surface`), rules (`line`) and borders step up from `bg` so groups read as groups. Where the artboards differ, the tokens here win.

## 1. Color tokens

Every color comes from `Palette` in `Sources/Design/Theme.swift`.

| Token | Dark | Light | Used for |
|---|---|---|---|
| `outer` | `#05060A` | `#E9E6DE` | Outer background (mockups only) |
| `bg` | `#0B0C10` | `#F7F6F2` | Main content background |
| `panel` | `#12141B` | `#F0EEE8` | Title bar, table headers |
| `sidebar` | `#161922` | `#F0EEE8` | Sidebar of the main window, tab column of the Settings popup |
| `surface` | `#14161D` | `#FFFFFF` | Cards, groups, sheets, menus |
| `line` | `#22252F` | `#ECEAE3` | Rules inside tables/groups |
| `border` | `#2C303B` | `#E2DFD6` | Card borders |
| `control` | `#474C59` | `#D3CFC4` | Button and input borders |
| `faint` | `#666C7A` | `#B5B1A6` | Separators between meta items, the used part of the disk bar, dashed border of unselectable checkboxes |
| `text` | `#E8E6DE` | `#1C1B18` | Primary text |
| `body` | `#D2D0C7` | `#3D3B35` | Body text |
| `secondary` | `#AEACA4` | `#6B6960` | Secondary text |
| `muted` | `#9C9A92` | `#75736A` | Mono labels, column headers |
| `accent` | `#F5A524` | `#A25E00` | Text, borders, icons and links in the accent color, selected item, checkboxes |
| `accentFill` | `#F5A524` | `#F5A524` | Fill of the primary button, checkboxes, switches and progress bars |
| `accentSoft` | `#3A3022` | `#F1E1C5` | Background of the selected sidebar item |
| `accentFillDisabled` | `#332D1C` | `#EFE6D4` | Disabled primary button (sheet with an unticked gate) |
| `accentHover` | `#FFC765` | `#7A4700` | |
| `accentBg` | `#211B10` | `#FDF1DC` | Background of the selected item, ticked rows, branch chips |
| `accentBorder` | `#5A4A28` | `#EBC98A` | |
| `onAccent` | `#0B0C10` | `#0B0C10` | Text on `accentFill` and `dangerFill` |
| `hover` | `#FFFFFF` alpha .06 | `#1C1B18` alpha .04 | Wash over table rows and group headers under the mouse |
| `safe` / `safeBg` | `#7BD88F` / `#132A1B` | `#2E7D46` / `#E5F2E8` | SAFE label |
| `review` / `reviewBg` | `#E6C84F` / `#2A2411` | `#8A5A00` / `#FBF0D6` | TO REVIEW label, warnings |
| `keep` / `keepBg` | `#AEACA4` / `#252833` | `#6B6960` / `#ECEAE3` | KEPT label |
| `danger` | `#FF6B6B` | `#C9372C` | Permanent deletion, critical |
| `impactHigh` | `#F0884A` | `#A9480F` | Third step of the impact meter of running processes (green `safe` → yellow `review` → orange `impactHigh` → red `danger`); used for nothing else |
| `dangerFill` | `#FF6B6B` | `#FF6B6B` | Fill of the danger button |
| `dangerFillDisabled` | `#45282B` | `#F1D3D0` | Disabled danger button |
| `dangerSheetBg` / `dangerSheetBorder` / `dangerSheetLine` | `#1A1012` / `#6A3034` / `#3A2427` | `#FCF1F0` / `#EDBDB8` / `#F3DAD7` | Box of a destructive sheet, critical banners |
| `warnBannerBg` | `#1F1B0E` | `#FDF6E3` | Warning banner (review-tinted) |
| `infoBannerBg` / `infoBannerBorder` | `#112016` / `#2C4E36` | `#EEF6F0` / `#C7E1CE` | Info banner (safe-tinted) |
| `scrim` | black alpha .6 | `#1C1B18` alpha .35 | Dim behind a sheet |
| `shadow` | black alpha .6 | black alpha .18 | Shadows |
| `knob` | `#E4E2DA` | `#FFFFFF` | Knob of the pill switch |
| `catSimulators` | `#A78BFA` | `#6D4FD6` | iOS Simulators in charts (hero stacked bar and its legend) |
| `catCaches` | `#3CC6B8` | `#14897D` | Caches & downloads in charts |
| `catSessions` | `#F47CC0` | `#C2458C` | Session history in charts |
| `catBuild` | `#5B9CF6` | `#2F6FD6` | Xcode build cache in charts |
| `catWorktrees` | `#C3D46A` | `#6E7D12` | Git worktrees in charts |
| `catAgentData` | `#94A3B8` | `#5E6B7E` | Unused agent data in charts |

Primary button: `accentFill` `#F5A524`, text `onAccent` `#0B0C10` (both themes). Danger button: `dangerFill` `#FF6B6B`, text `#0B0C10`. Secondary button: `surface` fill, `control` border. Outline button: `surface` fill, 1px `accent` border, `accent` text, `accentBg` when pressed; only for the page header's Rescan.

**Use solid accent sparingly.** A solid `accentFill` area is kept for the one main action of a screen (the primary button) and for small controls (checkboxes, switches, progress bars). Selection uses the soft tint `accentSoft`, never a solid fill. Charts that compare categories use the category colors (`cat…`), never shades of the accent: the accent means "act here", not "this is data". The category colors avoid yellow, green and red so they are never read as review, safe or danger.

## 2. Type

- The app uses the system fonts: **SF Pro** for text and **SF Mono** for mono, at the sizes and weights below. No font file ships with the app. (`Typo` would use IBM Plex Sans/Mono if `IBMPlex*` font files were bundled; the artboards are drawn in IBM Plex.)
- Sizes: page title 15/600; group title 14/600; body 13; small 12; caption 11; sheet title 17/700; mono label 10.5 semibold, uppercase, letter-spacing .05–.08em; mono column header 10.5 medium; mono path 11; hero number 40/700; card number 24/700; onboarding H1 24/600.
- Mono is used for: paths, branches, UDIDs, table column headers, status labels, the `agent/sweeper` wordmark (`agent` in accent, `/` muted).
- Numbers use `tabular-nums` (`monospacedDigit`).

## 3. Shapes

Corner radius: cards/groups/sheets 4px, buttons/chips/labels 3px, switches pill-shaped; the Settings popup 10 (§7). 1px borders. Shadows only on windows, sheets, menus, notifications, and the action bar while it is pinned to the bottom. Icons: thin SF Symbols, or 1.5 strokes as in the markup.

## 4. Components

- **Sidebar** (by default just wide enough that the longest name and the widest size are not cut, in the current language and font, at least 240px; drag the right edge to resize between 200 and 380px, double-click the edge to go back to the default width; a dragged width is remembered): the logo lockup (28px mark, its left edge aligned with the icon column of the rows below, 10px from the text like the rows, + the `agent/sweeper` wordmark, see §6; clicking it goes to the Overview, pointing-hand cursor; the version number, mono 10 `muted`, right-aligned with the numbers column, for example "v1.0.0"; on hover the text turns `accent` and underlined, tooltip "What's new in Agent Sweeper <version>", click opens the changelog page), "Overview", then the list grouped by what cleaning gives back: the group **Free up disk** (mono 10.5 semibold uppercase title in `body`, on the right the size the group could free in mono 11 `accent` — safe + to review items of the six agent categories; kept items and the user's own files never count; a tooltip says so — and under it the line "Files agents left on your SSD" in `muted`) with the 6 categories (icon + right-aligned numbers), then the subgroup "Your own files · not from agents" (11, `secondary` semibold + `muted`) with Installers and Screenshots (§8). A second group, **Free up RAM & energy** (SPEC §15), joins once the Running pages exist; it is hidden while `processes.enabled` is off. The list scrolls (with a scroll bar) when the window is too short (960×560); Settings and the disk stay at the bottom; the selected item has an `accentSoft` background; its icon, name and numbers keep their usual colors (no solid fill, no dark text). Every name has the same size 13; long names are cut with "…", never shrunk. A category being scanned shows a spinner instead of its numbers. At the bottom, below a full-width `line` rule: "Settings" (never cut, even at the 200px minimum width) and, on the same row at its right, the appearance switch (three 20pt icon buttons in a `border` outline: Match system `circle.lefthalf.filled`, Light `sun.max`, Dark `moon`; the chosen one has an `accent` icon on an `accentSoft` fill, like the selected sidebar item, the others `muted`; tooltips "Match system" / "Light" / "Dark"; same setting as Settings › Appearance, applied at once), then the startup disk (name, a still LIVE dot while live readings run, "X free"; a bar that turns red below the warning threshold) + the mono line "975/995 GB · DATA 51 GB free" and, when ≥ 100 MB, "+X macOS can free".
- **Content column**: header, table and action bar at most 1200pt wide, centered when the window is wider (fullscreen), 24px margins. Space from header to content: 28px on the Overview, 24px on category pages (bottom 20/16px).
- **Page header**: title + secondary line (ellipsis, full text in its tooltip; on a category page it holds only facts, "25 simulators · 74.2 GB", with where the page looks and how it cleans in the tooltip; hovering the title or subtitle shows everything), a scan stamp right before Rescan / Refresh ("Scanned 12 min ago" / "Updated 2 min ago", `small`, `secondary`, `review` once stale, exact time in its tooltip, hidden in a narrow window rather than cut, so the title and subtitle keep their room), the Rescan button (outline button: `accent` border and text, so it stands out a little from the gear), and **always a Settings (gear) button at the far right on every page** (Overview, every category, including a category page that is off). Never wraps.
- **Page summary** (`PageSummaryView.swift`, every category page, under the header and below any banner): one `surface` card split by 1px `border` hairlines into three equal columns, each with a mono 10.5 semibold uppercase label and an icon, a title (14 semibold, `text`) and a detail line (`small`, `secondary`). **The problem** (`review`): count and size of what the page found, and the reason given most often ("Most common: Worktree deleted (229)"). **What you get** (`safe`): the `safe` size ("≈ 30 GB of SSD back"), "X back now, up to Y after review" when there is both, "Up to X after review" when only `review` is left, a count when sizes are not measured yet; with nothing to clean, "Nothing to clean right now" and the last cleanup of the category from the history. Its detail says what cleaning costs (Trash, rebuilt, cannot be undone…). **What to do** (`accent`): the main action and the category's safety rule (the text the info banners used to carry), then one button: "Select N safe" (primary; switches to the Safe filter and selects exactly the `safe` items, never a kept one), else "Review N" (secondary; switches to To review, selects nothing), else "Show N kept" (secondary; switches to Kept). On a Running page whose only rows to review are extra copies one agent app holds: "Quit and reopen <app>…" (secondary; opens a confirmation alert). On a Running page whose only rows to review are sessions an app holds: "N sessions to review run in <app>", "Close them in their app" and "Review N". While the category is scanned the columns show placeholder bars and no numbers; an empty page keeps only the problem column ("Nothing found"); a "Your files" category that is off has no summary. The info banners are gone; warning banners stay for what must not be missed: permanent deletion (Simulators), files deleted with a worktree, sign-ins in agent folders, and a Desktop synced by iCloud (Screenshots). "Select N safe" replaces the selection, so nothing hidden by the Safe filter stays selected. The last-cleanup line ignores dry runs and keeps manual and automatic runs apart.
- **Page order**: banners first (results, scan errors, warnings, notes such as unheld simulators), then the page summary, then the list toolbar, then the groups. Same on category pages and Running pages.
- **List toolbar**: right above the first group, the segmented filter Safe / To review / Kept / All (with counts) on the left; on the right "Expand all" / "Collapse all" (small `secondary` text with a chevron; "Collapse all" when every group shown is open) and "Group by" + its menu.
- **Group card**: the first 3 groups start open and the rest collapsed, and so do kept-only context groups (the single list of "No grouping" always starts open); a group keeps the start state it got when it first showed, so a re-sort never opens or closes it; opening or closing one is remembered for the page during the session. The group checkbox sits in a 40px column, aligned with the rows' checkboxes; then the repo/folder/app icon, the name + branch chip + a status label when the whole group is kept for one short reason ("Claude is open", a `keep` label right next to the name), the meta line (mono path · provider icon (GitHub / GitLab / Bitbucket, otherwise a generic icon) + only the repo name ↗, the full remote on hover · Reveal in Finder). Links in the meta line use the `body` tone and brighten to `text` on hover; the branch chip has a `control` background and `body` text; accent is kept for the group icon and things that need attention. On the right, the count/size of the rows the current filter shows (Simulators and Git worktrees: count · size, e.g. "22 simulators · 61.3 GB", "45 worktrees · 52.1 GB"; other pages: the size), so the header always adds up to the rows below it on every page; the sidebar and category cards show the total size + tier labels as counts ("42 safe", "6 kept"), and a chevron at the right edge (down when open, right when collapsed). Clicking any empty part of the header expands/collapses it. Inside is the table: 40px checkbox column, name + reason line, size (right-aligned), last used, safety, a small chevron at the right edge of each row. Git worktree table: name + branch, status, size, idle (sorted by idle by default), safety; a worktree without a branch has no secondary line (the status is not repeated). Last line of a group: a summary of the hidden part ("+16 more simulators"), indented to the name column. When the filter hides items of the group, one more line says what and how much, by tier, in `muted` ("Not shown here: 7 kept · 57.6 GB"), followed by a "Show all" link in `accent` that switches the page to All. A context group (all kept, shown under Safe / To review) shows every row and has no such line. On Running pages context groups only appear next to groups that match the filter: with nothing safe (or nothing to review), that filter shows no group, only "Nothing matches this filter."
- **Sortable column headers**: click to sort the rows inside each group. A page always has one sorted column, Size ↓ by default (Git worktrees: Idle ↓). Clicking another column sorts by it in its natural direction (size, last used, idle time: descending; name, reason, safety: ascending); clicking the sorted column again reverses it. The sorted column is in `accent` with a ↓/↑ arrow. Empty values always come last.
- **Table rows**: the item name in plain text (13, regular), not bold; only group names are bold. An item's short status (e.g. "Deleted" for the transcript of a removed worktree) is a neutral label right next to the name, and the secondary line does not repeat it. Paths on the secondary line are shortened from the project folder: `~/Developer/pixel-lab/.claude/worktrees/x` → `…/pixel-lab/.claude/worktrees/x` (a project directly in the home folder keeps `~/pixel-lab/…`); the detail panel always shows the full path. Clicking a row opens its detail panel right below it (click again to close; the chevron turns down and `accent`). The open row and its panel stand out: `line` background (or `accentBg` when selected), a 3px `accent` bar on the left edge, a 1px `accentBorder` border; only the checkbox selects/deselects. The detail panel is a grid of mono labels + values: Location, Repo, Size, Last used, Why, Details, Owner app, Also touches (only rows with data); one consequence line per action (Trash / deleted outright / `git worktree remove` / `prune` / `simctl delete` in `danger` because it cannot be restored; `keep` items say "Never cleaned"); the buttons Select or Deselect, Show in Finder, Copy path. Rows are indented one level from the group header to show the hierarchy: a row's checkbox sits right below the group icon, and the item name starts aligned with the group name (40px checkbox column + 18px icon + 10px gap); column headers, the "+N …" line and the detail panel follow that edge. An unselectable checkbox (a Kept item) has a dashed `faint` border, no fill, 70% opacity and a "not allowed" cursor; clicking it does nothing.
- **Cursor & hover**: everything clickable (buttons, links, checkboxes, group headers, rows, column headers, filters, menus) shows the pointing-hand cursor; the sidebar edge uses the resize-left-right cursor. Table rows and group headers get the `hover` wash under the mouse. Disabled controls keep the normal cursor.
- **Action bar**: a `surface` card with 4px corners right below the content, holding "Selected N · X GB", a "Show in Finder" button and the main action button (colored by consequence: accent for safe/Trash, danger for permanent deletion), with "…" when it opens a sheet. With short content the bar sits right under the last group; with long content it pins to the bottom of the scroll area with a shadow separating it from the content below. That way the button is always near the content, even in fullscreen.
- **Scanning state**: the header's secondary line becomes a spinner + "Scanning · N of M categories done" in `accent`, a 3px progress bar runs along the bottom edge of the header (with a sweeping highlight), and the Rescan button becomes a spinner + "Scanning…" and cannot be clicked. The sidebar shows a spinner on unfinished categories. Overview: an unfinished card shows a "SCANNING" label with a spinner and dims the old numbers (opacity .45); the hero dims its number and says the numbers update as each category finishes; the clean button is locked until the scan is done. While scanning no card changes size or position: the hero's secondary line always keeps room for both sentences, cards keep room for the trend line and sparkline (even without data), descriptions are always 3 lines tall, and the "New writes since …" part + Rescan stays (button locked) until the category is done. A category page being scanned: old groups are dimmed and not clickable, the action button is locked; without data yet, a spinner in the middle of the page.
- **Banner**: info (`infoBannerBg`) or warning (`warnBannerBg`) with an icon. Category pages use the page summary instead of info banners; warning banners remain (see Page summary), as do scan errors, results and unheld simulators.
- **Dev banner**: in the dev build only, a strip at the top of the window on `warnBannerBg` with an `accentFill` tag: "Dry run — nothing is really deleted", or "Dev build — real actions only inside <home>" with a fake home and real actions.
- **Tier label**: mono uppercase, 3px corners: `SAFE` / `TO REVIEW` / `KEPT`, or a short reason (`IN USE`, `CURSOR IS OPEN`). Exception: the time tag of a session group on Running pages is lowercase and compact ("active 2h ago", "started 5m ago").

## 5. Screens (files in `docs/design/`)

Artboards are drawn in English only; the app's Vietnamese copy lives in `Resources/Localizable.xcstrings`, with no artboards of its own. Numbers use the English format (30.2 GB). The artboards are dark; when implementing, every string has EN/VI and every color comes from a token so that the light theme works too.

| # | File | Content |
|---|---|---|
| 1 | `Main.dc.html` | Overview: safe-to-clean hero + before/after disk bar, 6 category cards, Cleanup history |
| 1c | `OverviewLive.dc.html` | Overview as built: a stacked bar per category in the hero (one category color each, the same color in the legend), a 7-day free space chart (warning threshold, cleanup markers, LIVE point, tooltip on hover; clicking a marker or a history line opens the Cleanup history sheet; each line of the Cleanup history card only has the time, "items · category · size" (no ids or folder names; the sheet lists the paths) and a mono command chip on `control` with `body` text, `reviewBg` with `review` text on errors), live free space, "Scanned N minutes ago", sparklines on the cards, a "Changed" card (FSEvents) with a Rescan button. Layout: hero; a row with the chart (2 columns) + the Fast growth card (1 column); 6 category cards; the Your files group (Installers, Screenshots); the Cleanup history card full width at the bottom of the page |
| 1d | `HistorySheet.dc.html` | The Cleanup history sheet, opened from a cleanup marker on the chart, a line of the Cleanup history card, or "See all": grouped by cleanup, newest first; the clicked cleanup has an `accentBg` background, an `accentBorder` border and a 3px accent bar; each record has its result, path, category · action · reason, size; read-only, Close button (Esc) |
| 2 | `Category.dc.html` | iOS simulators grouped by repo (demo-app / No repo), action bar right under the last group |
| 2b | `Scanning.dc.html` | Overview while scanning: progress bar, 2 of 6 done, spinners in the sidebar and on cards, dimmed numbers, clean button locked |
| 2c | `RowDetail.dc.html` | Simulators: sorted by Size ↓, the first row's detail panel open, one row hovered, the sidebar edge being dragged |
| 3 | `Confirm.dc.html` | Bulk clean sheet, grouped by consequence |
| 4 | `MenuBar.dc.html` | Menu bar while the disk is almost full |
| 5 | `Settings.dc.html` | The Settings popup over the main window, General tab: language, appearance, project folders, thresholds (idle, merged worktrees, old data), categories, safety, login, menu bar. 6 `SettingsAuto` and 22 `SettingsFiles` are the two other tabs of the same popup |
| 6 | `SettingsAuto.dc.html` | Settings › Automatic: automatic cleaning, 60-second notice, categories cleaned automatically, disk alerts |
| 7 | `Notifications.dc.html` | 4 notifications: automatic cleaning about to run, below the threshold, critical, cleaned automatically |
| 8 | `Worktrees.dc.html` | Git worktrees grouped by repo |
| 9 | `Sessions.dc.html` | Session history grouped by repo + Cursor workspaceStorage |
| 10 | `Caches.dc.html` | Caches & downloads grouped by folder, sorted by Size ↓ |
| 11 | `Build.dc.html` | DerivedData grouped by repo + shared |
| 12 | `AgentData.dc.html` | Unused agent data grouped by folder |
| 13 | `ConfirmSim.dc.html` | Permanent simulator deletion sheet, checkbox gate (interactive) |
| 14 | `ConfirmAgent.dc.html` | Sensitive agent data sheet, checkbox gate |
| 15 | `ConfirmAuto.dc.html` | Dialog to turn on automatic cleaning, checkbox gate |
| 16 | `Onboarding.dc.html` | 3-step onboarding, language/appearance switch live (interactive) |
| 17 | `MainEN.dc.html` | An earlier layout of the Overview, kept for reference |
| 18 | `Logo.dc.html` | 3 logo options; A was chosen |
| 19 | `Installers.dc.html` | Installers in ~/Downloads, grouped by app, 2 safe items selected |
| 20 | `Screenshots.dc.html` | Screenshots grouped by month, the first row's detail open with a QuickLook thumbnail; the iCloud variant is described in a comment |
| 21 | `FilesOff.dc.html` | A "Your files" category that is off: the sidebar says OFF, the page explains and offers to turn it on |
| 22 | `SettingsFiles.dc.html` | Settings › Your files |
| 22b | `ConfirmScreenshotsAuto.dc.html` | Dialog to turn on "Move to Trash automatically" for screenshots (accent, not danger; confirmation checkbox) |
| 23 | `Growth.dc.html` | Growth watching: the "Fast growth" card on the Overview (right column next to the free space chart; the Cleanup history card moves to the bottom of the page, full width), the growth line in the menu bar, the "+X / 24 h" label on category pages, the item detail (30-day chart, largest subfolders, files ≥ 2 GB), 4 notifications (fast growth, disk drop, big file, weekly summary), the "Growth watching" group in Settings › Automatic. Growth label: mono 11 semibold, `review` on `reviewBg` past the threshold, `body` on `control` when it is only a top grower. The artboard also shows a "Most growth (7 days)" sort, which is not built yet |
| 24 | `ShareCard.dc.html` | Sharing after a cleanup (SPEC §9.3): a progress card while a manual clean runs (A0: `accentBg` + `accentBorder`, mono "Cleaning… · N of M" in `accent` with a spinner, "Cleaned X of Y" 24 bold, accent bar of items finished, the item being cleaned in mono), then a "Reclaimed X GB" result panel in place of the result banner at the top of the Overview (A: `infoBannerBg` + `infoBannerBorder` so it never reads as part of the neutral hero below, mono "Cleanup done · HH:MM" in `safe`, "Reclaimed" 30 bold with the number in `safe`, a 6pt bar per category like the hero, mono chips on `control`, a footer under an `infoBannerBorder` rule with "Show your teammates?", the total since the app was first used + "Don't suggest sharing again", and Copy / Save Image… / Share… (primary)); a 1200×630 image, always dark (logo, "I just reclaimed", number 136 bold, bar + 3 largest categories, sweeper.chind.app); copied text EN/VI; the settings row; a `safe` line on `safeBg` in the menu bar |

Built without an artboard (read the views for their layout):

- **Shutting down a simulator**: the "Shut down…" button on Booted rows, the "Running" filter, the "UNHELD" label and "Running · no tool holding it" line, the unheld banner, and the "Shut down <device>?" sheet (`ShutdownSheet.swift`).
- **Gate alerts** for "Also delete merged branches?", "Clean git worktrees automatically?" and "Clean simulators automatically?": red "What happens" box, an "I understand…" checkbox, danger button (`GateConfirmViews.swift`).
- **Updates**: the two rows in Settings › General (§6) and the two update notifications ("Agent Sweeper X is available" with "View Update", "Agent Sweeper X is ready to install" with "Install Update").
- **Menu bar banners** for automatic cleaning: the countdown "Cleaning X automatically · in N seconds" with "Cancel this time", and "Cleaning automatically…".
- **Dev banner** (§4).
- **Settings › Running** (SPEC §15.7): two groups, Running processes (switch, session idle hours, stuck-task minutes) and Battery (switch, recheck minutes), plus the shield note, in the layout of Settings › Your files (`RunningSettingsPage` in `SettingsView.swift`, snapshot `28-settings-running`). Hidden until the Running pages ship.

## 6. Logo & icon (chosen: option A, "Prompt sweeping dust")

- Idea: an agent's terminal prompt `›_`; three fading pixel squares fly up to the top right like dust being swept away.
- App icon: macOS 1024 grid, squircle 824 (x/y 100, corner radius 185), gradient background `#1A1D26 → #0B0C10`, border `#2A2E3A`, artwork in `#F5A524`, soft shadow. Vector source: `docs/brand/app-icon.svg`. The 10 PNG sizes are exported to `Resources/Assets.xcassets/AppIcon.appiconset`.
- Menu bar panel: 320pt wide on `surface`. Top part: "Safe to clean right now" + a large number, 26 bold; the disk bar; below the bar one line: on the left the **free space** at 17 semibold (`text`, `review` when almost full, `danger` when critical) + "free on DATA" at 11 `secondary`; on the right "after cleaning" at 11 + the number at 13 semibold in `safe`. Under that, the growth line when there are unseen findings (`Growth.dc.html`).
- **Running now** card (Overview): a summary row of 4 equal columns holding only the figures that apply (RAM, processes and CPU 1 h when processes can be stopped; Docker stacks; booted simulators; no row at all when only a sleep blocker is held), with the "Left running" label only when processes or Docker stacks can be stopped, then the table of the top rows with the columns Process, CPU 1 h, RAM, Impact and the safety label, heaviest first. **Impact meter**: 4 small bars, filled up to the level, in `safe` (Light), `review` (Medium), `impactHigh` (High), `danger` (Heavy), empty bars in `border`, with the level name; the level is the higher of CPU over the last hour (≥ 1 min Medium, ≥ 10 min High, ≥ 20 min Heavy) and RAM (≥ 250 MB Medium, ≥ 1.5 GB High, ≥ 4 GB Heavy). Menu bar: under the "Left running" line, up to 3 rows (compact meter, name, RAM) that open their Running page.
- Menu bar: a monochrome 18pt template glyph `Resources/Assets.xcassets/MenuBarIcon.imageset` (vector PDF, `template-rendering-intent: template`), source `docs/brand/menubar-glyph.svg`, drawn with `Image("MenuBarIcon")` in the `MenuBarExtra`. At the warning/critical level the glyph is drawn non-template in `review`/`danger` (see screen 4).
- Wordmark: icon + `agent/sweeper` in mono 600 (`agent` in accent, `/` muted).
- Version number: "v" + `CFBundleShortVersionString`, mono 10 `muted`, next to the lockup in the sidebar and right-aligned under "Quit" in the menu bar. It is a link: clicking opens `https://sweeper.chind.app/changelog#v<version>` in the browser (hover: `accent` + underline).
- New version (SPEC §9.1): the menu bar adds an emphasized `MenuRow` (accent, semibold) "Update to X…" right above "Settings…", or "Install Update (X)" when it is downloaded. Settings › General ends with two rows: "Check for updates automatically" (secondary button "Check Now", which becomes the primary "Install Update" once an update is downloaded, + PillToggle; subtitle "Once a day · version X", plus "up to date" or "last check failed", or in accent "Agent Sweeper X is available" / "Agent Sweeper X is ready to install") and "Download and install automatically when quitting" (PillToggle, locked while automatic checks are off). The update window is Sparkle's own (release notes, Install Update / Remind Me Later / Skip This Version), with no colors of its own.

## 7. Window sizes

Main window 1232×752 by default, at least 960×560. **Settings is a popup over the main window** (no separate window; the current page stays behind it): opened with the gear button in every page header, the "Settings" item at the bottom of the sidebar (above the disk block), ⌘, or "Settings…" in the menu bar. The window behind dims (black 55%); the panel is `bg`, corner radius 10, `border` border, drop shadow; fixed width 861 (tab column 200 on `sidebar` + a 1pt rule + content 660), not resizable; its height is set once when it opens (fits the first tab's content, at least 520, at most the window height minus 64) and stays when switching tabs so the panel does not jump; a longer tab scrolls. Title bar 52 high: "Settings" 15 semibold on the left, a close button (×) on the right; closed with ×, Esc or a click outside the panel. Left column: the tabs General / Automatic / Your files (icon 13 + body text), the selected tab on `control` with corner radius 6. No Save button: every change is saved at once (SPEC §13). Onboarding: 912×632, not resizable.

## 8. Your files (Installers, Screenshots)

Two categories outside the agent scope that clean **the user's own files**: always to the Trash, **off by default**. Installers are never cleaned automatically; screenshots only with their own switch "Move to Trash automatically" (off by default). Behavior: SPEC §5.7, §5.8.

| | Installers | Screenshots |
|---|---|---|
| Sidebar icon (SF Symbol) | `shippingbox` | `camera.viewfinder` |
| Page title | Installers | Screenshots |
| Subtitle | ".dmg/.pkg files in ~/Downloads · N files · X GB · Trash only" | "~/Desktop · <save folder> · N files · X GB · screenshots under 14 days not shown" |
| Default grouping | By app ("Figma", "Installer packages (.pkg)", "Not installed", "In use") | By capture month ("November 2026") |
| Group by menu | App / No grouping (the menu's "Folder" item, relabelled) | Month / No grouping |
| Columns | File · Size · Last opened · Safety | as Installers |
| Reason line | "Figma 124.3 installed (DMG has 124.1)" | "Taken 45 days ago, not opened since" / "Last opened 30 days ago" |
| Page summary | "Trash installers of installed apps"; mounted images, new downloads and every .pkg wait for review | "Trash the ones you never opened"; recent, tagged and renamed ones are kept. **Warning** banner (yellow) when the Desktop is synced by iCloud: removed on every device |
| Action button | "Move N items to Trash…" (accent) | as Installers |

- **Sidebar**: the subgroup "Your own files · not from agents" inside "Free up disk", after the 6 agent categories (§4). A category that is off: icon and name in `muted`/`secondary`, and on the right a mono 10.5 label "OFF" in `muted`; clicking still opens the page (screen 21).
- **Page while off** (screen 21): the header only has the title + "Off · ~/Downloads is not read" (or "the Desktop"); in the middle of the page a 520pt card: icon + title ("Clean up installers you're done with" / "Clean up old screenshots") + the OFF label; a paragraph describing the rules; a secondary box with a lock icon saying macOS will ask for access and what the app reads; the secondary button "Open Settings" and the primary button "Turn on and scan installers" / "Turn on and scan screenshots". Only the primary button makes the app touch the folder.
- **Screenshot row detail** (screen 20): a 176×110 QuickLook thumbnail with 3px corners and a `control` border, left of the label grid; without an image yet, a `line` background with the mono text "QuickLook" in `muted`. An extra "Taken" label (date and time). Installers: extra "In the installer" (app name, version, bundle id) and "Installed" (path + version).
- **Overview**: a row of "Your files" cards (mono label as in the sidebar) under the 6 agent cards, same 3-column grid. A card that is off shows "OFF" instead of numbers and the line "Turn on to scan ~/Downloads" (or "the Desktop"). The hero, the stacked bar and the "Clean N safe items" button do **not** count these 2 categories (the user's files are always cleaned from their own page).
- **Settings › Your files** (screen 22, third tab, icon `doc.on.doc`): an "Installers in Downloads" group (on/off, days not opened = 7, also list .pkg) and a "Screenshots" group (on/off, only list screenshots older than N = 14 days, include screen recordings, and the last row "Move to Trash automatically" — off by default; turning it on opens a confirmation alert with a checkbox, confirm button in the primary color; when it is on but automatic cleaning is off or screenshots are not scanned, the subtitle becomes an orange `review` hint; locked in the dev build); a shield note "Installers are never cleaned automatically; screenshots only with the switch above". General › Categories only keeps the 6 agent categories.
- **Onboarding step 2**: under the category list, the label "YOUR FILES · OPTIONAL" and 2 checkboxes that are **not ticked**, with the note that macOS asks for access to Downloads/Desktop when they are scanned.
- **Confirmation sheet (screen 3)**: files go to the "MOVED TO TRASH · RESTORABLE" group. With iCloud-synced screenshots on the Desktop, an extra warning line in `review`: "N screenshots are synced by iCloud: moving them to the Trash removes them on every device".

Main English strings (their Vietnamese copy is in `Resources/Localizable.xcstrings`):

- Your files · Installers · Screenshots · OFF
- \(app) \(installed) installed (DMG has \(dmg)) · \(app) isn't installed · Installed \(app) \(v) is older than the installer (\(dmg))
- Mounted right now · Downloaded less than a day ago · Download still in progress · Installer package: check what it installs · Has a license agreement · Encrypted disk image
- Not opened since it was taken · Last opened \(n) days ago · Has a Finder tag · Renamed
- Synced by iCloud: moving it to the Trash removes it on every device
- Turn on and scan installers / Turn on and scan screenshots
