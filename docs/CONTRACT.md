# LightTable contract, version 1

The written interface between the LightTable Mac app and the display engine (ADR 0002). Anything the app relies on is written here; anything not written here is the engine's own business and may change freely.
## 1. Principles

- The Finals folder and its gallery sidecar are the source of truth (ADR 0001). The server holds a published copy of what the engine needs, plus state that only visitors create (favourites, releases, consents, logs).
- The app writes app-owned files; the engine writes engine-owned files. Neither writes the other's. The app reads engine-owned files back over SSH; there is no owner HTTP API in v1.
- Originals stay off the server (ADR 0003, ADR 0006). The server gets the 800/1200/2000 px webp web variants only; full-size originals are shared on Proton Drive, and visitors allowed them get a link (section 7).
- No secrets in the repo, the sidecar, the manifest or anywhere under the docroot. Passwords and PINs live in plaintext only in the Mac Keychain; the server holds hashes. SMTP credentials and the consent seal key live only in the install's private directory, outside the docroot, mode 600.

## 2. Server layout

One install serves many galleries under a base path (for example `<docroot>/proofs/`, URL `/proofs/<slug>/`, mapped to `proofs/<CODE>/` by generated `.htaccess` rewrites).

```
<base>/                      engine-owned
  .htaccess                  generated: slug aliases, denials (section 2.1)
  install.php                non-secret per-install settings (section 10)
  *.php, lib/, skin/, bin/   engine code, vendored libraries, site skin, CLI hooks
  .sessions/                 PHP sessions
  clients/<CLIENT>/client.json  app-owned, since alpha 28: a client hub record, web-denied (section 4.7)
  <CODE>/
    config.json              app-owned: the engine's view of the sidecar (section 4)
    manifest.json            app-owned: sets and images (section 3)
    img/<name>-<w>.webp      app-owned: web variants, w in 800, 1200, 2000
    full/                    app-owned, optional, legacy: emptied by every publish since alpha 12 (section 7)
    release-form.pdf         app-owned: blank release, when release is required
    documents.json           legacy: written by alpha 28 only, never since alpha 29; ignored on gallery pages (section 4.7)
    <page and endpoints>     engine-owned (section 6)
    favourites/<profile>.json engine-owned (section 6.2)
    release-state.json       engine-owned (section 8)
    release/                 engine-owned: uploaded signed releases
    selection-consent.json   engine-owned: consent ticks (section 8)
    consents/                engine-owned: signed consent records and PDFs
    logs/*.jsonl             engine-owned: downloads, logins, email outcomes
<private>/                   outside the docroot, mode 700
  secrets.php                SMTP password, consent seal key (mode 600)
  config-backups/            optional
```

Note (2026-11-06): the engine serves each gallery's page and endpoints from `route.php` and `engine/` under `<base>/`, not from files inside `<CODE>/`, so a gallery folder holds no PHP. The "page and endpoints" line above names what visitors reach, not files in the folder.

Publishing is rsync over SSH. The app may create, replace and delete only its own files. It may delete within `img/` (stale variants) and `full/` (since alpha 12, every file in it: nothing is uploaded there any more, so full-size files an older publish left are removed to save space). It never passes `--delete` at `<CODE>/` level and never touches engine-owned paths. A gallery published since alpha 12 may have an empty `full/`, or none.

Since alpha 19 a DEV publish first runs one read-only command over the same SSH login, `cd && pwd -P && realpath -m -- <dev base> [<live base>] <dev base>/<CODE>` (alpha 20 added the last), and goes on only if the server's own answer is exactly the home folder and one line per folder (four with a LIVE base, three without), and puts the DEV base apart from the LIVE base: not the same folder, neither inside the other (links resolved), neither `/` nor the SSH home; and `<dev base>/<CODE>` must resolve to exactly the resolved DEV base plus `/<CODE>`, so a gallery folder that is a link (into LIVE or anywhere) stops it. A leading `~` is passed bare only as `~` or `~user` with the user starting with a letter, digit or `_` (alpha 21: `~..` and `~.x` are refused). Any other answer, a failed login or a timeout stops the publish before the engine is asked and before anything is uploaded or deleted. Every ssh the app runs has `ConnectTimeout=8`, `ServerAliveInterval=15` and `ServerAliveCountMax=4`, every rsync `--timeout=60`; Stop in the Publish sheet ends whichever is running, leaving what an upload already sent in place for the next publish to put right.

### 2.1 What is never servable

Every file under `<base>` is denied directly except the gallery page and the endpoints in section 6. Images, manifests, JSON, JSONL, PDFs and zips are served only through endpoints that check the session. `release/`, `consents/`, `favourites/`, `logs/`, `.sessions/`, `lib/`, `skin/`, `bin/`, `install.php` and `config.json` are forbidden outright, and so are `clients/` and every gallery's `documents.json` (since alpha 28; the engine reads them and renders what it shows). HTTPS is forced three ways: `proof_force_https()`, the `.htaccess` rewrite, and HSTS.

## 3. Manifest

One `manifest.json` per gallery, written whole by the app:

```json
{
  "contract_version": 1,
  "generated": "2026-11-03T14:00:00Z",
  "variants": [800, 1200, 2000],
  "sets": [
    { "key": "nova-nights", "label": "Nova Nights",
      "images": [
        { "name": "nova-nights-1", "aspect": 0.6667, "widths": [800, 1200, 2000],
          "download_name": "5DM01010.jpg" } ] },
    { "key": "consent", "label": "Image Consent", "action": "consent",
      "images": [ { "name": "nova-nights-1", "aspect": 0.6667, "widths": [800, 1200, 2000] } ] }
  ]
}
```

