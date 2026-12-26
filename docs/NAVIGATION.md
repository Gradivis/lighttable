# Navigation

How LightTable's window is got around, written as a spec other apps can copy. PhotoBomb follows this document, so LightTable and PhotoBomb feel like one family: the same bar, the same keys, the same promises.

The table below is generated from `LightTable/Model/NavigationMap.swift` (`NavigationMap.markdown()`), and a unit test fails if the two differ. Change the code first, then paste its output between the markers. `LightTable --check-navigation` (a Debug build) walks every row of the same table in the running window.

Redesigned in alpha 27 (the user's approved wireframe and mock-up, "SO much better"): a sidebar and a new top bar, and all navigation in the content view, so full screen keeps it. Before, the bar sat under a transparent compact toolbar in the title bar area, and in full screen all of it disappeared. Escape and Delete keep the alpha 25 and 26 behaviour (below). Two guarded runs of `--check-navigation` on 2026-11-09: the quick one (1280 wide in light, in a window and in the full-screen layout) passed at 548 steps with 0 NSBeep calls and 10 unhandled keys swallowed, and the full one (all five window states) passed at 1343 steps (276 edges) with 0 NSBeep calls and 16 unhandled keys swallowed. Nothing of the new layout has been looked at on a screen.

Alpha 28 (2026-11-13) added the client page publish sheet and 13 edges (below: Publish Client Page…, Generate PIN and Set on the client page, + New contract on the client page and in Gallery Settings, and the sheet's eight rows); one guarded full run of `--check-navigation` passed at 1408 steps (289 edges, all five window states) with 0 NSBeep calls and 26 unhandled keys swallowed. The new controls have not been looked at on a screen either. Alpha 29 (2026-11-13) changed no edges; the check now names the sheet it is under by tag (below). Three guarded full runs on 2026-11-13, one after each round of alpha 29 changes, started at 02:43, 03:12 and 03:44, and each passed at 1408 steps (289 edges, all five window states) with 0 NSBeep calls and 26 unhandled keys swallowed. Like every run, they were off screen: nothing of alpha 29 has been looked at on a real screen.

Alpha 30 (2026-11-13) redesigned a gallery's Settings tab (three cards and a closed More settings) and changed its edges: + New contract left Gallery Settings (its templates are now in the + Add document menu there; the client page keeps its own), and three rows came in, all staying on Gallery Settings: the client options menu (New Client…, Edit), the + Add document menu (Other…, the templates, Show Templates Folder), and More settings, a real click that opens or closes it in place (the check fails if it does neither, and scrolls the tab to its foot first when it is below the window). Two guarded full runs of `--check-navigation` on 2026-11-13, started at 04:13 and (after merging alpha 29's follow-up) 04:34, each passed at 1418 steps (291 edges, all five window states) with 0 NSBeep calls and 26 unhandled keys swallowed. The tab was drawn off screen by `--snapshot`; nobody has used it on a real screen.

Alpha 31 (2026-11-15) added screen transitions and changed no edges. It also found that the check's window had not been off screen: AppKit pulled it back onto the display as it was ordered in and whenever a sheet began, and the user saw it flashing over the Dock. `HarnessWindows` now holds every harness window off every screen, transparent, below the desktop and blind to the mouse, and stops the run if any window shows (below). The first full run, at 03:07, failed 2 of 1418 steps (two clicks that did not land); after transitions became `.identity` in the check and the windows were held off screen, the one full guarded run, started at 03:39, passed at 1418 steps (291 edges, all five window states) with 0 NSBeep calls and 26 unhandled keys swallowed, its window measured at (-30000, -30000) with alpha 0 by AppKit and by the window server.

## The window

One window, with no toolbar and no title bar of its own (`.windowStyle(.hiddenTitleBar)`; `WindowChrome` takes away any toolbar). Everything is drawn in the content view, in three parts:

1. **The top bar**, 52 points tall across the whole window. Left to right:
   - **Home**, **Back** and **Forward**, at the top left. In a window the traffic lights sit over the bar's first 92 points, so these start after them; in full screen there are no traffic lights and they start 16 points in.
   - **The search field**, in the middle space. It searches the persona's galleries by name, client and tag; clicking it or ⌘F from any screen shows Home with the field being typed in.
   - **The persona switcher**, a pill with the persona's accent, its name and a chevron, in a fixed spot at the far right, a fixed 210 points wide, with nothing between it and the search. It is the quick swap: a persona chosen in it opens that persona's galleries (Home). It replaced the old bar's Home and Settings icons at the right end.
2. **The sidebar**, 196 points wide down the left: **Personas**, **Photoshoots**, **Galleries** (alpha 48) and **Clients** at the top, the one on screen shown chosen, and **Settings** pinned at the foot under a divider.
   - Personas opens the persona picker, the card grid with each persona's cover and gallery count, where personas are added and edited.
   - Photoshoots is a persona's Home, its photoshoots (chosen also on a photoshoot's screen).
   - Galleries (alpha 48) is its gallery list (chosen also inside a gallery).
   - Clients is the persona's clients (chosen also on a client's page).
   - Settings opens the Settings window, as ⌘, does.
3. **The screen** beside the sidebar. A gallery's own navigation is unchanged and sits at the top of the gallery, under the top bar: the breadcrumb (Galleries / the gallery's name; Galleries goes Home), the gallery's name with its status and, under it, its photo count and client (the client's name opens their page), then the Photos, Profiles and Settings tabs with their icons, and on the right the previous and next gallery, Show in Finder and Publish. Other screens keep their own buttons in their page header (alpha 48: New Photoshoot on Photoshoots and Import Gallery on Galleries, in one slot; New Client on Clients, New Persona on the picker). A photoshoot (alpha 48) has a header laid out as a gallery's: breadcrumb (Photoshoots / its name), its name, details and galleries, then its Photos and Settings tabs, with Show in Finder and Ingest Another Card… (alpha 36 to 49: Add from a Card or Folder…) on the right.

Every navigation control is in the same place on every screen. One that has nowhere to go is dimmed, never hidden, so nothing shifts: on the picker before any persona is chosen, Home, Galleries, Clients, the search and the switcher are dimmed.

The window keeps a history like a browser's (`Navigator`): going somewhere new drops anything ahead; Back and Forward step through the rest. Each step remembers which persona was chosen there, so Back to an earlier Home shows that persona again. A gallery's section (Photos, Profiles, Settings) is part of the history; the loupe, the selection and the search field are not.

