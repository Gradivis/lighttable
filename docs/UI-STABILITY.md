# Planned: UI-stability pass

Not started. Scheduled after the photoshoot slices (ingest, previews, batch delete, Originals/Finals switcher, edit hand-offs).

## The rule

The user: "lots of moving UI items when switching between tabs or views or settings. I don't like UI elements that shift position, especially ones that are used often."

Frequently used controls keep a fixed position across tabs, views and settings: switches (Photoshoots | Galleries, Originals | Finals), filters, sort, search, and the pick and flag actions. Reserve the space instead of letting items appear or vanish and push others around. A control that does not apply is shown disabled or empty in its place, not removed.

## Until the pass

From alpha 37 onward, avoid adding new position-shifting UI where it is cheap to avoid (new controls get a fixed slot; conditional items reserve their space).

## Items known to shift (from build reports; verify on a real screen when planning the pass)

- Home filter row: the Backup menu appears only once a backup destination exists, so the row changes with settings.
- Home filter row: the persona menu and the client menu change what is shown, and gallery cards gain a persona line under All personas, so card height can differ.
- The Photoshoots | Galleries switch lives in Home's header; Galleries adds Sort, so the controls beside the switch differ between its two sides.
- Gallery header: the publish-state chip is hidden for an unpublished gallery (alpha 33), so the title and buttons sit differently from a published one.
- Photoshoot screen: the "missing" and "No preview" tiles and the picks count change the grid and header as files change.
- Photoshoot header: buttons (Show in Finder, Add from a Card or Folder, galleries links) vary with what the photoshoot has.
- Settings and Profiles tabs: heights differ between tabs, so the window content jumps when switching.
- Sheets (New Photoshoot, Add from a Card) resize as steps change.

## How to run the pass

Plan first with the user, with a short list of the fixed slots per screen. Add a navigation-check assertion that the frame of each frequent control is identical across the screens that show it, so a regression is caught by the harness rather than by eye.