- `name`: `^[a-z0-9]+(-[a-z0-9]+)*$`, unique across the whole gallery (favourites and consent are keyed by name). An image may appear in more than one set with the same name.
- `widths`: the variants actually uploaded for this image, ascending. The allow-list stays manifest-derived.
- `download_name`: the filename a visitor's download is saved as. Replaces `consent_jpeg_names` and is also what the consent PDF prints. Optional; default `<name>.<ext>`.
- `full`: filename under `full/`, present only when a full-size file has been uploaded. Legacy: the app has not written it since alpha 12 (section 7). The engine keeps honouring it for a manifest that still has it.
- `action`: absent for an ordinary set; `"consent"` marks the Image Consent set (at most one). First set is the default tab; one set means no tab bar.
- Order of sets and images is display order. The engine never sorts.
- The engine keeps reading the two legacy shapes until every live gallery has a `manifest.json`.

## 4. Gallery sidecar and the server config

The app reads and writes `<Finals>/gallery.json`, preserving unknown fields and writing by write-then-rename (the scaffold's rule). On publish it derives `<CODE>/config.json` for the engine. The engine never reads the sidecar and never writes `config.json`.

| Sidecar field | Engine reads (in `config.json`) | Notes |
|---|---|---|
| `contract_version` | yes | Section 11. |
| `name` | yes, as `name` | Shown on the gate and page. Replaces `client`. |
| `proof_code`, `slug`, `site` | yes, as `code`, `slug` | `site` is app-only. |
| `type` (`client\|portfolio\|press`) | yes | Picks page behaviour. |
| `profiles[]` | yes, transformed | Section 5. Sidecar keeps id, name, email, download override; `config.json` gets hashes instead of the Keychain plaintext. |
| `master` | yes, transformed | `{enabled, open}`; `config.json` gets `pin_hash`. `open: true` lets anyone in as the master. |
| `downloads` | yes | Section 7. Replaces `download`. |
| `release` | yes | `{required: bool}`. Section 8. |
| `consent` | yes | Bool; the consent set must also exist in the manifest. |
| `email` | yes | `{notify_owner_on_favourites: bool}`; invitations are triggered by the app. |
| `download_link` | yes, as `downloads.external_url` | An older Proton Drive link; kept as an optional extra, gated like full size. The app does not edit it. |
| `originals_url` | yes, as `downloads.originals_url` | Since alpha 12. The gallery's originals link on Proton Drive, edited in the app; section 7. Written to `config.json` only when valid. |
| `notes` (`{name: text}`) | no | Per-photo notes. App only. |
| `order`, `expires`, `photos` | no | Display order, expiry, ratings and flags. App only; section 4.1. |
| `persona`, `cover`, `tags` | no | App-only; section 4.3. |
| `id` | no | App-only (alpha 56): the gallery's stable id, a lowercase UUID, written once and never changed. LightTable keeps the gallery's PINs and links in the Keychain under it, so a moved folder keeps them, and Re-point checks it. A copy of a folder carries the same id; LightTable then keeps the copy's PINs and links by its folder's path. |
| `requires` | no | App-only; section 4.4. |
| `project`, `people`, `category`, `pool`, `created`, `updated`, `source`, `image_prefix`, `page`, `delivery`, `proton_zip`, `publish.*` | no | App and pipeline bookkeeping. |

`config.json` also carries `credential_rev` per profile and for the master (section 5.3). It is denied to the web and holds only bcrypt and SHA-256 hashes, never plaintext.

**Reserved: content ratings (2026-11-15, alpha 32; additive, no contract version bump).** A later slice may add a gallery-level `content` and a per-photo `photos.<key>.content` to the sidecar, each a plain string, one of `none`, `nudity`, `sexual`, `explicit`, or `null` or absent for not set, set by hand only. The per-photo one is never called `rating`: `photos.<key>.rating` is the existing 1 to 5 star rating (section 4.1). The app already keeps sidecar keys it does not know on every write. `photoshoot.json` reserves the same `content` shape (`docs/PHOTOSHOOT.md`). Alpha 57: per-image content flags exist inside LightTable in a photoshoot's picks.json, unchanged. Content flags in the sidecar (2026-11-29, additive, still contract version 1): the per-photo `photos.<key>.flags` list (section 4.1), several per photo, and `photos.<key>.content` is then the highest of them, derived by the app whenever it changes the flags. A per-photo `content` with no `flags` (set by hand) is left as it is. The gallery-level `content` stays reserved. Nothing of either is sent in `config.json` or `manifest.json` yet.

### 4.1 App-only sidecar fields (added 2026-11-03, alpha 1)

Fields the app owns that the engine never reads. Optional, so adding them does not change `contract_version` (section 11). A photo's **key** is its path within the Finals folder, with `/` separators and no leading slash: `IMG_0142.jpg` for a loose photo, `Ceremony/IMG_0142.jpg` in a subfolder.

| Field | Shape | Meaning |
|---|---|---|
| `order` | array of photo keys | Display order. Photos not listed follow in folder order; keys no longer in the folder are dropped on the next save. |
| `expires` | `"YYYY-MM-DD"` or absent | The gallery's planned end date. |
| `photos` | object, photo key to entry | Per-photo state. An entry with nothing left in it is removed; keys inside an entry that the app doesn't know are kept. |
| `photos.<key>.rating` | integer 1 to 5, absent for none | The photographer's star rating. |
| `photos.<key>.flag` | `"pick"`, `"reject"`, absent for none | The photographer's cull flag. |
| `photos.<key>.flags` | array of strings (`nudity`, `sexual`, `explicit`), absent for none (2026-11-29) | The photo's content flags, several allowed; none means safe for work. A name this version does not know (a later one, another tool's) is read, kept on every write and counts as a flag; a value that is not a string is kept and is not a flag; a single string reads as one flag. Rewritten only when the flags are changed in the app. |
| `photos.<key>.content` | `"nudity"`, `"sexual"`, `"explicit"`, absent for none | The highest known level among `flags` (none < nudity < sexual < explicit), written with every change to `flags` and removed when no known flag is left. With no `flags` key it is a hand-set value (section 4, "Reserved") and is never changed. |