Inside a photoshoot (BUG1, 2026-12-19), Back, ⌘[ and Delete step through the photoshoot's own places before the window's history (`PhotoshootTrail`): a place is a stage, the Photos or Settings tab and the Originals or Finals side, with the loupe, Decision mode or Edit's editor open over it or not. Back closes what is open onto the page it was opened from (Decision mode back to the stage it was started on), then goes to the page before; it never reopens a closed loupe, and Edit's editor stands in for the Edit page. Only with nothing earlier inside the photoshoot does Back leave it. The Back button's tip names the stage it goes to.

Keys are unchanged from alpha 26, with one addition: ⌘F now works from every screen with a persona, not only Home. ⇧⌘P (Personas), ⇧⌘H (Home, the same as Galleries), ⇧⌘K (Clients) and ⌘, (Settings) are the sidebar's keys; no new shortcut was needed.

Escape (alpha 25 and 26): with nothing to cancel it does nothing, without a beep; the window's key monitor takes a plain Escape before AppKit sees it, and leaves it alone under a sheet or alert, while text is being edited, in the loupe, on the photo grid and outside the main window. In the search field Escape clears it and leaves it, back to Home.

## Quick RAW windows

QUICK-RAW (2026-12-22): camera RAWs opened from Finder, the Dock icon or a drop on it go into one Quick RAW window, outside the main window's graph and this map: the photoshoot loupe's editor over a session-only filmstrip (later RAWs are added and shown, never a second window). There is no top bar, sidebar, Back or history. The loupe's Esc, Space and Return close nothing there; closing the window (⌘W) saves, asks first when edits made there were not exported, and clears the strip. Export is the rail's button, Export All the toolbar's. The main window is never moved, shown or raised by it; it opens only from File › Open LightTable or the toolbar's Open LightTable button.

## Places and what each input does

Alpha 32 (2026-11-15) adds the New Photoshoot sheet, opened from Home's New Photoshoot button (and File › New Photoshoot…, which the map does not walk, as with Open Finals Folder…); Cancel and Esc go back to Home, and it follows the sheet rule. Settings has a third tab, Photoshoots, outside the main window's graph. The one guarded full run, started at 04:29, walked 1463 steps (all five window states) with 0 NSBeep calls and 26 unhandled keys swallowed, its window measured at (-30000, -30000) with alpha 0 by AppKit and by the window server, and failed 1 step that alpha 32 did not touch: at 1280 wide in dark, the Profiles tab clicked from Gallery Settings stayed on Gallery Settings (a click that did not land, as two did in alpha 31's first run). Every New Photoshoot row passed. It was not run again (one run per alpha while quota is short).

Alpha 33 (2026-11-15) hides the gallery header's state chip for an unpublished gallery and changes no edges. The one guarded full run, started at 05:48, passed at 1463 steps (300 edges, all five window states) with 0 NSBeep calls and 26 unhandled keys swallowed; a separate watcher on the harness's own pid found none of its windows visible on the main display in 11045 samples.

Alpha 34 (2026-11-15) puts photoshoot cards on Home and adds one edge, "A gallery in a photoshoot card" (Home to Photos); the check finds it on the example wedding photoshoot. The one guarded full run, started at 10:59:54 (harness pid 17424), walked 1468 steps (all five window states) with 0 NSBeep calls and 26 unhandled keys swallowed, its window measured at (-30000, -30000) with alpha 0 by AppKit and the window server, and a separate watcher on that pid found none of its windows visible on any display in 39795 samples. It failed 2 steps: at 960 wide, light and dark, "A gallery's card" on Home stayed on Home. Most likely the photoshoot cards now push the first gallery card below the window at that width, so the click landed outside it; every photoshoot-card row passed. The check now scrolls Home before clicking either card when the card is outside the window (as it already did for More settings). A second guarded full run, approved by the coordinator and started at 11:23:50 (harness pid 25390), passed at 1468 steps (301 edges, all five window states) with 0 NSBeep calls and 26 unhandled keys swallowed; the watcher on that pid found no visible window on any display in 39292 samples.

A place is a screen, or a screen with something over it or in it (a sheet, the loupe, a selection, a focused search field). The Settings window (⌘, or Settings in the sidebar) is a separate window with two panes, Persona and Web Server (Web Server holds Publishing's DEV and LIVE folders); it is not part of the main window's graph, and closes with ⌘W.

Requirements and documents live on screens already in the graph: a gallery's documents needed in its Settings section, a client's documents on their client page.

Alpha 28 adds, on the client page: **Publish Client Page…** in its header, which opens the client page publish sheet (Close and Esc go back to the client page); **Generate PIN** and **Set** in its Client page section, which stay where they are; and **+ New contract**, a menu of templates (alpha 30: in a gallery's Settings the same templates are in **+ Add document**, under its Documents card). Choosing a template adds a document and moves nothing. The Escape and Delete rules of alpha 25 and 26 are unchanged: the new sheet follows the sheet rule, and Delete under it does nothing.

Alpha 35 (2026-11-15) makes photoshoots a persona's main screen and adds three places and seven inputs: **Galleries** (Home switched to its galleries by the switch in Home's header; a gallery's breadcrumb, Galleries, now goes there), **Galleries, typing in search** (the search typed under Galleries stays on Galleries), and **Photoshoot** (a photoshoot card's name opens it; a gallery in its header opens that gallery; a click on an original and P stay). The sidebar's Galleries is renamed Photoshoots and still goes Home. Run 1, started at 13:38:01 (harness pid 59415), was stopped by the harness guard: the window server reported the window over the display while AppKit had it parked, most likely moved by the top bar's window-drag gesture after a click landed on the bar; the window stayed at alpha 0 and an outside watcher on the pid saw nothing visible in 14758 samples. The window drag is now off under a harness, each side of Home's switch keeps its own scroll position, and the check never clicks a screen's control under the top bar. Run 2, started at 13:55:15 (harness pid 64283), passed at 1773 steps (360 edges, all five window states) with 0 NSBeep calls and 26 unhandled keys swallowed; the watcher on that pid saw no visible window on any display in 23653 samples. Nothing of alpha 35 has been looked at on a real screen.

Alpha 36 (2026-11-15) adds one place and two inputs: **Add from a card or folder sheet**, opened by **Add from a Card or Folder…** on a photoshoot's screen (Cancel and Esc go back to the photoshoot; it follows the sheet rule), and in it **Choose Card or Folder**, which stays. The check never opens a real folder picker: Choose gets a fake card made in the check's own temporary folder (`AddOriginalsSheet.choose`). New Photoshoot's Create and Add from a Card… is not walked, as Create is not, since it makes real folders. Run 1, started at 15:12:35 (harness pid 86798), was stopped by the harness guard at step 464 because the app's activation policy was back at regular (cause not found; the window stayed parked at alpha 0 and a watcher on the pid saw nothing visible); a Debug-only observer now prints who changes the policy. Run 2, started at 15:20:36 (harness pid 90162), passed at 1823 steps (370 edges, all five window states) with 0 NSBeep calls and 36 unhandled keys swallowed; the watcher on that pid saw no visible window in 24783 samples.

Alpha 37 (2026-11-15) adds one place and three inputs: **Batch delete sheet**, opened by **Batch Delete…** on Home's photoshoots side (Cancel and Esc go back to Home; it follows the sheet rule; its Move to the Trash button is never pressed, and the check's library has no photoshoot of the person's, with the Trash replaced by one that refuses); and on a photoshoot, **an original's right-click menu** (seen, not opened, like the other menus) and **Flag for deletion in the info panel**, which stays. The info panel shows for one highlighted original; the check clicks an original first and, when that does not highlight it, highlights the first one directly and prints a note. Run 1, started at 16:06:29 (harness pid 6676), failed 5 of 1878 steps, all Flag for deletion, because the click on an original never highlighted it; run 2, started at 16:35:28 (harness pid 13931), passed at 1878 steps (381 edges, all five window states) with 0 NSBeep calls and 46 unhandled keys swallowed, printing the note in each window state, and the watcher on that pid saw no visible window in 26701 samples. Whether a person's click highlights an original is an open question.

Alpha 41 (2026-11-15) replaces the highlight with one selection, the checked files: on a photoshoot, "Flag for deletion in the info panel" is gone, and **Flag for Deletion** and **Clear** in the action bar and the key **X** are new, all staying. A click on an original is now a button, and the check fails unless a real click on it changes the checked count; it clicks one before each action-bar row. The one guarded run, started at 20:35:47 (harness pid 90280), passed at 1948 steps (395 edges, all five window states) with 0 NSBeep calls and 46 unhandled keys swallowed, every tile click landing; the watcher on that pid saw no visible window in 26652 samples.

Alpha 42 (2026-11-15) adds one input on a photoshoot, staying: **Edit in…** at the right of the filter row, a menu, seen and not opened. The check fails if it is not wholly inside the window, or if it moves when switching Originals | Finals. For the whole run LightCraft is replaced by a recorder that runs nothing and LightCraft always reads as closed; the check fails if any LightCraft command was recorded. Its Export to Finals sheet is not reached (it opens from the menu). The one guarded run, started at 21:20:05 (harness pid 6388), passed at 1953 steps (396 edges, all five window states) with 0 NSBeep calls, 46 unhandled keys swallowed and 0 LightCraft commands; the watcher on that pid saw no visible window in 29362 samples.

Alpha 43 (2026-11-15) changes no edges: Edit in…'s Lightroom Classic item is now enabled. Lightroom goes through the same recorder as LightCraft (nothing is run) and its hand-off would be written in the check's scratch folder, never in Application Support; the check fails on any recorded command or a written hand-off. The one guarded run, started at 22:01:03 (harness pid 18264), passed at 1953 steps (396 edges, all five window states) with 0 NSBeep calls, 46 unhandled keys swallowed and 0 commands; the watcher on that pid saw no visible window in 31076 samples.

Alpha 46 (2026-11-16) changes no edges: **Update finals**, a button left of Edit in…, is seen and never pressed; the check fails if it is missing or moves when switching Originals | Finals. The one guarded run, started at 08:49:31 (harness pid 38908), passed at 1958 steps (397 edges, all five window states) with 0 NSBeep calls, 46 unhandled keys swallowed and 0 commands; the watcher on that pid saw no visible window in 27715 samples.

Alpha 39 (2026-11-15) adds two inputs on a photoshoot, both staying: **Finals** and **Originals** in the photoshoot's switch, walked in that order so the screen is left on Originals. Clicking either must not move the switch: the check compares both halves' frames before and after and fails the step if they differ. The New Photoshoot sheet's Location menu and its Other Location… folder picker are not walked (the check opens and closes the sheet only, and never creates a photoshoot). Run results:

Alpha 40 (2026-11-15) adds **Add an existing photoshoot**: a button on Home (photoshoots side, icon only, beside New Photoshoot) that opens its sheet, and in the sheet **Choose Folder…**, which stays. The check gives the folder picker a fake photoshoot folder in its own temporary folder (with a `Finals/` holding one stand-in file), then fails the step if `photoshoot.json` appears in it or the sheet does not show its list of what Add would write. Add itself is never pressed, and the Originals and Finals pickers are not walked. Run results:

Alpha 48 (2026-11-16) reworks the photoshoot screens. **Galleries in the sidebar** replaces Home's Photoshoots | Galleries switch (its two inputs are gone; from Home, typing in search, it keeps the field and goes to Galleries, typing in search, as Home's icon does the other way). The **Add an existing photoshoot sheet** and its button are gone: the form is **Use an existing folder** inside New Photoshoot, where **Choose the photoshoot's folder** is walked as before (the fake folder; Add never pressed). **Batch Delete…** moved from Home's header to the File menu; the check opens it through the menu item itself (`performActionForItem`), still with a Trash that refuses. A photoshoot gets a **Settings tab** beside **Photos** (a new place, **Photoshoot Settings**, the photoshoot's own state rather than history, so Back from it goes where Back from the photoshoot goes); alpha 45's Photoshoot Settings menu is gone. **Delete** at the end of the action bar is seen and never pressed (it asks first), like Update finals. New fixed-slot assertions: each page's primary button is one size on Photoshoots and Galleries; Originals | Finals moves none of the switch, Edit in…, Update finals, Delete, the tabs and Add from a Card or Folder; Photos | Settings moves none of the tabs, Show in Finder or Add. Neither of the two allowed runs (12:05:37, harness pid 2534; 12:16:51, pid 7624) passed: the harness guard stopped both, once with the window moved by the check's first way into the File menu and once with the window grown by a header moved out of its scroll view; a watcher on each pid saw no visible window. Both causes are fixed but **not yet walked by a passing run**.

Alpha 50 (2026-11-17) renames two rows and adds none: **Add from a Card or Folder button** is now **Ingest Another Card button** and its sheet the **Ingest a card or folder sheet**. The sheet's Cancel or Close still goes back to the photoshoot; while an ingest runs it shows Close (the copy carries on, as the library's IngestJob) and Stop, which the check never presses. The ingest's progress takes the photoshoot's existing preview status slot, so no control moved.

FU1 (2026-12-03) lists ten inputs added by slices since alpha 50, and the check does **not** walk them (`Input.isWalked`; its window has no licensed photo, no customer Edit sheet and no originals loupe open). On the client page: **a photo in the customer page's Licences** (CU2), which goes to its photoshoot, opened on the photo's side with that photo highlighted and scrolled to (FU1; a final outside every photoshoot opens its gallery, and a file outside both is shown in the Finder); **Reveal in Finder** beside a licence's release (LIC4); **Remove…** (LIC3, asks first) and the **Royalty-free placements exclude free sites** switch (AG1) on the customer's Edit sheet. On a photoshoot, all staying: the licence sheet's **Release document** menu and **Reveal in Finder** (LIC4), and in the originals loupe **Red Eye** (RE1), **Ruler** on the crop bar (SR1), **Soft Proof** (⌘Y) and **Print Adjustments** (SP1, SP2), and **File › Export for Print…** (SP3). No guarded run has walked any of them.

COL-M2 (2026-12-07) adds one place and one input: **Collages**, the collage maker, reached by **Collages in the sidebar** directly under Customers (dimmed on the first picker, like Customers). It has no keyboard shortcut of its own; Back, ⌘[ and Delete leave it as they leave Customers. The check knows the place and the sidebar item (`sidebar.collages`); no run of `--check-navigation` has walked it yet. COL-M4 (2026-12-23): **Edit Collage** in a collage tile's menu on a photoshoot's Finals side goes there too; like the other tile menu items it has no row in the table. On Collages, Esc also puts the eyedropper away.

BATCH6 (2026-12-19) adds one place and one input: **Vault**, every photoshoot's backups and sends to the Photography Vault, read only, reached by **Vault in the sidebar** directly under Collages (dimmed on the first picker). A row opens that photoshoot (tagged `card.photoshoot`, as Home's cards). No keyboard shortcut of its own; Back, ⌘[ and Delete leave it as they leave Collages. The check knows the place and the sidebar item (`sidebar.vault`); no run of `--check-navigation` has walked it yet. Inside a photoshoot, the Vault stage shows the same report for that photoshoot in place of the grid (no new place: it is the Photoshoot place).

DK3 (2026-12-16) renames one row and adds none: **Finals in the photoshoot's switch** is now **Edits in the photoshoot's switch** (the label only; its tag `photoshoot.finals` is unchanged). The filter row's segmented tabs differ by side (Originals: Originals, Culled Photoshoot, Decide Later, Rejected; Edits: All Edits, Final Selection) inside the same fixed width, so switching sides still moves nothing beside it. **Export Final Selection**, a new header button right of Import from SD/folder… (tag `photoshoot.exportFinalSelection`), opens the existing Export to Finals sheet (after a warning when some picks have no edit), so like Edit in…'s Export to Finals it is not walked; the **Unedited Picks** toggle sits in a fixed slot of the marks filter row on both sides (dimmed on Edits). Not yet walked by a guarded run.

208-D3 (2026-12-21) removes two inputs: the Originals | Edits switch left the photoshoot's header (the stage timeline reaches both sides), so **Originals** and **Edits in the photoshoot's switch** are no longer in the table or walked. The fixed-slot check that compared the header's controls before and after clicking them went with them. 210-B2 (2026-12-21) replaces it with a programmatic one, `NavigationMap.unreachablePhotoshootViews()`: no clicks, no table rows added. It fails when the Photoshoot place is unreachable by mouse (so none of its stages can be), when two stages share an id (a click could not pick one), or when no Finals-side stage other than the Vault page exists (so the Finals, Historical Edits, Collages and Videos sections have nowhere to show). `NavigationTests.testEveryPhotoshootStageAndFinalsSectionIsReachable` runs it, a second test hands it broken inputs to see it fail, and `--check-navigation` prints and fails on it before it walks the table.

<!-- navigation-map:begin -->
| Place | Reached by mouse | Reached by keyboard | Left by mouse | Left by keyboard | ⌘[ | Esc | Delete | ⌘1, ⌘2, ⌘3 |
|---|---|---|---|---|---|---|---|---|
| **Personas, first**: The picker as the app opens, before any persona is chosen | only as the app opens | only as the app opens | A persona's card | none | nothing | nothing | nothing | not used |
| **Personas**: The picker, after a persona was chosen | The sheet's Cancel or Close (New Persona sheet); Personas in the sidebar (most places) | Esc (New Persona sheet); ⇧⌘P (most places) | Home icon, Back button, Forward button, The search field, A persona in the persona switcher, Photoshoots in the sidebar, Galleries in the sidebar, Clients in the sidebar, Collages in the sidebar, Vault in the sidebar, A persona's card, New Persona button | ⌘[, ⌘], ⇧⌘H, ⇧⌘K, ⌘F, Delete | Back | nothing | Back | not used |
| **New Persona sheet**: Adding a persona, over the picker | New Persona button (Personas) | none | The sheet's Cancel or Close | Esc | nothing | → Personas | nothing | not used |
| **Home**: One persona's photoshoots, its main screen (alpha 35) | A persona's card (Personas, first, Personas); Home icon (most places); A persona in the persona switcher (most places); Photoshoots in the sidebar (most places); The sheet's Cancel or Close (New Photoshoot sheet, Batch delete sheet) | ⇧⌘H (most places); Esc (Home, typing in search, New Photoshoot sheet, Batch delete sheet) | Back button, Forward button, The search field, Personas in the sidebar, Galleries in the sidebar, Clients in the sidebar, Collages in the sidebar, Vault in the sidebar, A photoshoot's card, A gallery in a photoshoot card, New Photoshoot button, File › Batch Delete… | ⌘[, ⌘], ⇧⌘P, ⇧⌘K, ⌘F, Delete | Back | nothing | Back | not used |
| **Home, typing in search**: Home with the search field being typed in | The search field (most places); Home icon (Galleries, typing in search); Photoshoots in the sidebar (Galleries, typing in search) | ⌘F (most places); ⇧⌘H (Galleries, typing in search) | Back button, Forward button, A persona in the persona switcher, Personas in the sidebar, Galleries in the sidebar, Clients in the sidebar, Collages in the sidebar, Vault in the sidebar | ⌘[, ⌘], ⇧⌘P, ⇧⌘K, Esc | Back | → Home | nothing | not used |
| **Galleries**: Every gallery of the persona, sorted and filtered: its own page in the sidebar since alpha 48 (alpha 35) | Galleries in the sidebar (most places); Galleries in the breadcrumb (Photos, Photos, some selected, Loupe, Profiles, Gallery Settings) | Esc (Galleries, typing in search) | Home icon, Back button, Forward button, The search field, A persona in the persona switcher, Personas in the sidebar, Photoshoots in the sidebar, Clients in the sidebar, Collages in the sidebar, Vault in the sidebar, A gallery's card | ⌘[, ⌘], ⇧⌘P, ⇧⌘H, ⇧⌘K, ⌘F, Delete | Back | nothing | Back | not used |
| **Galleries, typing in search**: Galleries with the search field being typed in | Galleries in the sidebar (Home, typing in search); The search field (Galleries) | ⌘F (Galleries) | Home icon, Back button, Forward button, A persona in the persona switcher, Personas in the sidebar, Photoshoots in the sidebar, Clients in the sidebar, Collages in the sidebar, Vault in the sidebar | ⌘[, ⌘], ⇧⌘P, ⇧⌘H, ⇧⌘K, Esc | Back | → Galleries | nothing | not used |
| **New Photoshoot sheet**: Making a photoshoot, from new folders or an existing folder (alpha 48), over Home (alpha 32) | New Photoshoot button (Home) | none | The sheet's Cancel or Close | Esc | nothing | → Home | nothing | not used |
| **Photoshoot**: One photoshoot: its details, galleries and originals, with picks; its Photos tab (alpha 35) | A photoshoot's card (Home, Vault); Back button (Photoshoot Settings); Photos tab of a photoshoot (Photoshoot Settings); The sheet's Cancel or Close (Ingest a card or folder sheet); A photo in the customer page's Licences (Client page) | ⌘[ (Photoshoot Settings); Delete (Photoshoot Settings); Esc (Ingest a card or folder sheet) | Home icon, Back button, Forward button, The search field, A persona in the persona switcher, Personas in the sidebar, Photoshoots in the sidebar, Galleries in the sidebar, Clients in the sidebar, Collages in the sidebar, Vault in the sidebar, A gallery in the photoshoot's header, Settings tab of a photoshoot, Ingest Another Card button | ⌘[, ⌘], ⇧⌘P, ⇧⌘H, ⇧⌘K, ⌘F, Delete | Back | nothing | Back | not used |
| **Photoshoot Settings**: A photoshoot's settings panel, in place of its photos (alpha 48) | Settings tab of a photoshoot (Photoshoot) | none | Home icon, Back button, Forward button, The search field, A persona in the persona switcher, Personas in the sidebar, Photoshoots in the sidebar, Galleries in the sidebar, Clients in the sidebar, Collages in the sidebar, Vault in the sidebar, A gallery in the photoshoot's header, Photos tab of a photoshoot | ⌘[, ⌘], ⇧⌘P, ⇧⌘H, ⇧⌘K, ⌘F, Delete | → Photoshoot | nothing | → Photoshoot | not used |
| **Ingest a card or folder sheet**: Choosing a card or folder and the files to copy into a photoshoot, over it (alpha 36) | Ingest Another Card button (Photoshoot) | none | The sheet's Cancel or Close | Esc | nothing | → Photoshoot | nothing | not used |
| **Batch delete sheet**: Every rejected original in every photoshoot, to untick or move to the Trash, over Home (alpha 37) | File › Batch Delete… (Home) | none | The sheet's Cancel or Close | Esc | nothing | → Home | nothing | not used |
| **Clients**: The persona's clients | Clients in the sidebar (most places) | ⇧⌘K (most places) | Home icon, Back button, Forward button, A persona in the persona switcher, Personas in the sidebar, Photoshoots in the sidebar, Galleries in the sidebar, Collages in the sidebar, Vault in the sidebar, A client's row | ⌘[, ⌘], ⇧⌘P, ⇧⌘H, Delete | Back | nothing | Back | not used |
| **Client page**: One client's details, galleries and documents | A client's row (Clients); Client's name under the gallery's title (Photos, Photos, some selected, Loupe, Profiles, Gallery Settings); The sheet's Cancel or Close (Client page publish sheet) | Esc (Client page publish sheet) | Home icon, Back button, Forward button, The search field, A persona in the persona switcher, Personas in the sidebar, Photoshoots in the sidebar, Galleries in the sidebar, Clients in the sidebar, Collages in the sidebar, Vault in the sidebar, A gallery on a client page, Publish Client Page button, A photo in the customer page's Licences | ⌘[, ⌘], ⇧⌘P, ⇧⌘H, ⇧⌘K, ⌘F, Delete | Back | nothing | Back | not used |
| **Collages**: Making a collage from any of the persona's finals (COL-M2) | Collages in the sidebar (most places) | none | Home icon, Back button, Forward button, The search field, A persona in the persona switcher, Personas in the sidebar, Photoshoots in the sidebar, Galleries in the sidebar, Clients in the sidebar, Vault in the sidebar | ⌘[, ⌘], ⇧⌘P, ⇧⌘H, ⇧⌘K, ⌘F, Delete | Back | nothing | Back | not used |
| **Vault**: Every photoshoot's backups and sends to the Photography Vault, needing attention first; read only (BATCH6) | Vault in the sidebar (most places) | none | Home icon, Back button, Forward button, The search field, A persona in the persona switcher, Personas in the sidebar, Photoshoots in the sidebar, Galleries in the sidebar, Clients in the sidebar, Collages in the sidebar, A photoshoot's card | ⌘[, ⌘], ⇧⌘P, ⇧⌘H, ⇧⌘K, ⌘F, Delete | Back | nothing | Back | not used |
| **Photos**: A gallery's photo grid, nothing selected | A gallery in a photoshoot card (Home); A gallery's card (Galleries); A gallery in the photoshoot's header (Photoshoot, Photoshoot Settings); A gallery on a client page (Client page); Previous gallery button (Photos, some selected, Loupe); Next gallery button (Photos, some selected, Loupe); Photos tab (Profiles, Gallery Settings); The sheet's Cancel or Close (Publish sheet) | ⌥⌘[ (Photos, some selected, Loupe); ⌥⌘] (Photos, some selected, Loupe); Esc (Photos, some selected, Publish sheet); ⌘1 (Profiles, Gallery Settings) | Home icon, Back button, Forward button, The search field, A persona in the persona switcher, Personas in the sidebar, Photoshoots in the sidebar, Galleries in the sidebar, Clients in the sidebar, Collages in the sidebar, Vault in the sidebar, Galleries in the breadcrumb, Profiles tab, Settings tab, Previous gallery button, Next gallery button, Client's name under the gallery's title, Publish button, A photo | ⌘[, ⌘], ⇧⌘P, ⇧⌘H, ⇧⌘K, ⌘F, ⌘2, ⌘3, ⌥⌘[, ⌥⌘], Delete, Space, ⌘A | Back | nothing | Back | nothing (already there), → Profiles, → Gallery Settings |
| **Photos, some selected**: The grid with photos selected; its foot shows Send to PhotoBomb | A photo (Photos); Photos tab (Loupe); Loupe's close button (Loupe) | ⌘A (Photos); ⌘1 (Loupe); Esc (Loupe) | Home icon, Back button, Forward button, The search field, A persona in the persona switcher, Personas in the sidebar, Photoshoots in the sidebar, Galleries in the sidebar, Clients in the sidebar, Collages in the sidebar, Vault in the sidebar, Galleries in the breadcrumb, Profiles tab, Settings tab, Previous gallery button, Next gallery button, Client's name under the gallery's title, Loupe button at the foot | ⌘[, ⌘], ⇧⌘P, ⇧⌘H, ⇧⌘K, ⌘F, ⌘2, ⌘3, ⌥⌘[, ⌥⌘], Delete, Esc, Space | Back | → Photos | Back | nothing, → Profiles, → Gallery Settings |
| **Loupe**: One photo at a time, filling the gallery under its header | Loupe button at the foot (Photos, some selected) | Space (Photos, Photos, some selected) | Home icon, Back button, Forward button, The search field, A persona in the persona switcher, Personas in the sidebar, Photoshoots in the sidebar, Galleries in the sidebar, Clients in the sidebar, Collages in the sidebar, Vault in the sidebar, Galleries in the breadcrumb, Photos tab, Profiles tab, Settings tab, Previous gallery button, Next gallery button, Client's name under the gallery's title, Loupe's close button | ⌘[, ⌘], ⇧⌘P, ⇧⌘H, ⇧⌘K, ⌘F, ⌘1, ⌘2, ⌘3, ⌥⌘[, ⌥⌘], Esc | Back | → Photos, some selected | nothing | → Photos, some selected, → Profiles, → Gallery Settings |
| **Profiles**: A gallery's visitors | Profiles tab (Photos, Photos, some selected, Loupe, Gallery Settings) | ⌘2 (Photos, Photos, some selected, Loupe, Gallery Settings) | Home icon, Back button, Forward button, The search field, A persona in the persona switcher, Personas in the sidebar, Photoshoots in the sidebar, Galleries in the sidebar, Clients in the sidebar, Collages in the sidebar, Vault in the sidebar, Galleries in the breadcrumb, Photos tab, Settings tab, Previous gallery button, Next gallery button, Client's name under the gallery's title | ⌘[, ⌘], ⇧⌘P, ⇧⌘H, ⇧⌘K, ⌘F, ⌘1, ⌘3, ⌥⌘[, ⌥⌘], Delete | Back | nothing | Back | → Photos, nothing (already there), → Gallery Settings |
| **Gallery Settings**: A gallery's settings: about it, sharing, documents needed, and More settings | Settings tab (Photos, Photos, some selected, Loupe, Profiles) | ⌘3 (Photos, Photos, some selected, Loupe, Profiles) | Home icon, Back button, Forward button, The search field, A persona in the persona switcher, Personas in the sidebar, Photoshoots in the sidebar, Galleries in the sidebar, Clients in the sidebar, Collages in the sidebar, Vault in the sidebar, Galleries in the breadcrumb, Photos tab, Profiles tab, Previous gallery button, Next gallery button, Client's name under the gallery's title | ⌘[, ⌘], ⇧⌘P, ⇧⌘H, ⇧⌘K, ⌘F, ⌘1, ⌘2, ⌥⌘[, ⌥⌘], Delete | Back | nothing | Back | → Photos, → Profiles, nothing (already there) |
| **Publish sheet**: Publishing, over a gallery | Publish button (Photos) | none | The sheet's Cancel or Close | Esc | nothing | → Photos | nothing | not used |
| **Client page publish sheet**: Publishing a client page to DEV, over the client's page | Publish Client Page button (Client page) | none | The sheet's Cancel or Close | Esc | nothing | → Client page | nothing | not used |

| From | Input | Outcome |
|---|---|---|
| Personas, first | Home icon | nothing |
| Personas, first | Back button | nothing |
| Personas, first | Forward button | nothing |
| Personas, first | The search field | nothing |
| Personas, first | A persona in the persona switcher | nothing |
| Personas, first | Personas in the sidebar | nothing |
| Personas, first | Photoshoots in the sidebar | nothing |
| Personas, first | Galleries in the sidebar | nothing |
| Personas, first | Clients in the sidebar | nothing |
| Personas, first | Collages in the sidebar | nothing |
| Personas, first | Vault in the sidebar | nothing |
| Personas, first | Settings in the sidebar | Settings window |
| Personas, first | ⌘[ | nothing |
| Personas, first | ⌘] | nothing |
| Personas, first | ⇧⌘P | nothing |
| Personas, first | ⇧⌘H | nothing |
| Personas, first | ⇧⌘K | nothing |
| Personas, first | ⌘F | nothing |
| Personas, first | Delete | nothing |
| Personas, first | Esc | nothing |
| Personas, first | A persona's card | → Home |
| Personas | Home icon | → Home |
| Personas | Back button | Back |
| Personas | Forward button | Forward |
| Personas | The search field | → Home, typing in search |
| Personas | A persona in the persona switcher | → Home |
| Personas | Personas in the sidebar | nothing (already there) |
| Personas | Photoshoots in the sidebar | → Home |
| Personas | Galleries in the sidebar | → Galleries |
| Personas | Clients in the sidebar | → Clients |
| Personas | Collages in the sidebar | → Collages |
| Personas | Vault in the sidebar | → Vault |
| Personas | Settings in the sidebar | Settings window |
| Personas | A persona's card | → Home |
| Personas | New Persona button | → New Persona sheet |
| Personas | ⌘[ | Back |
| Personas | ⌘] | Forward |
| Personas | ⇧⌘P | nothing (already there) |
| Personas | ⇧⌘H | → Home |
| Personas | ⇧⌘K | → Clients |
| Personas | ⌘F | → Home, typing in search |
| Personas | Delete | Back |
| Personas | Esc | nothing |
| New Persona sheet | The sheet's Cancel or Close | → Personas |
| New Persona sheet | ⌘[ | nothing |
| New Persona sheet | ⇧⌘P | nothing |
| New Persona sheet | ⇧⌘H | nothing |
| New Persona sheet | ⇧⌘K | nothing |
| New Persona sheet | ⌘F | nothing |
| New Persona sheet | Delete | nothing |
| New Persona sheet | Esc | → Personas |
| Home | Home icon | nothing (already there) |
| Home | Back button | Back |
| Home | Forward button | Forward |
| Home | The search field | → Home, typing in search |
| Home | A persona in the persona switcher | nothing (already there) |
| Home | Personas in the sidebar | → Personas |
| Home | Photoshoots in the sidebar | nothing (already there) |
| Home | Galleries in the sidebar | → Galleries |
| Home | Clients in the sidebar | → Clients |
| Home | Collages in the sidebar | → Collages |
| Home | Vault in the sidebar | → Vault |
| Home | Settings in the sidebar | Settings window |
| Home | A photoshoot's card | → Photoshoot |
| Home | A gallery in a photoshoot card | → Photos |
| Home | New Photoshoot button | → New Photoshoot sheet |
| Home | File › Batch Delete… | → Batch delete sheet |
| Home | ⌘[ | Back |
| Home | ⌘] | Forward |
| Home | ⇧⌘P | → Personas |
| Home | ⇧⌘H | nothing (already there) |
| Home | ⇧⌘K | → Clients |
| Home | ⌘F | → Home, typing in search |
| Home | Delete | Back |
| Home | Esc | nothing |
| Home, typing in search | Home icon | nothing |
| Home, typing in search | Back button | Back |
| Home, typing in search | Forward button | Forward |
| Home, typing in search | The search field | nothing (already there) |
| Home, typing in search | A persona in the persona switcher | → Home |
| Home, typing in search | Personas in the sidebar | → Personas |
| Home, typing in search | Photoshoots in the sidebar | nothing |
| Home, typing in search | Galleries in the sidebar | → Galleries, typing in search |
| Home, typing in search | Clients in the sidebar | → Clients |
| Home, typing in search | Collages in the sidebar | → Collages |
| Home, typing in search | Vault in the sidebar | → Vault |
| Home, typing in search | Settings in the sidebar | Settings window |
| Home, typing in search | ⌘[ | Back |
| Home, typing in search | ⌘] | Forward |
| Home, typing in search | ⇧⌘P | → Personas |
| Home, typing in search | ⇧⌘H | nothing |
| Home, typing in search | ⇧⌘K | → Clients |
| Home, typing in search | ⌘F | nothing (already there) |
| Home, typing in search | Delete | nothing |
| Home, typing in search | Esc | → Home |
| Galleries | Home icon | → Home |
| Galleries | Back button | Back |
| Galleries | Forward button | Forward |
| Galleries | The search field | → Galleries, typing in search |
| Galleries | A persona in the persona switcher | → Home |
| Galleries | Personas in the sidebar | → Personas |
| Galleries | Photoshoots in the sidebar | → Home |
| Galleries | Galleries in the sidebar | nothing (already there) |
| Galleries | Clients in the sidebar | → Clients |
| Galleries | Collages in the sidebar | → Collages |
| Galleries | Vault in the sidebar | → Vault |
| Galleries | Settings in the sidebar | Settings window |
| Galleries | A gallery's card | → Photos |
| Galleries | ⌘[ | Back |
| Galleries | ⌘] | Forward |
| Galleries | ⇧⌘P | → Personas |
| Galleries | ⇧⌘H | → Home |
| Galleries | ⇧⌘K | → Clients |
| Galleries | ⌘F | → Galleries, typing in search |
| Galleries | Delete | Back |
| Galleries | Esc | nothing |
| Galleries, typing in search | Home icon | → Home, typing in search |
| Galleries, typing in search | Back button | Back |
| Galleries, typing in search | Forward button | Forward |
| Galleries, typing in search | The search field | nothing (already there) |
| Galleries, typing in search | A persona in the persona switcher | → Home |
| Galleries, typing in search | Personas in the sidebar | → Personas |
| Galleries, typing in search | Photoshoots in the sidebar | → Home, typing in search |
| Galleries, typing in search | Galleries in the sidebar | nothing |
| Galleries, typing in search | Clients in the sidebar | → Clients |
| Galleries, typing in search | Collages in the sidebar | → Collages |
| Galleries, typing in search | Vault in the sidebar | → Vault |
| Galleries, typing in search | Settings in the sidebar | Settings window |
| Galleries, typing in search | ⌘[ | Back |
| Galleries, typing in search | ⌘] | Forward |
| Galleries, typing in search | ⇧⌘P | → Personas |
| Galleries, typing in search | ⇧⌘H | → Home, typing in search |
| Galleries, typing in search | ⇧⌘K | → Clients |
| Galleries, typing in search | ⌘F | nothing (already there) |
| Galleries, typing in search | Delete | nothing |
| Galleries, typing in search | Esc | → Galleries |
| New Photoshoot sheet | The sheet's Cancel or Close | → Home |
| New Photoshoot sheet | Use an existing folder in New Photoshoot | nothing |
| New Photoshoot sheet | Choose the photoshoot's folder button | nothing |
| New Photoshoot sheet | ⌘[ | nothing |
| New Photoshoot sheet | ⇧⌘P | nothing |
| New Photoshoot sheet | ⇧⌘H | nothing |
| New Photoshoot sheet | ⇧⌘K | nothing |
| New Photoshoot sheet | ⌘F | nothing |
| New Photoshoot sheet | Delete | nothing |
| New Photoshoot sheet | Esc | → Home |
| Photoshoot | Home icon | → Home |
| Photoshoot | Back button | Back |
| Photoshoot | Forward button | Forward |
| Photoshoot | The search field | → Home, typing in search |
| Photoshoot | A persona in the persona switcher | → Home |
| Photoshoot | Personas in the sidebar | → Personas |
| Photoshoot | Photoshoots in the sidebar | → Home |
| Photoshoot | Galleries in the sidebar | → Galleries |
| Photoshoot | Clients in the sidebar | → Clients |
| Photoshoot | Collages in the sidebar | → Collages |
| Photoshoot | Vault in the sidebar | → Vault |
| Photoshoot | Settings in the sidebar | Settings window |
| Photoshoot | A gallery in the photoshoot's header | → Photos |
| Photoshoot | Photos tab of a photoshoot | nothing |
| Photoshoot | Settings tab of a photoshoot | → Photoshoot Settings |
| Photoshoot | An original | nothing |
| Photoshoot | Ingest Another Card button | → Ingest a card or folder sheet |
| Photoshoot | An original's right-click menu | nothing |
| Photoshoot | Select Photos in the action bar | nothing |
| Photoshoot | Reject in the action bar | nothing |
| Photoshoot | Clear in the action bar | nothing |
| Photoshoot | Edit in… at the right of the filter row | nothing |
| Photoshoot | Release document in the licence sheet | nothing |
| Photoshoot | Reveal in Finder beside a licence's release | nothing |
| Photoshoot | Red Eye on the loupe's tool rail | nothing |
| Photoshoot | Ruler on the crop bar | nothing |
| Photoshoot | Soft Proof on the loupe's tool rail (⌘Y) | nothing |
| Photoshoot | Print Adjustments over the soft proof | nothing |
| Photoshoot | File › Export for Print… | nothing |
| Photoshoot | ⌘[ | Back |
| Photoshoot | ⌘] | Forward |
| Photoshoot | ⇧⌘P | → Personas |
| Photoshoot | ⇧⌘H | → Home |
| Photoshoot | ⇧⌘K | → Clients |
| Photoshoot | ⌘F | → Home, typing in search |
| Photoshoot | Delete | Back |
| Photoshoot | Esc | nothing |
| Photoshoot | P | nothing |
| Photoshoot | X | nothing |
| Photoshoot Settings | Home icon | → Home |
| Photoshoot Settings | Back button | → Photoshoot |
| Photoshoot Settings | Forward button | Forward |
| Photoshoot Settings | The search field | → Home, typing in search |
| Photoshoot Settings | A persona in the persona switcher | → Home |
| Photoshoot Settings | Personas in the sidebar | → Personas |
| Photoshoot Settings | Photoshoots in the sidebar | → Home |
| Photoshoot Settings | Galleries in the sidebar | → Galleries |
| Photoshoot Settings | Clients in the sidebar | → Clients |
| Photoshoot Settings | Collages in the sidebar | → Collages |
| Photoshoot Settings | Vault in the sidebar | → Vault |
| Photoshoot Settings | Settings in the sidebar | Settings window |
| Photoshoot Settings | A gallery in the photoshoot's header | → Photos |
| Photoshoot Settings | Photos tab of a photoshoot | → Photoshoot |
| Photoshoot Settings | Settings tab of a photoshoot | nothing |
| Photoshoot Settings | ⌘[ | → Photoshoot |
| Photoshoot Settings | ⌘] | Forward |
| Photoshoot Settings | ⇧⌘P | → Personas |
| Photoshoot Settings | ⇧⌘H | → Home |
| Photoshoot Settings | ⇧⌘K | → Clients |
| Photoshoot Settings | ⌘F | → Home, typing in search |
| Photoshoot Settings | Delete | → Photoshoot |
| Photoshoot Settings | Esc | nothing |
| Ingest a card or folder sheet | The sheet's Cancel or Close | → Photoshoot |
| Ingest a card or folder sheet | Choose Card or Folder button | nothing |
| Ingest a card or folder sheet | ⌘[ | nothing |
| Ingest a card or folder sheet | ⇧⌘P | nothing |
| Ingest a card or folder sheet | ⇧⌘H | nothing |
| Ingest a card or folder sheet | ⇧⌘K | nothing |
| Ingest a card or folder sheet | ⌘F | nothing |
| Ingest a card or folder sheet | Delete | nothing |
| Ingest a card or folder sheet | Esc | → Photoshoot |
| Batch delete sheet | The sheet's Cancel or Close | → Home |
| Batch delete sheet | ⌘[ | nothing |
| Batch delete sheet | ⇧⌘P | nothing |
| Batch delete sheet | ⇧⌘H | nothing |
| Batch delete sheet | ⇧⌘K | nothing |
| Batch delete sheet | ⌘F | nothing |
| Batch delete sheet | Delete | nothing |
| Batch delete sheet | Esc | → Home |
| Clients | Home icon | → Home |
| Clients | Back button | Back |
| Clients | Forward button | Forward |
| Clients | The search field | nothing |
| Clients | A persona in the persona switcher | → Home |
| Clients | Personas in the sidebar | → Personas |
| Clients | Photoshoots in the sidebar | → Home |
| Clients | Galleries in the sidebar | → Galleries |
| Clients | Clients in the sidebar | nothing (already there) |
| Clients | Collages in the sidebar | → Collages |
| Clients | Vault in the sidebar | → Vault |
| Clients | Settings in the sidebar | Settings window |
| Clients | A client's row | → Client page |
| Clients | ⌘[ | Back |
| Clients | ⌘] | Forward |
| Clients | ⇧⌘P | → Personas |
| Clients | ⇧⌘H | → Home |
| Clients | ⇧⌘K | nothing (already there) |
| Clients | ⌘F | nothing |
| Clients | Delete | Back |
| Clients | Esc | nothing |
| Client page | Home icon | → Home |
| Client page | Back button | Back |
| Client page | Forward button | Forward |
| Client page | The search field | → Home, typing in search |
| Client page | A persona in the persona switcher | → Home |
| Client page | Personas in the sidebar | → Personas |
| Client page | Photoshoots in the sidebar | → Home |
| Client page | Galleries in the sidebar | → Galleries |
| Client page | Clients in the sidebar | → Clients |
| Client page | Collages in the sidebar | → Collages |
| Client page | Vault in the sidebar | → Vault |
| Client page | Settings in the sidebar | Settings window |
| Client page | A gallery on a client page | → Photos |
| Client page | Publish Client Page button | → Client page publish sheet |
| Client page | Generate PIN button | nothing |
| Client page | Set PIN button | nothing |
| Client page | The + New contract menu | nothing |
| Client page | A photo in the customer page's Licences | → Photoshoot |
| Client page | Reveal in Finder beside a licence's release | nothing |
| Client page | Remove… on the customer's Edit sheet | nothing |
| Client page | Royalty-free placements exclude free sites, on the customer's Edit sheet | nothing |
| Client page | ⌘[ | Back |
| Client page | ⌘] | Forward |
| Client page | ⇧⌘P | → Personas |
| Client page | ⇧⌘H | → Home |
| Client page | ⇧⌘K | → Clients |
| Client page | ⌘F | → Home, typing in search |
| Client page | Delete | Back |
| Client page | Esc | nothing |
| Collages | Home icon | → Home |
| Collages | Back button | Back |
| Collages | Forward button | Forward |
| Collages | The search field | → Home, typing in search |
| Collages | A persona in the persona switcher | → Home |
| Collages | Personas in the sidebar | → Personas |
| Collages | Photoshoots in the sidebar | → Home |
| Collages | Galleries in the sidebar | → Galleries |
| Collages | Clients in the sidebar | → Clients |
| Collages | Collages in the sidebar | nothing (already there) |
| Collages | Vault in the sidebar | → Vault |
| Collages | Settings in the sidebar | Settings window |
| Collages | ⌘[ | Back |
| Collages | ⌘] | Forward |
| Collages | ⇧⌘P | → Personas |
| Collages | ⇧⌘H | → Home |
| Collages | ⇧⌘K | → Clients |
| Collages | ⌘F | → Home, typing in search |
| Collages | Delete | Back |
| Collages | Esc | nothing |
| Vault | Home icon | → Home |
| Vault | Back button | Back |
| Vault | Forward button | Forward |
| Vault | The search field | → Home, typing in search |
| Vault | A persona in the persona switcher | → Home |
| Vault | Personas in the sidebar | → Personas |
| Vault | Photoshoots in the sidebar | → Home |
| Vault | Galleries in the sidebar | → Galleries |
| Vault | Clients in the sidebar | → Clients |
| Vault | Collages in the sidebar | → Collages |
| Vault | Vault in the sidebar | nothing (already there) |
| Vault | Settings in the sidebar | Settings window |
| Vault | A photoshoot's card | → Photoshoot |
| Vault | ⌘[ | Back |
| Vault | ⌘] | Forward |
| Vault | ⇧⌘P | → Personas |
| Vault | ⇧⌘H | → Home |
| Vault | ⇧⌘K | → Clients |
| Vault | ⌘F | → Home, typing in search |
| Vault | Delete | Back |
| Vault | Esc | nothing |
| Photos | Home icon | → Home |
| Photos | Back button | Back |
| Photos | Forward button | Forward |
| Photos | The search field | → Home, typing in search |
| Photos | A persona in the persona switcher | → Home |
| Photos | Personas in the sidebar | → Personas |
| Photos | Photoshoots in the sidebar | → Home |
| Photos | Galleries in the sidebar | → Galleries |
| Photos | Clients in the sidebar | → Clients |
| Photos | Collages in the sidebar | → Collages |
| Photos | Vault in the sidebar | → Vault |
| Photos | Settings in the sidebar | Settings window |
| Photos | Galleries in the breadcrumb | → Galleries |
| Photos | Photos tab | nothing (already there) |
| Photos | Profiles tab | → Profiles |
| Photos | Settings tab | → Gallery Settings |
| Photos | Previous gallery button | → Photos, other gallery |
| Photos | Next gallery button | → Photos, other gallery |
| Photos | Client's name under the gallery's title | → Client page |
| Photos | Publish button | → Publish sheet |
| Photos | A photo | → Photos, some selected |
| Photos | ⌘[ | Back |
| Photos | ⌘] | Forward |
| Photos | ⇧⌘P | → Personas |
| Photos | ⇧⌘H | → Home |
| Photos | ⇧⌘K | → Clients |
| Photos | ⌘F | → Home, typing in search |
| Photos | ⌘1 | nothing (already there) |
| Photos | ⌘2 | → Profiles |
| Photos | ⌘3 | → Gallery Settings |
| Photos | ⌥⌘[ | → Photos, other gallery |
| Photos | ⌥⌘] | → Photos, other gallery |
| Photos | Delete | Back |
| Photos | Esc | nothing |
| Photos | Space | → Loupe |
| Photos | ⌘A | → Photos, some selected |
| Photos, some selected | Home icon | → Home |
| Photos, some selected | Back button | Back |
| Photos, some selected | Forward button | Forward |
| Photos, some selected | The search field | → Home, typing in search |
| Photos, some selected | A persona in the persona switcher | → Home |
| Photos, some selected | Personas in the sidebar | → Personas |
| Photos, some selected | Photoshoots in the sidebar | → Home |
| Photos, some selected | Galleries in the sidebar | → Galleries |
| Photos, some selected | Clients in the sidebar | → Clients |
| Photos, some selected | Collages in the sidebar | → Collages |
| Photos, some selected | Vault in the sidebar | → Vault |
| Photos, some selected | Settings in the sidebar | Settings window |
| Photos, some selected | Galleries in the breadcrumb | → Galleries |
| Photos, some selected | Photos tab | nothing |
| Photos, some selected | Profiles tab | → Profiles |
| Photos, some selected | Settings tab | → Gallery Settings |
| Photos, some selected | Previous gallery button | → Photos, other gallery |
| Photos, some selected | Next gallery button | → Photos, other gallery |
| Photos, some selected | Client's name under the gallery's title | → Client page |
| Photos, some selected | Loupe button at the foot | → Loupe |
| Photos, some selected | ⌘[ | Back |
| Photos, some selected | ⌘] | Forward |
| Photos, some selected | ⇧⌘P | → Personas |
| Photos, some selected | ⇧⌘H | → Home |
| Photos, some selected | ⇧⌘K | → Clients |
| Photos, some selected | ⌘F | → Home, typing in search |
| Photos, some selected | ⌘1 | nothing |
| Photos, some selected | ⌘2 | → Profiles |
| Photos, some selected | ⌘3 | → Gallery Settings |
| Photos, some selected | ⌥⌘[ | → Photos, other gallery |
| Photos, some selected | ⌥⌘] | → Photos, other gallery |
| Photos, some selected | Delete | Back |
| Photos, some selected | Esc | → Photos |
| Photos, some selected | Space | → Loupe |
| Loupe | Home icon | → Home |
| Loupe | Back button | Back |
| Loupe | Forward button | Forward |
| Loupe | The search field | → Home, typing in search |
| Loupe | A persona in the persona switcher | → Home |
| Loupe | Personas in the sidebar | → Personas |
| Loupe | Photoshoots in the sidebar | → Home |
| Loupe | Galleries in the sidebar | → Galleries |
| Loupe | Clients in the sidebar | → Clients |
| Loupe | Collages in the sidebar | → Collages |
| Loupe | Vault in the sidebar | → Vault |
| Loupe | Settings in the sidebar | Settings window |
| Loupe | Galleries in the breadcrumb | → Galleries |
| Loupe | Photos tab | → Photos, some selected |
| Loupe | Profiles tab | → Profiles |
| Loupe | Settings tab | → Gallery Settings |
| Loupe | Previous gallery button | → Photos, other gallery |
| Loupe | Next gallery button | → Photos, other gallery |
| Loupe | Client's name under the gallery's title | → Client page |
| Loupe | Loupe's close button | → Photos, some selected |
| Loupe | ⌘[ | Back |
| Loupe | ⌘] | Forward |
| Loupe | ⇧⌘P | → Personas |
| Loupe | ⇧⌘H | → Home |
| Loupe | ⇧⌘K | → Clients |
| Loupe | ⌘F | → Home, typing in search |
| Loupe | ⌘1 | → Photos, some selected |
| Loupe | ⌘2 | → Profiles |
| Loupe | ⌘3 | → Gallery Settings |
| Loupe | ⌥⌘[ | → Photos, other gallery |
| Loupe | ⌥⌘] | → Photos, other gallery |
| Loupe | Delete | nothing |
| Loupe | Esc | → Photos, some selected |
| Profiles | Home icon | → Home |
| Profiles | Back button | Back |
| Profiles | Forward button | Forward |
| Profiles | The search field | → Home, typing in search |
| Profiles | A persona in the persona switcher | → Home |
| Profiles | Personas in the sidebar | → Personas |
| Profiles | Photoshoots in the sidebar | → Home |
| Profiles | Galleries in the sidebar | → Galleries |
| Profiles | Clients in the sidebar | → Clients |
| Profiles | Collages in the sidebar | → Collages |
| Profiles | Vault in the sidebar | → Vault |
| Profiles | Settings in the sidebar | Settings window |
| Profiles | Galleries in the breadcrumb | → Galleries |
| Profiles | Photos tab | → Photos |
| Profiles | Profiles tab | nothing (already there) |
| Profiles | Settings tab | → Gallery Settings |
| Profiles | Previous gallery button | → Profiles, other gallery |
| Profiles | Next gallery button | → Profiles, other gallery |
| Profiles | Client's name under the gallery's title | → Client page |
| Profiles | ⌘[ | Back |
| Profiles | ⌘] | Forward |
| Profiles | ⇧⌘P | → Personas |
| Profiles | ⇧⌘H | → Home |
| Profiles | ⇧⌘K | → Clients |
| Profiles | ⌘F | → Home, typing in search |
| Profiles | ⌘1 | → Photos |
| Profiles | ⌘2 | nothing (already there) |
| Profiles | ⌘3 | → Gallery Settings |
| Profiles | ⌥⌘[ | → Profiles, other gallery |
| Profiles | ⌥⌘] | → Profiles, other gallery |
| Profiles | Delete | Back |
| Profiles | Esc | nothing |
| Gallery Settings | Home icon | → Home |
| Gallery Settings | Back button | Back |
| Gallery Settings | Forward button | Forward |
| Gallery Settings | The search field | → Home, typing in search |
| Gallery Settings | A persona in the persona switcher | → Home |
| Gallery Settings | Personas in the sidebar | → Personas |
| Gallery Settings | Photoshoots in the sidebar | → Home |
| Gallery Settings | Galleries in the sidebar | → Galleries |
| Gallery Settings | Clients in the sidebar | → Clients |
| Gallery Settings | Collages in the sidebar | → Collages |
| Gallery Settings | Vault in the sidebar | → Vault |
| Gallery Settings | Settings in the sidebar | Settings window |
| Gallery Settings | Galleries in the breadcrumb | → Galleries |
| Gallery Settings | Photos tab | → Photos |
| Gallery Settings | Profiles tab | → Profiles |
| Gallery Settings | Settings tab | nothing (already there) |
| Gallery Settings | Previous gallery button | → Gallery Settings, other gallery |
| Gallery Settings | Next gallery button | → Gallery Settings, other gallery |
| Gallery Settings | Client's name under the gallery's title | → Client page |
| Gallery Settings | The client options menu | nothing |
| Gallery Settings | The + Add document menu | nothing |
| Gallery Settings | More settings | nothing |
| Gallery Settings | ⌘[ | Back |
| Gallery Settings | ⌘] | Forward |
| Gallery Settings | ⇧⌘P | → Personas |
| Gallery Settings | ⇧⌘H | → Home |
| Gallery Settings | ⇧⌘K | → Clients |
| Gallery Settings | ⌘F | → Home, typing in search |
| Gallery Settings | ⌘1 | → Photos |
| Gallery Settings | ⌘2 | → Profiles |
| Gallery Settings | ⌘3 | nothing (already there) |
| Gallery Settings | ⌥⌘[ | → Gallery Settings, other gallery |
| Gallery Settings | ⌥⌘] | → Gallery Settings, other gallery |
| Gallery Settings | Delete | Back |
| Gallery Settings | Esc | nothing |
| Publish sheet | The sheet's Cancel or Close | → Photos |
| Publish sheet | ⌘[ | nothing |
| Publish sheet | ⇧⌘P | nothing |
| Publish sheet | ⇧⌘H | nothing |
| Publish sheet | ⇧⌘K | nothing |
| Publish sheet | ⌘F | nothing |
| Publish sheet | Delete | nothing |
| Publish sheet | Esc | → Photos |
| Client page publish sheet | The sheet's Cancel or Close | → Client page |
| Client page publish sheet | ⌘[ | nothing |
| Client page publish sheet | ⇧⌘P | nothing |
| Client page publish sheet | ⇧⌘H | nothing |
| Client page publish sheet | ⇧⌘K | nothing |
| Client page publish sheet | ⌘F | nothing |
| Client page publish sheet | Delete | nothing |
| Client page publish sheet | Esc | → Client page |
<!-- navigation-map:end -->

## Invariants

Each is enforced by the code named after it.

1. **The top bar and the sidebar are on every screen, each control once.** Home, Back, Forward, the search field and the persona switcher in the top bar; Personas, Galleries, Clients and Settings in the sidebar. Nothing is drawn over Home, Back, Forward or Settings: the loupe opens under the app's top bar and beside its sidebar (since the layout slice the originals loupe also covers the photoshoot's own header, never the app's top bar or sidebar), sheets and the selection's Send to PhotoBomb row stay clear of them. A sheet may cover the search and the switcher; under a sheet nothing moves anyway (invariant 9). (`--check-navigation`: each shown exactly once at every step, inside the window, a sheet's frame never over Home, Back, Forward or Settings, Send to PhotoBomb below the bar; `NavigationTests.testTheTopBarAndTheSidebarAreOnEveryScreen`.)
2. **Nothing moves.** Every navigation control has the same frame on every screen of a window state (size, light or dark, window or full-screen layout), the switcher too, whatever the persona's name. (`--check-navigation`, against the first step of each state; `LIGHTTABLE_REGRESSION=moving-icons` sizes the switcher to the name and is caught.)
3. **All navigation is in the content view.** No toolbar, no title bar accessory, and no control in the title bar but the traffic lights, so full screen, which hides the title bar and any toolbar, keeps every control. The bar is opaque and drawn as itself, with no title bar backdrop over it (macOS 26 draws a 90% opaque scroll-edge backdrop there unless the window says `toolbarBackground(.hidden, for: .windowToolbar)`). (`--check-navigation` at every step: no toolbar, no accessory, no stray control outside the content view; it renders the bar's strip of the whole window and of the content alone and compares them; in the full-screen layout, every control's middle hit-tests inside the content view; `AlphaTwentySevenTests.testTheWindowHasNoToolbarAndNoTitleBarControls`.)
4. **Every control takes its click.** No scroll view stretched under the title bar. (`--check-navigation` hit-tests along the bar, and every mouse row of the table is a real click on the control.)
5. **No dead ends.** Every place can be left by mouse and by keyboard (the first picker by choosing a card), and every place can be reached by mouse from the first picker. (`NavigationTests.testNoDeadEnds`, `testEveryPlaceIsReachableByMouseFromTheFirstPicker`.)
6. **A key does what its button does.** ⌘[ is the Back button, ⇧⌘P Personas in the sidebar, ⇧⌘H the Home icon and Galleries, ⇧⌘K Clients, ⌘F the search field, ⌘1 the Photos tab, and so on, in every place; where the button is dimmed, the key does nothing too. (`testTheKeysDoWhatTheirButtonsDo`, `testTheFirstPickerOffersOnlyThePersonas`.)
7. **Esc closes the top layer first, and never leaves a screen.** A sheet, then the loupe (to the grid, its photo selected), then the selection. (`testEscClosesTheTopLayerFirst`.)
8. **Delete is navigation only.** On a screen it goes Back. It does nothing on the first picker, while typing in a field, in the loupe, or under a sheet or alert. Nothing in the app ever deletes on Delete. (`BackKeyRule`, `testDeleteIsOnlyEverBack`.)
9. **Nothing moves under a sheet or alert.** The Go menu's shortcuts still reach the menu bar while a sheet is up; they do nothing until it closes. Open panels count as sheets. (`GoCommands.move`, `testNothingMovesUnderASheet`.)

## Every dialog follows the sheet rule

Sheets: New Persona, Edit Persona, New and Edit Client, Document Details, Choose a Cover, a visitor's profile, Publish, Publish Client Page, Export to Finals (alpha 42: while it runs, Esc and Stop stop it after the file in hand; once finished, Esc and Done close it). Alerts and confirmations: Add a document (Other… in a gallery's + Add document), Delete Persona, Move to the Trash, Couldn't make the client folder, Couldn't do that, Publish LIVE, Send to PhotoBomb's "Send anyway?" and its notice, Change gallery key (in the Settings window). Open panels: Open Finals Folder, choosing a Clients, Templates, logo or cover. In all of them Esc (or Cancel) closes, and the window behind does not move until it has.

## What the check covers, and what it cannot

`LightTable --check-navigation` (also `--check-top-bar`, the older name) builds the window with the example galleries in a temporary folder and a throwaway persona list, orders it in at -30000, -30000 and never activates the app (its activation policy is prohibited, so it cannot take the foreground). Since alpha 31 `HarnessWindows` keeps it there: AppKit may not constrain its frame back onto a screen, no frame setter may put it or a sheet on one, and every window, sheet and popover is at alpha 0, below the desktop, blind to the mouse and unanimated. The check refuses to start, and stops at any step or within a fifth of a second, if any window is visible or overlaps a display, by AppKit's frames and by the window server's (exit 3). `LIGHTTABLE_CHECK_WINDOW_ONLY=1` checks only the window, a sheet and an alert, and prints their measured frames. For every row of the table it gets the window to the row's place, clicks the control or presses the key with real events through `NSApp.sendEvent`, and checks where the window lands. At every step it checks invariants 1 to 4. It walks the whole table in five window states: at 1280 and at 960 points wide (the window's minimum), in light and in dark, and then in the full-screen layout at 1280 wide in light. After each state it scrolls each screen with a scroll view to its end and checks the bar again and that Home still takes a click. It exits 1 and prints every failure.

**The full-screen layout is not real full screen.** AppKit refuses the full-screen style mask outside its own transition (it throws `NSGenericException`), and a real transition would take over a Space on the display, which the check must never do. So in the fifth state the window stays where it is, and the check does what full screen does that matters to the navigation: it hides the window's title bar view (and the traffic lights with it) and posts `NSWindow.didEnterFullScreenNotification`, the notification the window's chrome listens to in real full screen, so the content lays out as full screen shows it (Home 16 points in). There it also checks, at every step, that every navigation control's middle hit-tests to a view inside the content view. In every state it checks that the window has no toolbar, no title bar accessory and no control outside the content view but the traffic lights. What real full screen does beyond that (the menu bar sliding down over the top of the window when the pointer reaches the top edge, the full-screen Space itself) is not exercised.

Under a sheet, the check tells which one is open by a tag on its content (alpha 29: `sheet.publish`, `sheet.clientPublish`, `sheet.newPersona`), not by the screen behind it, so a step that opens Document Details, an alert or any other sheet over a screen fails as "a sheet or alert that is not in the map" instead of passing as the Publish sheet.

The persona switcher is a popover: its row is a click on the switcher, then on the first persona in the list that opens, and the check fails if the list stays open after.

`LIGHTTABLE_REGRESSION=dead-bar,dimmed-bar,moving-icons,delete-loupe,delete-text` (Debug) puts back known bugs one by one, so the check can be shown to catch each: a unified toolbar (alpha 5's dead bar; now also caught as a toolbar full screen would hide), the title bar's backdrop over the bar (alpha 6's dimmed bar), the persona switcher sized to the persona's name so it moves (alpha 6's moving icons, as alpha 27 has it), Delete going Back from under the loupe, and Delete going Back while typing in a field. `LIGHTTABLE_CHECK_QUICK=1` walks the table twice, at full width in light, in a window and in the full-screen layout.

What it cannot do, and how it stands in:

- **It is never the key window.** An app that may not activate has no key window, so the check makes AppKit treat its window (or the sheet or the switcher's popover over it) as key, in its own process only. Keys then reach the window as they would for a person.
- **Menu shortcuts are made from keyboard events.** A hand-made event with Shift does not match a ⇧⌘ shortcut the way a keyboard's does, so shortcuts are built from `CGEvent` keyboard events (never posted to the system). SwiftUI updates the menu bar's items only when it is about to show them, which a background app never does, so the check asks for that update before each key.
- **No fades.** A window off every screen has no display clock, so a fade never ends and the screen it leaves stays in the view tree. The check switches every screen, section, loupe and More settings animation off (`Theme.motion`, alpha 31: `Motion.style` is instant while `--check-navigation` runs), so each step lands at once; the motion itself is not checked.
- **The Settings window is not opened.** It would appear on screen, so in the check Settings in the sidebar counts a request instead. That ⌘, opens it is checked only as the menu item being there.
- **Plain keys are hand-made events** addressed to the window (Delete, Esc, Space). The window's key monitor, which every key event passes through first (hand-made ones included), takes a plain Backspace while the loupe is open (`BackKeyRule.stopsInLoupe`), so it reaches neither the loupe nor the grid behind it; the check confirms Delete in the loupe moves nothing.
- **Menus are seen, not opened.** Opening a menu would hold the check inside the menu's own tracking loop, so for + New contract, the client options menu and + Add document it checks only that the control is on the screen (scrolling a form to its end if need be) and that the window has not moved. Their items only add a document or open a client sheet.
- **Not exercised:** real full screen (above), Tab and Space under the system's keyboard navigation (the way to choose a card without the mouse), right-click menus, drag and drop, the open panels, Quick Look, Send to PhotoBomb itself (it opens another app), and any real pixels on a real display. Light and dark are checked by appearance, not by eye; nothing of the alpha 27 layout has been looked at on a screen.

## Copying the pattern into another app

- **Window chrome**: `.windowStyle(.hiddenTitleBar)`, full-size content, a transparent title bar with its title hidden, and no toolbar at all (`WindowChrome`), `toolbarBackground(.hidden, for: .windowToolbar)` on the root view, `ignoresSafeArea(.container, edges: .top)`. Never a toolbar or a title bar accessory: full screen hides both, and with them anything in them.
- **Layout**: one root view (`ContentView`) that draws the top bar across the window and the sidebar down the left once, with the screen beside the sidebar. Screens never draw the top bar or the sidebar; their own buttons go in their page header.
- **Top bar**: Home, Back and Forward at the left (after the traffic lights' 92 points in a window, 16 in full screen, from `didEnterFullScreenNotification` and `didExitFullScreenNotification`); the search in the middle; the persona switcher at the far right in a fixed width.
- **Sidebar**: the app's main places at the top, the chosen one highlighted with the accent on its icon; Settings at the foot under a divider.
- **History**: one `Navigator` per window, places as an enum, Back and Forward through it only.
- **Keys**: a Go menu with Back ⌘[, Forward ⌘], then the app's main places on ⇧⌘ letters and sections on ⌘1 to ⌘9, each guarded so it does nothing under a sheet, and disabled exactly when its button is; ⌘F to the search from anywhere. Delete through one rule like `BackKeyRule`, from a local key monitor, never from a view's key handler.
- **Motion** (alpha 31): one rule in one place (`Motion`, `Theme.screenTransition`): a 0.22 s ease-in-out cross-fade for every screen and section change, the arriving screen drifting 12 points in from the trailing side when going deeper and from the leading side when going back out, chosen by where the window goes, not by which button; the leaving screen only fades. The two overlap in a ZStack. Reduce Motion: fade only. Off-screen checks: none.
- **Layers**: overlays such as the loupe open under the screen's header, not over it (layout slice: the photoshoot's originals loupe now covers that screen's own header too, so its bars meet the screen's edges; the top bar and the sidebar stay on top); Esc closes them; Delete does nothing in them.
- **The map and its check**: the navigation as one table in code (`NavigationMap`), this document generated from it, unit tests on its promises, and an off-screen walk of every row with real events, including a full-screen layout.

211-D (2026-12-21): beside the editor and Decision mode the stage timeline is a drawer (`TimelineDrawer`): a narrow strip with a timeline icon and a chevron when closed, the full timeline when open, one remembered setting for both modes, closed until first opened. Its stage rows still navigate (a click closes the loupe, then shows that stage); `photoshoot.stages.drawer` is the handle. No table rows change.
