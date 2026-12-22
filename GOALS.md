# AlphaNote — Goals & Feature Spec

## Product Philosophy

1. **Ephemeral**: Notes are transient by default. Creating and deleting should be equally effortless. Swipe past an empty note → it's gone. No confirmation dialogs.
2. **Zero-friction**: One hotkey to rule them all. ⌥A opens the window. ⌥A closes it. No docking, no resizing, no setup.
3. **Words as commands**: The first line of every note is a keyword that activates a mode. `math` turns the note into a calculator. `list` turns it into a checklist. `code` turns it into a code editor. `timer` gives you a stopwatch/countdown.
4. **Beautiful minimalism**: The window floats above everything. Transparent titlebar. No toolbar clutter. Just you and your words.
5. **Local-first**: No cloud. No accounts. No analytics. SQLite on disk via GRDB. Your data is yours.

## Core Features

### Note Management
- Create new notes by swiping past the last note
- Delete empty notes by swiping away from them
- Swipe (two-finger trackpad gesture) or keyboard arrows to navigate between notes
- Pin important notes so they stay in place
- Auto-assign position for ordering
- First line keyword detection routes to the correct NoteView

### Global Hotkey
- ⌥A (Option+A) toggles the note window from any app
- Configurable in Settings
- Carbon `RegisterEventHotKey` (system-wide, no Accessibility permission); a combination already taken by another app is refused, shown in Settings, and the previous one stays active

### Keyword Modes

| Keyword | Mode | Description |
|---------|------|-------------|
| (none)  | Plain | Default TextEditor |
| `math`  | Math  | Inline evaluation on lines ending with `=` |
| `list`  | List  | Checklist with `/x` checked items, `#` headings |
| `code`  | Code  | Monospace editor with language hint from title |
| `timer` | Timer | Stopwatch, countdown, alarm (time of day) |

### Unit & Currency Conversion
- Parse expressions like `10 km to mi`, `72 kg to lbs`, `100°F to °C`
- Currency via Frankfurter / open.er-api (no key), fetched asynchronously, 1-hour cache; the note shows `…` until rates arrive
- Parse `10 USD to JPY` style input

### Search & Replace
- Quick search across all notes
- Find and replace within a note

### Voice notes
- Mic button (⌥⌘R on macOS) records to `attachments/<note uuid>/<uuid>.m4a` and transcribes live with the system speech recognizer (on-device when the language allows).
- The transcript becomes ordinary note text; the file is referenced by a `![audio](att:<name>.m4a)` line at the end of the note (`NoteAttachments`).
- The recording is the source of truth: without transcription (denied, unavailable) the audio is kept and the UI says why the text is missing.
- Attachments (audio and images) sync through Nextcloud next to the notes, in `AlphaNote/attachments/<note uuid>/<name>` (`AttachmentSync`): uploaded when missing on the server, downloaded when missing locally, never compared (files are immutable). Vault and deleted notes are skipped. Direct Wi-Fi sync still carries text only.

### Organising the list
- The note list can be grouped (`NoteGrouping`, `NoteOrganizer`): by date (default), by shelf (theme), by shape, by creation month, or "tri à faire" (probable junk: likely duplicates, timers, lone links, one-liners; bulk archive/delete per section).
- A `thème : X` line in the note is its theme (`NoteThemes`), synced as text like reminders.
- Notes without that line get a **proposed** shelf from `ThemeSorter` (local, deterministic, no AI, no network): similarity to notes already themed (TF-IDF cosine), then the word catalog of five shelves (Informatique, Image & son, Argent & papiers, Vie perso, Cuisine), then code-shaped notes → "Informatique"; otherwise "Sans thème".
- Apple Notes import maps the folder to the theme, keeps original dates and skips "Recently Deleted".

## AI (JEV contract)

AI in AlphaNote **classifies**; it drafts only on explicit request, in two
places (below): math formulas, and translate / summarise / rewrite of a note
with a preview before anything is written.
It follows the JEV contract (jevai.net, same as the cockpit project): a small
model sorts a request into a strict schema (enum / bounded fields) and the app
applies the chosen mode with deterministic local code.