Sets (the gallery's tabs) are not stored: they are the Finals folder's subfolders that hold photos, each labelled by its path within the folder, plus an "All" set first when some photos sit directly in the folder. A future manifest maps them to `sets[].key` and `label` (section 3).

```json
"order": ["IMG_0001.jpg", "Ceremony/IMG_0142.jpg"],
"photos": { "Ceremony/IMG_0142.jpg": { "rating": 4, "flag": "pick" } }
```

### 4.2 Client (added 2026-11-03, alpha 2)

App-only and optional, so `contract_version` stays 1. The person or organisation a gallery is for; a gallery has no client or one. Since alpha 4 a client may also have a client folder with its own `client.json` (section 4.5); the sidecar keeps a copy of the id, name, email and notes, and the two are matched by `id`. Editing a client rewrites that copy in each sidecar naming it. A client only named in sidecars still works, and giving it a folder copies its name, email and notes and keeps its `id`, so no sidecar is rewritten. Nothing here comes from or goes to any address book or CRM.

| Field | Shape | Meaning |
|---|---|---|
| `client` | object, or absent for none | |
| `client.id` | string, lowercase letters, digits and hyphens | Stable key; galleries with the same `id` share the client. |
| `client.name` | string, required | Shown on home cards and the Clients screen. |
| `client.email`, `client.notes` | string, absent when empty | |

Keys inside `client` that the app doesn't know are kept while the `id` stays the same. A plain string in `client` (an older tool's shape) is read as the client's name and left as it is until the client is changed in the app.

```json
"client": { "id": "anna-ferreira", "name": "Anna Ferreira", "email": "anna@example.com" }
```

### 4.3 Persona, cover and tags (added 2026-11-04, alpha 3; app-only)

App-only and optional, so `contract_version` stays 1; the engine never reads them. Keys the app doesn't know stay as they are, and each of these is written only when it is changed in the app, so a value another tool wrote meanwhile survives a save.

| Field | Shape | Meaning |
|---|---|---|
| `persona` | string, lowercase letters, digits and hyphens; absent for none | The key of the persona the gallery belongs to. Personas themselves live in the app (`~/Library/Application Support/LightTable/personas.json`, non-secret only), not in any sidecar. A key no persona has is kept and the gallery shows as unassigned. The gallery pipeline writes the same field with its own short keys, so a persona given the same key picks those galleries up. |
| `cover` | photo key (section 4.1), absent for the first photo | The photo shown on the gallery's card. Kept while that photo is missing; the card then falls back to the first photo. |
| `tags` | array of strings, absent when empty | Kinds of shoot. Compared without regard to case or accents; the first spelling is kept. No list of allowed tags. |

```json
"persona": "studio", "cover": "Portraits/IMG_0412.jpg", "tags": ["Wedding", "Portrait"]
```

### 4.4 Required documents (added 2026-11-04, alpha 4; app-only)

App-only and optional, so `contract_version` stays 1; the engine never reads it. Written only when changed in the app.

| Field | Shape | Meaning |
|---|---|---|
| `requires` | array of strings, absent until edited | The documents the gallery needs from its client: `release`, `contract`, `consent`, or the user's own names. While absent, the app derives it from `release.required` (gives `release`) and `consent` (gives `consent`); turning either of those on adds it to an edited list. A built-in name is met by a document of that type (section 4.6); any other name by an `other` document with that title, compared without regard to case or accents. |

The app shows each one's status from the client's `documents.json` (missing, needed, sent, signed, expired), preferring a document for this gallery's `proof_code` over one for all the client's galleries, then the furthest along. The Publish step warns about any not signed and never blocks.

```json
"requires": ["contract", "release", "consent", "Venue permit"]
```

### 4.5 Client record: `client.json` (added 2026-11-04, alpha 4; app-only)

Not a sidecar and not on the server: `<Clients folder>/<client-slug>/client.json`, where the Clients folder is chosen once per persona in the app (kept in `personas.json` as a path and a bookmark). One folder per client, named by a slug of the client's name (`-2`, `-3` when taken). The app creates client folders and writes `client.json` and `documents.json`; it never moves, renames or deletes a client folder. Human-readable, written by coordinated replace, re-read inside the write; keys the app doesn't know are kept.

| Field | Shape | Meaning |
|---|---|---|
| `version` | integer, 1 | |
| `id` | string, lowercase letters, digits and hyphens | Matches `client.id` in sidecars (section 4.2). May differ from the folder name. |
| `name` | string, required | |
| `email`, `phone`, `notes` | string, absent when empty | |
| `persona` | string | The persona's key, for reading without the app. The app goes by the Clients folder the record sits in. |
| `crmSlug` | string, absent when empty | A reference to the person in the user's CRM. Nothing reads from or writes to the CRM. |
| `created` | ISO 8601 date-time | Set once. |

```json
{ "version": 1, "id": "anna-ferreira", "name": "Anna Ferreira", "email": "anna@example.com",
  "persona": "studio", "crmSlug": "anna-ferreira", "created": "2026-11-04T10:00:00Z" }
```

### 4.6 Client documents: `documents.json` (added 2026-11-04, alpha 4; app-only)

`<client folder>/documents.json` lists the client's documents; the PDFs themselves sit in `<client folder>/documents/`. Adding a PDF copies it in under its own name (`-2` and so on when taken) and never changes the original. Removing an entry leaves its file in place; the app moves a file to the Trash only on its own explicit command. Keys the app doesn't know are kept, at the top level and inside each entry (matched by `id`).

| Field | Shape | Meaning |
|---|---|---|
| `version` | integer, 1 | |
| `documents[]` | array of entries | In the order the app shows them. |
| `.id` | string | Stable, `doc-` and 8 hex digits. |
| `.type` | `contract`, `release`, `consent`, `other` | |
| `.title` | string | |
| `.status` | `needed`, `sent`, `signed`, `expired` | A sent or signed document whose `expires` date has passed shows as expired without this changing. |
| `.sent`, `.signed`, `.expires` | `"YYYY-MM-DD"`, absent for none | |
| `.gallery` | gallery `proof_code`, absent for all the client's galleries | |
| `.file` | file name inside `documents/`, absent while there is no file | |
| `.title_from_file` | boolean (alpha 29) | The title was made from the PDF's file name and has not been edited since; the server is then sent the type's name (section 4.7). An entry written before alpha 29 has none: it is read as true when the title reads as its file's name (the whole name or its stem, ignoring case, accents, runs of spaces and a `-2` style suffix), when there is no title, or when there is no file left to compare (its PDF moved to the Trash, or a placeholder), since a typed title can't then be told from a file name, and is written out with the flag from then on. |

```json
{ "version": 1, "documents": [
  { "id": "doc-1a2b3c4d", "type": "release", "title": "Anna Ferreira release", "status": "sent",
    "sent": "2026-11-01", "gallery": "ANNATOMASS", "file": "Anna Ferreira release-2.pdf", "title_from_file": true } ] }
```

Since alpha 28 a summary of these documents reaches the server, built only as section 4.7 says, and since alpha 29 only in the client hub's `client.json`; `client.json` and `documents.json` in the client folder themselves never do. The release and consent seam (section 8) is unchanged.

### 4.7 Documents and the client hub on the server (added 2026-11-13, alpha 28; documents on the hub only since alpha 29; additive)

**Documents are shown only on the client hub** (`/c/<CLIENT>/`; the user's rule, alpha 29). One app-owned file carries them, `clients/<CLIENT>/client.json`; it is additive (an engine that does not know it ignores it), so `contract_version` stays 1. It is built by an allow-list serialiser (`ServerDocuments`), key by key; nothing from a local record is copied across whole.

**A gallery's publish carries no documents data at all** (alpha 29). Alpha 28 wrote `<CODE>/documents.json` with every publish; that is gone, and a stale copy in the app's staging folder is cleared before the upload (anything at the top of the staging folder that is not `config.json`, `manifest.json`, `img/`, `full/` or a required `release-form.pdf`), and the first rsync pass excludes `documents.json` and the engine-owned names of section 2 (`favourites/`, `release-state.json`, `release/`, `selection-consent.json`, `consents/`, `logs/`) as a second guard.

The items, as they sit in `client.json`'s `documents`. The first is section 4.6's example: its title, "Anna Ferreira release", came from its file (`title_from_file`), so it goes as the type's name and no client name reaches the server. The second is a requirement of the published gallery `ANNATOMASS` that no document meets yet.

```json
[{"id": "doc-1a2b3c4d", "type": "release", "title": "Photo release", "status": "sent",
  "sent": "2026-11-01", "signed": null, "expires": null, "action": "release_form", "gallery": "ANNATOMASS"},
 {"id": "need-annatomass-venue-permit", "type": "other", "title": "Venue permit", "status": "needed",
  "sent": null, "signed": null, "expires": null, "action": "none", "gallery": "ANNATOMASS"}]
```

| Field | Shape | Meaning |
|---|---|---|
| `id` | string, `^[A-Za-z0-9_-]{1,40}$` (the engine's `lt_doc_item` drops any other) | The local document's id; `need-<gallery>-<slug>` (the gallery's code in lower case) for a gallery's requirement with no document yet, cut to 26 characters after `need-` and ending in `-` and 8 hex digits of its SHA-256 when longer than 35. An id that does not fit the pattern (a hand-edited `documents.json`) is sent as `id-` and 16 hex digits of its SHA-256, the same every publish, never dropped. |
| `gallery` | gallery code, `^[A-Za-z0-9]{1,40}$`, or `null` | The gallery the item is for, or `null` for all the client's galleries. Gallery codes over 40 characters are refused at publish (alpha 29), since the engine would turn them into `null`. |
| `type` | `release`, `contract`, `consent`, `other` | |
| `title` | string, at most 120 characters | The document's title, control characters made spaces and format characters (bidi overrides and isolates, zero-width marks) removed. A title made from the file's name (`title_from_file`, section 4.6), or one that still reads as the file's name, is sent as the type's name instead. |
| `status` | `needed`, `sent`, `signed`, `received`, `expired` | As of the publish: a sent or signed document past its expiry date is `expired`. The app never writes `received` (no local status maps to it yet). |
| `sent`, `signed`, `expires` | `"YYYY-MM-DD"` or `null` | |
| `action` | `release_form`, `consent`, `none` | `release_form` for a release, `consent` for consent, `none` otherwise. |

The list is every entry of the client's `documents.json` that is for all their galleries or for one of `galleries` (one tagged to a draft, to another persona's gallery or to any other code is left out, never sent with a code the engine would read as null), then, for each of the client's published galleries (the `galleries` below), each entry of its `requires` that no document meets in the app's checklist (section 4.4), as `needed` with no dates and that gallery's code. A requirement a document meets is that document's item already, under the document's own `gallery` (`null` when it is for all the client's galleries). So everything a gallery page showed in alpha 28 is on the hub.

**`<base>/clients/<CLIENT>/client.json`**, the client hub's record, written only by Publish Client Page… and, in this version, only to DEV. One rsync of the staging folder's `clients/` into `<base>/`, which creates `clients/<CLIENT>/` and adds or replaces this one file; nothing is deleted. The DEV publish's rules apply as they are: one SSH login shared by every step and never retried, the server's own check that DEV is apart from LIVE (with `<dev>/clients/<CLIENT>` as the folder that must resolve exactly inside DEV), the engine's contract version, and one publish at a time in the app. Since alpha 29 a failed login at any step (the apart check, `version.php`, `install.php`) stops it there: no further ssh or rsync is started.

```json
{"version": 1, "name": "Anna Ferreira", "code": "ANNA-FERREIRA", "pin_hash": "$2y$10$...", "credential_rev": 2,
 "galleries": ["ANNATOMASS"],
 "documents": [{"id": "doc-1a2b3c4d", "type": "contract", "title": "Wedding contract (PLACEHOLDER)", "status": "needed",
                "sent": null, "signed": null, "expires": null, "action": "none", "gallery": "ANNATOMASS"}]}
```

| Field | Meaning |
|---|---|
| `name` | The client's name, control and format (bidi) characters removed as for titles (alpha 29). |
| `code` | The client folder's name as a slug (letters and digits, accents folded, anything else one hyphen), upper-cased: `^[A-Z0-9]+(-[A-Z0-9]+)*$`, at most 60 characters (the engine's `lt_client_load` refuses longer; alpha 29). It must not equal any gallery's code (compared without case), any other client folder's code in any persona (alpha 29: "Anna Ferreira" and "anna_ferreira" are both `ANNA-FERREIRA`, and the second publish would replace the first's record), `clients`, `c`, or any reserved slug (the engine's `reserved_slugs` when it gives them, else the app's copy, which since alpha 29 holds `clients` and `c` too), compared in lower case. The fix for any clash is renaming a client folder. The hub is served at `<site><path>c/<CLIENT>/`, `<path>` being the gallery path (`publish.url_path`, else `/proofs/`). |
| `pin_hash` | bcrypt, cost 10, as for gallery PINs (section 5). The client PIN is 4 or more digits and at most 72 bytes; plaintext lives only in the Keychain item with the gallery PINs, keyed by the client's own `client.json` path, and never in any sidecar, record or log. |
| `credential_rev` | Starts at 1 and is bumped on every change of the PIN, as section 5.3. |
| `galleries` | The codes of the client's galleries in this persona that have been published (DEV or LIVE). |
| `galleries` (alpha 29) | Each must be `^[A-Za-z0-9]{1,40}$`; a client page whose galleries include a longer code is refused. |
| `documents` | The items above: the client's documents and their published galleries' unmet requirements. The only place documents reach the server. |

**Never sent:** a document's contents, file names or paths; the client's email, phone, notes or CRM slug; any PIN or link token in plaintext; any local path.

## 5. Access: profiles and the Master PIN

- **Profile**: `{id, name, email?, pin_hash?, link_hash?, downloads?, credential_rev}`. `id` matches `^[a-z0-9-]{1,40}$` and never changes once favourites exist. A profile has a PIN, a link, or both.
- **Hash formats** (note, 2026-11-06): `pin_hash`, for profiles and the master alike, is always a bcrypt hash (`$2y$`, as PHP's `password_hash` makes and `password_verify` checks; the app makes it with cost 10). `link_hash` is the lowercase hex SHA-256 of the link token.
- **PIN entry**: the gate asks for a PIN only. The engine checks it against every profile's `pin_hash` and the master's; the app guarantees PINs are unique within a gallery.
- **Throttle**: failed sign-ins are limited per visitor and per gallery. The limits are the engine's own and may change.
- **Session rules**: the session id is regenerated on every sign-in. The session cookie lasts 8 hours and is Secure, HttpOnly and SameSite=Lax, with its path from `cookie_path` (default `/proofs/`). Sessions are stored in `<base>/.sessions/`, denied to the web. JSON endpoints only check whether a visitor is signed in, so a lapsed session never counts as a failed attempt.
- **Link**: `/<base>/<slug>/?k=<token>`, the token 128 random bits as hex, stored as SHA-256 (the `consent-confirm.php` pattern). A valid token signs in as that profile, then redirects to the same URL without `k`, so the token never sits in history or a Referer. An invalid token falls through to the PIN gate and counts toward the throttle.
- **Master**: role `master`. Can browse every set; can download only if `downloads.master` allows (section 7); cannot save favourites, sign consent or upload a release. `master.open: true` grants the master role without a PIN.
- **Session**: `$_SESSION['lt_' . strtolower(code)] = {role: "profile"|"master", profile: id|null, rev: credential_rev, at: unix}`. The key is derived from the gallery code, so two galleries can never share a login.

### 5.3 Revocation

Changing a profile's PIN or link, or deleting the profile, bumps (or removes) its `credential_rev` in `config.json`. Every request compares the session's `rev` with the current one and drops the session on a mismatch. The same applies to the master, whose `credential_rev` is also bumped when the gallery is closed (`master.open` from true to false, or the master turned off while open; since alpha 12). The app keeps a master revision for every gallery, PIN or not (since alpha 13).

**Floors** (alpha 14). A revision the app publishes never repeats or goes below one a session could carry. Two floors apply, and the app takes the higher:

1. **The target's live `config.json`** (the primary floor). Before writing anything, every publish reads `<CODE>/config.json` as it is on the target: read-only, over the same SSH login as the version check (`cat` of that one path; exit 44 means no file), or from disk for a local folder. For the master and for each profile id found in both, the new `credential_rev` is raised to the live one plus 1 when it is lower, or when it is equal but the credential differs (another `pin_hash` or `link_hash`, or the gallery closed or the master turned off since). That is what happens after a missed Keychain entry (the folder moved or renamed, the item lost, another Mac). No file there means a first publish, with no floor. A file that can't be read or parsed, or whose master or any profile lacks a `credential_rev` from 1 to 2147483647 (or a profile its `id`), means the floor is unknown: the app refuses to publish and says so, and never guesses.
2. **The sidecar record** (`publish.master_rev`, app-only). The highest master revision any publish may have put on a server, written just before each upload (an upload failing part-way may already have placed `config.json`) and read again from disk at the start of every publish (another Mac may have published). A master entry made new, or found behind it, goes above it. A gallery published before alpha 13 has no record, so the app first assumes the default 1 went up; the live `config.json` floor then corrects that guess. A `publish.master_rev` that is present but not a whole number from 1 to 2147483647 stops the publish with a message until it is corrected or removed by hand.

Revisions stay within 1 to 2147483647, so adding one never overflows. A master entry from before alpha 12, whose open state is unknown, is bumped on its first close: an extra bump only ends sessions.

## 6. Endpoints

All paths are relative to `/<base>/<slug>/`. JSON endpoints answer `{"ok":true, ...}` or `{"ok":false,"error":"<code>"}` with a matching status, never HTML. Guards: `Cache-Control: private, no-store`, Origin host must match when present, `Content-Type: application/json` on POST, body capped at 2048 bytes, unknown names refused against the manifest.

| Path | Method | Who | Purpose |
|---|---|---|---|
| (page) | GET | gate | The gallery. `?set=<key>` survives login; `?k=` link login. |
| `asset.php?f=<file>` | GET | any role | Web variants and `manifest.json`, allow-listed by the manifest. |
| `favourites.php` | GET, POST | profile (GET also master) | Section 6.2. |
| `download.php?f=<name>&size=web\|full` | GET | per section 7 | One image as an attachment. |
| `selection.php` | GET, POST | profile (GET also master) | Consent ticks. |
| `consent.php` | POST | profile | Sign the consent selection. |
| `consent-confirm.php?t=<token>` | GET | token only | Email confirmation. |
| `release.php` | GET `?action=download`, POST | profile | Blank form; signed upload (section 8). |

Error codes: `auth`, `read_only` (a master tried to write), `bad_request`, `bad_origin`, `unknown_photo`, `locked`, `disabled`, `not_allowed` (download not permitted), `release_required`, `storage`, `method_not_allowed`.

### 6.2 Favourites

One state per profile.

```
GET  favourites.php
  -> {"ok":true,"profile":"anna","read_only":false,"rev":3,
      "favourites":["nova-nights-1","nova-nights-4"],"submitted_at":null}
     (master: {"ok":true,"profile":null,"read_only":true,"rev":0,"favourites":[],"submitted_at":null})

POST favourites.php  {"name":"nova-nights-1","favourite":true}
  -> same shape as GET, after applying it   (master: 403 read_only)

POST favourites.php  {"action":"submit","note":"optional, 500 chars max"}
  -> same shape, submitted_at set; fires the owner notice (section 9)
```

Storage, one file per profile, read-modify-write under one exclusive lock:

```json
{ "profile": "anna", "rev": 3, "updated_at": "2026-11-03T14:02:11Z",
  "favourites": { "nova-nights-1": "2026-11-03T14:01:50Z" },
  "submissions": [ { "at": "2026-11-03T14:05:00Z", "count": 2, "note": "" } ] }
```

The public view drops names no longer in the manifest, as `selection_public()` does. Favourites never lock; a profile may keep changing them and submit again. The app pulls `favourites/*.json` over SSH and treats them as read-only.

## 7. Downloads

Two sizes, no zip in v1.

- **Web**: the largest declared webp variant (normally 2000 px), served by `download.php` as an attachment named from `download_name` (extension `.webp`).
- **Full** (the originals link, since alpha 12): `downloads.originals_url`, an https address on Proton Drive where the user shares the full-size originals. It is a link only: the engine renders it for a visitor whose effective permission includes `full`, and never fetches, proxies, stores or checks what is behind it. The app uploads no full-size file and empties `full/` on every publish (section 2), so the server keeps no originals. Absent when the gallery has none; then a visitor allowed `full` simply sees no link (the app warns before publishing, and does not block).
- **Legacy full-size files**: the engine keeps serving `full/<file>` through `download.php?size=full` for a gallery whose manifest still names one (`full`, section 3), so a gallery published before alpha 12 and not republished keeps working. A republish from the app removes those files and the manifest's `full` names together.

The app accepts as `originals_url` only (alpha 13): plain ASCII, at most 2048 bytes; no whitespace or control characters, and none of `\ " ' < >` or a backtick anywhere (a browser reads `\` as `/`, so `https://evil.com\@drive.proton.me` would go to evil.com); `https` scheme; no user name or password and no port; a host of letters, digits, dots and hyphens only (no `%` encoding, no empty label, no trailing dot, no `xn--` international name), equal to `proton.me` or ending in `.proton.me`, compared without case. Anything else cannot be saved from the app, and a hand-edited invalid value in the sidecar stops the publish. `config.json` gets only the normalised link the app rebuilds after these checks (scheme and host in lower case), never the raw text.

Settings: `downloads = {web: bool, full: bool, master: "none"|"web"|"full", originals_url?: string}` on the gallery; each profile may carry `downloads = {web, full}` which, when present, replaces the gallery values for that profile. `full` keeps its name and now means "web size plus the originals link" (the app labels it "Show originals link"). Effective permission is then gated by the release seam: if `release.required`, nothing downloads and no originals link shows until `release_allows_download()` says yes. `downloads.external_url` (the older Proton link) follows the full-size rule and the release gate, and is rendered only server-side after both pass; `originals_url` is rendered the same way. Only one of the two is ever shown: `originals_url` when it is present and valid, and `external_url` only when `originals_url` is absent.

Every download appends a line to `logs/downloads.jsonl`: `{ts, profile|null, role, name, size}`.

## 8. Release and consent seam

### Release

The contract fixes the seam as three functions; nothing outside the release module reads `release-state.json` or `release/`:

```php
release_required(array $config): bool
release_status(string $galleryDir, ?string $profileId): array
    // {signed: bool, at: ?string, method: "upload"|"manual"|string, ref: ?string}
release_allows_download(string $galleryDir, array $config, ?string $profileId): bool
```

v1 is a file store, scoped per gallery (`$profileId` accepted and ignored). The app may record a release received outside the gallery by writing `release-state.json` over SSH with `"method":"manual"`. A productised replacement (in-browser signing like consent, or an e-signature service) implements the same three functions.

### Consent

Ticks via `selection.php` into `selection-consent.json`, signing via `consent.php` (record sealed with HMAC-SHA256 over canonical JSON, keyed by the private seal key; fingerprints are SHA-256 of the served files; record, PDF and lock under one lock; locked thereafter per the engine's ADR 0001), confirmation via `consent-confirm.php`. Signed records live in `consents/<id>.json` and `.pdf`, which the app pulls over SSH. Changes: signing requires the profile role, and the sealed record gains `profile` (id).

## 9. Email hooks

All mail goes through the owner's own SMTP (section 10), one mailer, wording in a per-install copy file with `{placeholder}` substitution as `consent-copy.php` does. Missing SMTP never blocks the action; the outcome (`sent`, `not_configured`, `failed`) goes to `logs/email.jsonl`.

| Hook | Trigger | To | Notes |
|---|---|---|---|
| Invitation | The app, when a gallery goes live or a profile is added: `ssh <host> 'php <base>/bin/invite.php <CODE> <profile>'` with `{"pin":..., "link_token":..., "base_url":...}` on stdin (`base_url` without its trailing slash; see "Known open items", Invitations) | the profile's email | Plaintext travels only on stdin, never in argv or a file. |
| Favourites submitted | `favourites.php` submit action, if `email.notify_owner_on_favourites` | owner | Profile name, count, note. |
| Consent signed | `consent.php` | signer, optional BCC owner | PDF attached, confirm link. |
| Release received | `release.php` upload | owner | |

## 10. Per-install configuration

Two places, nothing else:

- `<base>/install.php` (non-secret, web-denied, written by the app on first install): `business_name`, `owner_name`, `owner_email`, `from_email`, `from_name`, `timezone` (default `Europe/Lisbon`), `cookie_path`, `base_url`, `private_dir`, `skin`, brand colours and logo path, copy-file paths.
- `<private_dir>/secrets.php` (mode 600, never deployed, created by hand or by the app over SSH from Keychain): `smtp` `{host, port, encryption, username, password}`, `consent_seal_key`.

The engine never hard-codes a business name, address, person or path; all wording a visitor sees comes from the skin and copy files.

## 11. Versioning

- `contract_version` is an integer, in `config.json`, `manifest.json` and this document's title. This document is version 1.
- Adding an optional field, endpoint or error code that older readers can ignore does not change the version. Removing or renaming anything, changing a meaning, or making an optional field required does, and gets a dated entry below.
- The engine reports what it supports with `php <base>/bin/version.php` → `{"engine":"<semver>","contract":{"min":1,"max":1}}`. The app refuses to publish a gallery to an engine whose range excludes its version. The engine serves a plain "this gallery is being updated" page, never a broken one, for a gallery whose files declare a version it does not support.

Changes: none yet.

## 12. PhotoBomb return path (added 2026-11-08, alpha 22; app-only)

Between LightTable and PhotoBomb on the same Mac, not the display engine.

**Status file.** PhotoBomb rewrites `~/Library/Application Support/PhotoBomb/status/lighttable-status.json` (the one constant is `PhotoBombStatus.defaultURL`) for photos LightTable sent it:

```json
{"version":1,"updatedAt":"<ISO8601>","items":[{"path":"/abs/original/path.jpg","mtime":<integer seconds>,
 "state":"not_seen|refused|already_here|in_prepare|queued|held_for_approval|posted|failed|removed",
 "reason":"<typed code, refused/failed only>","sentAt":"<ISO8601>",
 "channels":[{"name":"bluesky|instagram|reddit|mastodon|<any later name>","state":"queued|held|posted|failed","at":"<ISO8601>",
              "link":"<https link, posted only>","problem":"<typed code, failed only>"}]}]}
```

LightTable only reads it, off the main actor, every 5 s and only while a gallery's Photos section is on screen. A missing or unreadable file, one over 4 MB or not an ordinary file, a `version` other than the integer 1, or malformed JSON means no chips and no error. Items with an unknown state or a path that is not absolute, and channels with an unknown state, are left out; unknown fields are ignored; links are never kept. The first three names are matched exactly as written, nothing trimmed or taken out first, so ` bluesky` or `blue\u200Bsky` is never Bluesky (alpha 27). Any other name (PhotoBomb added `mastodon`; alpha 26) is kept as plain text: control and format characters (Cc and Cf, bidi included) taken out, surrounding spaces trimmed, combining marks cut to 2 in a row (alpha 27, so a "zalgo" name stays inside its chip), cut to 40 characters and shown with its first letter capitalised ("Mastodon"); a name with nothing left is ignored. In a chip the three known names come first in the schema's order, then the others in the order they appear, each label once; the same rules for posted, posted with no link and dry runs apply to every name. An item matches a photo when their real paths (`realpath`) are the same and, when `mtime` is given, the photo's mtime in whole seconds equals it (otherwise the file changed since it was sent and shows nothing). `mtime` 0 means unknown and matches by path alone (alpha 23). Only items whose `path` starts with the gallery's folder (as opened or its real path) are resolved, at most 5000 a reading (alpha 23).

**Dry runs (alpha 23, additive, still version 1).** Channel state `dry_run` (no link; `at` is the dry-run time) and item state `dry_run` (only when every non-failed channel is `dry_run`). A channel counts as publicly posted only when it is `posted` and carries an https `link`; LightTable keeps only whether it had one.

**Chips** (grid tile and loupe): `not_seen`, `already_here` show Sent; `queued` Queued (alpha 23); `in_prepare` In Prepare; `held_for_approval` Held for approval; `dry_run` Dry run, not posted; `posted` is put together from up to three parts joined by " · ": Posted to Bluesky and Reddit (publicly posted channels, each name once), Marked posted, no link (any posted channel without one, or no publicly posted channel at all), Dry run on Instagram (dry-run channels); `failed` Failed and `refused` Refused, with the reason (or, for Failed with none, the first failed channel's problem) as a tooltip, control and format characters taken out and cut to 80 characters; `removed` Removed. Nothing in a chip is clickable and there is no approve, post or retry anywhere.

**Open With LightTable.** The app declares JPEG, PNG, TIFF, HEIC and WebP (`CFBundleDocumentTypes`, role Viewer, `LSHandlerRank` Alternate), so it is offered in Open With and never made the default. A file opened in it whose real path is an ordinary file of those types inside a gallery's folder (the innermost, if galleries nest) opens that gallery's Photos section with the photo selected. Anything else, or anything while a sheet is open, is ignored without a word: nothing is added, copied or changed. Since alpha 23 the main window is brought forward first (out of the Dock, or opened again if it was closed while Settings kept the app running). There is no `.onOpenURL` fallback: the app delegate receives every file open, so a second handler could only show one open twice.

## Known open items (2026-11-06)

Notes, not changes to the format above.

- PINs over 72 bytes are refused (bcrypt reads only the first 72), and the app refuses them before publishing.
- `bin/version.php` also returns `reserved_slugs`, the gallery slugs the engine keeps for itself. The app refuses to publish a gallery whose slug is on it, and falls back to its own copy of the list (engine 1.0.0-alpha.3's) when an engine does not give one.
- A session granted by `master.open` stops being valid once `open` is false. Since alpha 12 the app also bumps `master.credential_rev` whenever the gallery is closed (open switched off, or the Master PIN turned off while open), so every older master session ends, PIN sessions included. A master revision is never reused.
- bcrypt is the PIN format.
- Image names are derived differently from legacy galleries (the app's come from each photo's path, such as `ceremony-img-0001`; legacy ones look like `nova-nights-1`). Republishing a legacy gallery from LightTable would lose its favourites and consent keys, so legacy galleries stay as they are until the harmonising pass.
- Blank release form (alpha 24): the source is a PDF the user chooses per persona (Settings › Persona › Clients and documents › Blank release form). The app keeps a copy in `Personas/<key>/` in Application Support, accepts only a file that starts `%PDF-` and is at most 15 MB, and, for a gallery whose `release.required` is true, uploads it as `<CODE>/release-form.pdf` in the first rsync pass with the images, before the manifest and config. With none chosen, the Publish sheet warns and publishes anyway. A copy already on the server is never deleted when the gallery stops requiring a release (the engine serves it only while one is required), nor when the persona's form is removed. LightTable writes no form wording; the user supplies the PDF. Since alpha 26 the Publish sheet and `publish_dev` both start their job with `PublishJob(environment:releaseForm:)` from `Library.releaseForm(for:)`, and tests check that the form is in the upload when one is chosen and a release is required, that none is when none is chosen, and that only the `img/` and `full/` passes carry `--delete`, so a copy on the server is left when a release stops being required. A persona's form name in `personas.json` is used only when it is a bare file name (no `/`, not `.` or `..`).
- Invitations (alpha 24): the app builds the contract's request (`cd && php -d log_errors=0 <base>/bin/invite.php <CODE> <profile> --dry-run`, with `{"pin", "link_token", "base_url"}` on stdin only, `base_url` without its trailing slash because an install may leave it unset) for a profile with a valid email and a PIN or link, but nothing in the app runs it, and it always carries `--dry-run`. The Publish sheet lists who would be invited and why the others would not.
- Gallery path (alpha 24): no longer hard-coded. During every publish to a server the app reads `<base>/install.php` read-only (`head -c 65536`, exit 44 when absent) over the same SSH login, after the live `config.json`, and takes the path in front of the slug the way the engine's `lt_gallery_url` does: the path of `base_url` when it is a literal https address (invite.php's pattern), else a literal `cookie_path`, else `/proofs/`. Only single- or double-quoted literals count, commented-out lines are skipped, a key set twice is not trusted, and the path must be plain segments (no `.` or `..`). A failed read never stops the publish, except a failed login (ssh status 255, or ssh's own words for a refused or dropped login), which since alpha 29 stops it there with no further ssh or rsync. Since alpha 26 the path is recorded in the sidecar as `publish.url_path` (app-only) only by a LIVE publish, since there is one value per gallery and it is the path of the gallery's live links; a DEV publish uses the DEV install's path for its own finished link only and leaves the recorded one alone (a value written by a DEV publish of alpha 24 or 25 stays until the next LIVE publish replaces it; nothing tells the two apart). The recorded path, or `/proofs/` with none, is used in profile links, the Settings preview and the Publish sheet (the sheet's DEV address included, before a publish); only the path is taken, the host stays the app's own (`site`, or the persona's address). A computed `base_url` is not read, so such an install falls back to `cookie_path`.
- Full-size originals are no longer uploaded (alpha 12, ADR 0006); what is shared on Proton Drive is the user's own choice of files and metadata. The app never sees the Proton Drive share and cannot check that the link works or what it holds.
- Two Proton links exist side by side: the older `download_link` (`downloads.external_url`, not edited in the app) and `originals_url` (`downloads.originals_url`). Settled (alpha 13, with the engine): `originals_url` wins when valid; `external_url` is shown only when `originals_url` is absent (section 7). Whether `external_url` retires altogether is still open.

- App, not engine (alpha 24): **Escape beeped where there was nothing to cancel** (fixed in alpha 25), on Personas (as the app opens and after a persona is chosen), Home, Clients, a client's page, Profiles and a gallery's Settings. The navigation map says Escape stays put there, and it does, but AppKit beeps. Escape becomes `cancelOperation:` (AppKit's keyboard UI table) and no responder takes it: `NSWindow keyDown:` → `_NSPostProcessKeyboardUIKey` → (SwiftUI `NSHostingView.doCommand(by:)` on the SwiftUI screens) → `-[NSWindow doCommandBySelector:]` → `-[NSApplication doCommandBySelector:]` → `NSBeep`. Two fixes were tried and neither stopped it, one guarded run each: `cancelOperation:` answered by NSApplication itself (an extension; it worked when called directly in a unit test, and the real app's NSApplication class does respond to it, yet the beep stayed), and `.onExitCommand {}` at the root of the main window's content. Fixed in alpha 25 by not letting the key get that far: the main window's local key monitor takes a plain Escape when no sheet or alert is open, no text is being edited, the loupe is closed and the photo grid is not on screen (`BackKeyRule.takesQuietEscape`), so `NSWindow keyDown:` never runs for it. One guarded `--check-navigation` in the quick configuration (`LIGHTTABLE_CHECK_QUICK=1`: one window state, 1280 wide, light) with the seven Escape rows pressed again: 0 NSBeep calls, 233 of 233 steps. Alpha 26's guarded run was the full one (all four window states: 1280 and 960 wide, light and dark), with Escape in Home's search field added: 0 NSBeep calls, 9 unhandled keys swallowed, passed at 894 steps (227 edges).
- App, not engine (alpha 26): a `publish.url_path` written by a DEV publish in alpha 24 or 25 stays in the sidecar, and in live links, until the next LIVE publish replaces it; nothing tells it apart from a LIVE one.