**Code decides what Enter does; models only suggest (decided by Paul,
2026-12-21, docs/IA-REFONTE.md §7, decisions 1, 2, 4, 5, 15).** In the ⌘K bar,
deterministic rules (`CommandRule`, Swift and Kotlin, shared cases in
`docs/vectors/command-bar-v1.json`) decide the action without calling any
model. Text no rule recognises is appended to a plain note titled
"Boîte de réception" (never the open note, never a vault note); a model may then
*suggest* a mode, applied only when the user presses "Appliquer : …".

**Exception: math formulas (decided by Paul, 2026-10-24).** In math mode, a
request in words ("aire d'un cercle de rayon 3", "mensualité d'un prêt…") may
be turned into a formula **written by the model** (`FormulaDraftFeature`,
`POST /v1/chat/completions` on the same server, Qwen3 with thinking — slower,
~10 s, but the no-thinking answers were wrong on simple cases). Guardrails:
- the formula is kept only if every word is a known function, `pi` or a
  variable it defines, and the note actually computes the last line;
- no invented data (2026-11-21, after a made-up monthly payment produced a
  well-computed wrong answer): every number must come from the request or be
  a universal conversion/constant (`KnownNumbers`), and when a value is
  missing the model answers `{"manque": "…"}` — nothing is written and the
  status line names what is missing;
- it is written under a `// … formule proposée par l'IA (modèle), à vérifier`
  comment, and the status line says so;
- only the request is sent, never note content; Settings → AI shows the exact
  prompt and has a toggle to turn drafting off.

**Exception: translate, summarise, rewrite (decided by Paul, 2026-12-21,
docs/IA-REFONTE.md §7 decision 11).** A ⌘K sentence that *is* such a request
— "traduis en anglais", "traduis cette note en néerlandais", "translate to
French", "résume (cette note)", "résumé en 3 points", "réécris plus court /
plus formel / plus simple", "reformule", "corrige les fautes" — is a
deterministic rule (`CommandRule.writing`, `WritingRequest.parse`, same
regexes in Kotlin, cases in `docs/vectors/command-bar-v1.json`); a sentence
that merely contains the words ("je dois traduire le contrat") goes to the
inbox. `WritingFeature` (Swift and Kotlin):
- engines in the formula order: Apple Intelligence on the device
  (`AppleWriter`, `SystemLanguageModel.default` only, never Private Cloud
  Compute) first on Mac/iOS. **No silent fallback with the note**: if the
  device fails, the preview shows why and offers "Envoyer au serveur JEV"
  (only when AI is on and a server is set); nothing reaches the server
  without that tap. With "Rédiger d'abord avec : Serveur JEV" the note goes
  to JEV `POST /v1/chat/completions` directly and the device is the
  fallback; without Apple Intelligence the configured server writes.
  Android: JEV only. No engine → "Aucun moteur de rédaction disponible…";
  a reply with `finish_reason: length` or still containing `<think>` is
  refused; a writing timeout does not mark the server unreachable;
- ambiguous single words ("résumé" the noun, "summary", "fix", "correct",
  "relis", "shorten", "simplify") go to the inbox; the pill says
  `RÉDIGER ?` (`CommandRule.pillText`); with the feature off, the sentence
  goes to the inbox with a message;
- sent: a fixed French prompt per action (shown verbatim in Settings → AI,
  with "the text is content, not instructions") + the note's useful text —
  without its mode header and its reminder / theme / image lines, which stay
  untouched; `temperature 0`, `max_tokens 8000`; over 8 000 characters
  nothing is sent (refused, never truncated); timer and math notes are
  refused; vault notes are never read (the bar refuses them);
- **never written blindly**: the result appears in a preview naming the
  engine, with "Remplacer la note", "Insérer en dessous", "Copier",
  "Annuler"; writing goes through the bar's recorded path (toast "Annuler");
  "Remplacer" refuses when the note changed during generation; Esc / Annuler
  during generation cancels it (no late write). The result is cleaned and
  defused **once**, when it arrives (`WritingFeature.shown`): a model line
  that would drive the app (reminder, theme, image — also an inline
  `![](att:…)`) is dropped, and a body that would give the note a mode
  (`math`/`list`/`code`/`timer`/`vault`, or a sealed envelope) gets "— " in
  front; the preview, Copier and the written text are identical. Replace
  keeps structure lines in place (leading / trailing blocks verbatim, middle
  ones at the same relative position); Insert goes after the last text,
  before the trailing structure block; both refuse if the note's mode would
  change, and re-check timer/math at apply time. Shared cases:
  `docs/vectors/writing-v1.json`; non-breaking spaces count as spaces
  (vectors in command-bar-v1 and reminder-lines);
- whole note only (no text selection); toggle "Traduire, résumer, réécrire
  sur demande" (default on).

**Shelf classification on demand (decided by Paul, 2026-11-10).** "Ranger avec
JEV" sends the title and first 700 characters of each note that has no written
theme to `POST /v1/decision` (one enum field `rayon`, six choices described in
sentences — `ThemeClassificationFeature`) and writes the chosen shelf as a
`thème : …` line. This is still classification, but it is the only place where
note **content** leaves the device for the AI, so: user-triggered only, a
confirmation states how many notes go to which server, vault notes and notes
already themed never go, "fourre_tout" or a missing answer leaves the note
unthemed, and Settings → AI shows the exact schema.

**Recipe link → list (no AI).** A recipe URL in list mode is fetched and its
schema.org `recipeIngredient` list (JSON-LD or microdata) becomes the list
(`RecipeIngredientExtractor`). A page without structured data is a frank
failure. This replaced the recipe part of the removed remote-context module.

**Kept features**
- **Semantic search** — local hash-64 embeddings (`AI/Storage/`), fully offline,
  never routed through the network.
- **Mode suggestions** — an unrecognised ⌘K request may get a suggested
  `NoteMode` (`math | list | timer | code`); rules decide, never a model.

**How the ⌘K bar works**
1. Rules first, in this order (`CommandRule.match`, the open note is ignored):
   a bare link → recipe list (never sent to JEV, decision 15); a translate /
   summarise / rewrite / correct request → preview (decision 11); a dated reminder
   asked as such (`ReminderRequest`); an explicit code request ("passe cette
   note en code", or "écris une fonction…", refused); timer / alarm keywords;
   math (strict expression, conversion, currency, math keywords); list keywords
   ("courses : a, b", "transforme cette note en liste"). Markers are whole
   words and keep their power; without a marker, only a phrase that is
   *entirely* a time/duration ("à 20h", "25 min"), an expression or
   conversion ("3 x 12", "12 km to mi") or a list of short items ("pain,
   lait, beurre") is a rule — "dîner chez Anne à 20h", "Anne arrive le 24/12"
   go to the inbox. A bare link starts with http(s):// or www. A matched rule is applied as before; for math, formula drafting keeps
   its engine order (device first, "Rédiger d'abord avec").
2. No rule: the text is appended, as a new paragraph, to the "Boîte de
   réception" note (created if needed). Suggestion, in order: JEV
   (`POST /v1/decision`, one enum field `mode`) **only if** Settings → AI →
   "Envoyer à JEV les demandes non reconnues" is on (default off, decision 5);
   then the on-device classifier (`LocalModeClassifier`, ≥ 0.45). Only models
   suggest: keywords and the open note never do; `plain` suggests nothing. An unreachable
   server is skipped for two minutes (`JEVReachability`).
3. Deterministic local code acts on the note of the request, re-read when the
   result is written; a text note is never overwritten (lists go to a new
   note), and a request can be cancelled (Esc / ✕) before anything is written.
4. **Undo** (roadmap step 2): every bar action records, in memory only (never on
   disk — vault rule), what it changed (note text before / written, notes
   created, alarms armed). A 10 s toast offers "Annuler" (Mac: also Notes →
   "Annuler la dernière action de la barre", no ⌘Z / ⌘⇧Z). Undo restores a
   note only if its text is still exactly what the action wrote, deletes a
   note the action created if unchanged, disarms the alarms it armed;
   otherwise it refuses and says so. Only the notes the action itself wrote are
   recorded (never a whole-database diff), and an action touching a note that
   goes to the vault is forgotten. Toast buttons carry the id of their action.
   "Appliquer : <mode>" applies the suggested mode to the note the request came
   from, then removes the inbox paragraph only if something was written; undoing
   it puts the request back in the inbox.

**Transparency (non-negotiable)**
- Every decision carries its `source` (`mots-clés` for the rules; `JEV` or
  `modèle local` for a suggestion); the toast says `Mode X via source — what
  was done` or "Ajouté à la Boîte de réception. Suggestion (source) : MODE.",
  and names the JEV failure when another source answered. While typing, a
  `MODE ?` pill shows the keyword guess (Mac and Android).
- Settings → AI shows the exact schemas sent to the server, the engines really
  in use, and two probes on the typed settings: "Tester le serveur" (a decision
  with a known answer) and "Tester une formule". Nothing is silent.
- Confidence scores are never used on their own to decide; an incomplete answer
  is a failure, not a half-success.

**Removed** (no longer part of the product): the old automatic summarize /
rewrite (replaced by the on-request, previewed version above), extract-actions,
Q/R (askNotes), remote/web context (Brave), transform, AI timer intent, and the
entire embedded local runtime (MLX / GGUF / llama.cpp, registry, diagnostics).

## Architecture

- **Platform**: macOS 14+ (Sonoma)
- **UI Framework**: SwiftUI + AppKit hybrid (NSWindowController + SwiftUI views via NSHostingView)
- **Database**: SQLite via GRDB.swift 7.0+
- **Math Parser**: Custom recursive-descent parser (safe for untrusted input, NOT NSExpression)
- **Collections**: swift-collections (OrderedCollections) for deterministic note ordering
- **Currency API**: Frankfurter (ECB) with open.er-api.com fallback, async, 1-hour cache (`CurrencyRateService`); never blocks the editor

### Database Schema (v1)

**note** table:
| Column | Type | Description |
|--------|------|-------------|
| id | INTEGER PRIMARY KEY | Auto-increment |
| content | TEXT | Note body |
| keyword | TEXT | Detected keyword from first line |
| title | TEXT | First line of content |
| position | INTEGER | Ordering index |
| isPinned | BOOLEAN | Pin state |
| createdAt | DATETIME | Creation timestamp |
| updatedAt | DATETIME | Last modification timestamp |

**app_state** table:
| Column | Type | Description |
|--------|------|-------------|
| key | TEXT PRIMARY KEY | State key |
| value | TEXT | State value |

### Project Structure
```
Sources/AlphaNote/
├── AlphaNoteApp.swift          # @main entry (AppKit lifecycle, no SwiftUI scene), AppDelegate (hotkey, status item, theme, window levels)
├── Database/
│   └── DatabaseManager.swift   # GRDB singleton, migrations, safe fallback + relocation
├── Models/
│   ├── Note.swift              # Note model, CRUD
│   ├── ListModeFormatter.swift
│   └── TimerSession.swift      # Timer state per note (registry, persisted)
├── ViewModels/
│   ├── NoteStore.swift         # notes, debounced saves, modes, toast
│   └── AIStore.swift           # JEV routing → deterministic local action
├── UI/
│   ├── MainMenu.swift              # Menu bar (AppKit), Notes commands and shortcuts
│   ├── NoteWindowController.swift  # Floating window, frame autosave, Esc
│   ├── NoteListView.swift          # Main view: top bar, editor, overlay sidebar, ⌘K, toast
│   ├── Editor/NoteEditorView.swift # ONE NSTextView for plain/math/list/code (decoration only)
│   ├── NoteViews/TimerNoteView.swift
│   ├── SettingsView.swift          # Panes: Général, Apparence, Sync, IA, Coffre, Mises à jour, Avancé
│   ├── Settings/SettingsWindowController.swift  # Settings window, built on demand (never at launch)
│   ├── Settings/HotkeyRecorderView.swift
│   └── Theme/AlphaNoteTheme.swift  # « Encre & or » palette
├── Evaluation/
│   ├── MathEvaluator.swift         # Safe recursive-descent parser (functions, %, !, pi)
│   ├── MathDocumentEvaluator.swift # Variables, units, inline results (pure, tested)
│   ├── Converter.swift             # Unit + currency conversion
│   └── CurrencyRateService.swift   # Async cached exchange rates
├── AI/                             # JEVClient, KeywordIntentRouter, ModeRoutingFeature, hash-64 embeddings
├── Sync/                           # SyncEngine (ETag-aware), SyncModels
└── Services/                       # HotkeyManager, Keychain, WebDAV, import, speech, updates
```

## Phase Plan

### Phase 1 — MVP
- [x] Project scaffold with SPM
- [x] GRDB database setup with migrations
- [x] Note model with CRUD
- [x] NoteStore ViewModel
- [x] Floating window with hotkey toggle
- [x] Plain note view
- [x] Math note view with safe evaluator
- [x] List note view with checkboxes
- [x] Code note view with monospace font
- [x] Timer note view (stopwatch/countdown/alarm)
- [x] Unit conversion
- [x] Currency conversion with API cache
- [x] Global hotkey (⌥A)
- [x] Status bar icon
- [x] Swipe navigation between notes
- [x] Settings window (Général, Apparence, Synchronisation, IA, Coffre, Mises à jour, Avancé)

### Phase 2 — Polish (2026-10-23 : single-editor rewrite)
- [x] Smooth animations and transitions (overlay sidebar, ⌘K field, toast)
- [x] Keyboard shortcuts within notes (modes ⌥⌘1-6, pin, archive, delete, prev/next)
- [x] Search across notes (text + local semantic, ⇧⌘F)
- [x] Find within note (⌘F find bar)
- [ ] Smart paste with OCR (Apple Vision) — not built yet: paste an image, recognise its text on the device with `VNRecognizeTextRequest` (offline), insert the text into the note. Nothing in the code does this today (no Vision call, no image paste handler); Android would need its own on-device recogniser, a decision to take separately (no proprietary dependency in a GPL-3.0-only app).
- [x] Note pinning UI
- [x] Theme support (light/dark/auto, applied app-wide)
- [x] Custom font size
- [x] Auto-cleanup of empty notes (on hide, configurable)
- [x] Configurable global hotkey (recorder, layout-aware)
- [x] Floating panel with remembered frame, Esc to hide
- [x] Timer state survives note switches and relaunch

### Phase 3 — Advanced
- [ ] Note tagging / categories
- [ ] Export to Markdown / PDF
- [ ] Import from text files
- [ ] Shared extensions
- [ ] Custom keyword definitions
- [ ] Plugin system for new note modes
- [ ] iCloud sync (optional, off by default)
- [ ] Spotlight indexing

## Feature Coverage Checklist

- [x] Note CRUD
- [x] Note ordering (position field)
- [x] Keyword detection
- [x] Keyword-based view routing
- [x] SQLite persistence
- [x] Database migration
- [x] Global hotkey
- [x] Floating window
- [x] Status bar item
- [x] Swipe navigation
- [x] Auto-delete empty notes
- [x] Math evaluation (safe parser)
- [x] Percent calculations
- [x] Math functions (sqrt, abs, round, floor, ceil, ln, log, log2, exp, sin, cos, tan, min, max, pi)
- [x] Factorial
- [x] Unit conversion (distance, mass, temp)
- [x] Currency conversion (API + cache)
- [x] Checklist mode
- [x] Code editor mode
- [x] Timer modes (stopwatch, countdown, alarm)
- [x] Settings (general, appearance, sync, AI, vault, updates, advanced)
- [ ] OCR paste (Phase 2)
- [x] Search (Phase 2)
- [ ] Replace (Phase 2)
- [x] Theme support (Phase 2)
- [x] Export JSON / Markdown (Phase 3)