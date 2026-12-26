# The Homeword Mac app (prototype)

<img src="Icon/icon.svg" width="96" align="right" alt="Homeword icon">

Homeword is a menu bar app that suggests your next words and proofreads selected text in every app. It uses only Apple's
on-device model through the local engine, so your words never leave home (the Mac).

- **Next-word suggestions**: while you type, a small pop-up below (or next to) the text cursor shows the next words, with
  configurable text size (Small, Normal, Large) and a smooth fade. **Tab** inserts the next word (the highlighted one; configurable
  to Tab, →, or ⌥Tab), **→** inserts the whole suggestion (configurable to →, ⇧Tab, or Off), **Esc** dismisses, typing the
  suggestion's next letters keeps it, anything else asks again. Same interaction as `pred try` and the agent integrations, plus an
  in-memory LRU cache for exact text and delayed continuation prefetching (on the same stream, so keystrokes cancel it for free).
- **Writing styles**: the prompt follows where you type: Chat in Messages or Slack, Email in Mail or Gmail, Work documents in Pages,
  Word or Google Docs, Academic in Overleaf, Code in Xcode or VS Code, General elsewhere. Adjustable per app and per website; Off
  turns suggestions off for an app or site, and the menu bar lets you override the active app's style on the fly.
- **Proofreading & writing actions**: select text and press **⌃⌥P** to fix typos, spelling, grammar and punctuation, **⌃⌥R** to
  rewrite it more clearly, or **⌃⌥Space** for the Quick Writing Actions floating palette (**Proofread**, **Rewrite**, **Shorter**,
  **Formal**, **Friendly**; shortcuts configurable). A panel next to the selection streams progress paragraph by paragraph, lets you
  switch modes in-panel (with a per-session cache), click any change in the diff to revert or re-apply it, or switch to an editable
  Result view (**⌘Return** replaces from the editor; **Return** replaces from the diff view, **⌘C** copies, **Esc** cancels). The
  app being edited keeps its undo. A warning appears when a paragraph came back much shorter than it was (the model dropped
  something): check before replacing. Long texts take about 1 s per paragraph.
- **Prompts you can tune**: every prompt (one per writing style, plus Proofread, Rewrite, Shorter, Formal, Friendly) is editable,
  instructions and examples, with token counts, a live "Try this prompt" playground, a benchmark on built-in test cases (viewable)
  and your own compared with the default, and the last 20 saved versions.
- **Languages**: suggestions come in the language you are typing, out of the ones you write in (any of the 16 languages of
  Apple's on-device model; by default your system's language). The interface is in those languages too.
- **Statistics** for improving it: timeframe filters (Today, 7 days, 30 days, All time), acceptance-rate bars, direct vs typed-keys
  breakdown, latency, keystrokes saved, per writing style and app, and proofreading outcomes. Counts and timings only, never text.
- **Welcome Guide & Diagnostics**: a first-run Welcome Guide walks through Accessibility and macOS inline predictions with an
  interactive live typing and proofreading sandbox; an in-app Diagnostics window shows permissions, engine health and per-app field
  read outcomes.

The app is UI only, with no prediction or proofreading logic. It calls the engine: ghostd, the policies' HTTP server on
`127.0.0.1:47321` (`/predict`, `/warm`, `/proofread`, `/proofread/stream`, `/prompts`, `/prompts/test`, `/tokens`, `/bench`,
`/history`, `/suite`, `/cases`, `/settings`, `/health`), which uses predictd ([docs/ARCHITECTURE.md](../docs/ARCHITECTURE.md)). It
starts ghostd when no ghostd answers: the one inside the app in a release build, the repo's in a development build.

```mermaid
%%{init: {"flowchart": {"wrappingWidth": 480}}}%%
flowchart LR
    subgraph app["Homeword.app"]
        tap["key tap<br/>sees keys, consumes accept keys, Esc, shortcuts"]
        ax["Accessibility<br/>text before the caret, caret rect,<br/>selection, page host in browsers"]
        sty["writing style<br/>per app, per website"]
        pop["suggestion pop-up<br/>LRU cache, prefetch"]
        proof["proofread panel<br/>and actions palette"]
        set["Settings, Welcome Guide,<br/>Diagnostics"]
        met["metrics.jsonl"]
    end
    srv["ghostd :47321<br/>the policies over HTTP"]
    d["predictd<br/>on-device model, OpenAI API :47320"]
    tap --> ax
    ax --> sty
    sty -->|"text, style"| srv
    srv --> pop
    ax -->|"selection"| srv
    srv --> proof
    set -->|"prompts, test, benchmarks, stop"| srv
    app -.->|"starts it if no ghostd answers"| srv
    pop --> met
    proof --> met
    srv -->|"starts it if needed"| d
```

## Build and run

```sh
./build.sh                                # the engine: ./predictd and ./ghostd
app/build.sh                              # swiftc -> app/build/Homeword.app (ad-hoc signed)
open app/build/Homeword.app
app/release.sh                            # a self-contained app in dist/Homeword-<version>.dmg, for GitHub releases
```

Needs macOS 27+ and the Xcode command line tools, the same as predictd. The app starts the engine itself (the `ghostd` of the repo
it was built in, or the one inside the app in a release build) when it is not running, unless you stopped it in Settings → Engine.
Turn on **Launch at Login** in Settings → General to start Homeword automatically when you log in.

**Releases.** `app/release.sh` (from a committed tree) builds the engine and the app, copies the engine into the app
(`Contents/Resources/engine`: ghostd, predictd, predictd.json and the prompt and benchmark JSON files, in the repo's layout), signs
it ad-hoc with the same bundle-ID requirement, checks that the bundled engine finds its data, and writes
`dist/Homeword-<version>.dmg` (the app and an Applications link) with its SHA-256; it prints the `gh release create` command
instead of running it. The version is `VERSION`, the build number the commit count. Without an Apple Developer ID the app is not
notarized: users allow the first launch with Open Anyway (README "Install"). macOS still blocks quarantined helpers inside an
allowed app, so on launch the app removes the quarantine mark from its own engine files; run from the disk image or Downloads
(App Translocation), it asks to be moved to Applications first.

**Permissions.** The app asks for **Accessibility** (System Settings → Privacy & Security → Accessibility). It needs it to read the
focused text field and the caret position, to see key presses, and to insert accepted words. It starts working within 2 s of being
allowed. Password fields are never read.

**Rebuilding.** `build.sh` signs ad-hoc with a designated requirement on the bundle ID (`dev.homeword.app`) instead of the binary's
hash, so the permission survives rebuilds. With a code-signing certificate: `SIGN_IDENTITY="Apple Development: …" app/build.sh`
(`security find-identity -p codesigning` lists yours). If the menu still says "not allowed" after you allowed it, the entry belongs
to an older signature: remove it (–), or `tccutil reset Accessibility dev.homeword.app`, then relaunch the app and allow it again.
`~/Library/Application Support/Homeword/status.json` shows what the app currently has (Accessibility, the keyboard tap, Input
Monitoring, event posting). If Accessibility is allowed but the menu says "Keyboard: blocked", also allow the app in Privacy &
Security → Input Monitoring.

**No suggestions in one app.** Open **Diagnostics…** from the menu bar (or Settings → Engine) to inspect permissions, engine
health, and per-app field read outcomes in one place. The underlying file `~/Library/Application Support/Homeword/fields.json`
records, per app, the outcome of the last read of the field being typed in (`ok`, `not a text field`, `no caret`, `selection`,
`unreadable`, ...) and the shape of the focused element: its role, subrole and the names of its Accessibility attributes. Names
only, never text. Type in the app, then compare its entry with one that works.

**macOS inline predictions.** macOS shows its own inline predictive text in many apps. With both on you see two suggestions, and Tab
may go to either. Turn off System Settings → Keyboard → Text Input → "Show inline predictive text", or Homeword's suggestions.
While it is on (`NSAutomaticInlinePredictionEnabled` in the global preferences, on unless turned off), Homeword says so once at
launch, and in the menu and Settings → General, each with a button that opens Keyboard settings; it never changes the setting
itself.

## Where it works

Suggestions need a text field that exposes its text and caret through Accessibility: native apps (TextEdit, Mail, Notes, Messages,
Pages, Xcode), and Safari. WebKit editors that expose no character ranges (Mail's message body, an editable `AXWebArea`) are read
through WebKit's text markers instead. In Chrome-based browsers and Electron apps (Slack, VS Code) the app turns on their
accessibility tree (the "Chrome-based browsers" setting), which makes some of them slower. Where the caret position is unknown the
pop-up sits at the field's bottom left. Suggestions appear only at the end of a line, as in the other integrations.

Proofreading uses the Accessibility selection (or its text markers in WebKit editors), or copies the selection (⌘C, the pasteboard
is restored) where that is not exposed. Replace pastes the result, so it works wherever paste does.

Terminals and password managers are Off by default: shells have their own completion and Tab.

## Menu bar and Settings

The menu bar lets you toggle suggestions, **Pause Suggestions** for 15 minutes or 1 hour (and **Resume** while paused), switch the
active app's writing style directly from an **Active app** submenu, trigger **Proofread Selection**, **Rewrite Selection** or
**Writing Actions…**, and open **Statistics…**, **Settings…**, **Diagnostics…** or **Welcome Guide…**.

Menu → Settings… (⌘,) opens a resizable window with five tabs.

**General.** Launch at Login (`SMAppService.mainApp`); Suggest while typing (with an optional global Toggle Suggestions shortcut);
accept-word key (`Tab`, `→`, or `⌥Tab`) and accept-all key (`→`, `⇧Tab`, or `Off`); pop-up position (below or next to the cursor)
and text size (`Small`, `Normal`, `Large`); words to suggest (1-10, 5 by default: an engine setting, so `pred` and the agent
integrations follow it; it fills `{words}` in the prompts; a line below shows the latency effect against 5 words, about 16 ms per
output token); start after N characters (3); a space after a word taken with Tab (on); suggest in apps whose text can't be read,
from the keys typed since the last click (on); Chrome-based browsers and Electron apps (on). Languages: Homeword's language (the
system's, or one of the 17 it is translated into; it applies after a restart, which a button next to it does); the languages you
write in, chosen in a list of the model's languages (an engine setting, `languages`: the engine detects which of them you are
typing, among those only, which keeps it from mixing up close languages such as Danish and Norwegian; by default the system's
language, or English). Proofreading and writing actions (on), with a shortcut recorder for Proofread (⌃⌥P), Rewrite (⌃⌥R) and
Writing Actions (⌃⌥Space): click, press a combination with ⌘, ⌃ or ⌥ (Esc cancels, Delete removes the shortcut). A warning shows
when two shortcuts match or the combination is a plain ⌘ shortcut that apps use.

**Apps.** An **Apps | Websites** switcher. **Apps** lists every app with a built-in style that is installed, plus apps you added
(+: a running app, or Choose…): Automatic (the built-in style, shown in brackets), a style, or Off (− removes your setting).
**Websites** lets you add per-domain writing style rules (`hostStyles`) that override the built-in web app table in browsers
(Gmail → Email, Slack → Chat, Google Docs and Notion → Work documents, Overleaf → Academic, GitHub → Code); the host is used in
memory only. Built-in tables: `Sources/Styles.swift`.

**Prompts.** A list of the prompts: Suggestions (General, Chat, Email, Work documents, Academic, Code) and Proofreading (Proofread,
Rewrite, Shorter, Formal, Friendly); a dot marks your version. Each prompt is organized into three sub-tabs:

- **Editor**: instructions, and the examples in a two-box editor: typed text on the left, its continuation on the right, paired by
  line number (line 3 left goes with line 3 right). Both boxes have the same height, scroll together and show line numbers; the line
  being edited is highlighted and underlined in both. Spaces at the start or end of a line are shaded, because they matter. Up to 12
  examples; the model imitates them more than the instructions. In suggestion prompts `{words}` becomes the number of words to
  suggest, and a continuation starts with the rest of an unfinished word (no space), or a space after a whole word. Below the
  editor: examples count, characters, tokens of the instructions and of the whole prompt as sent, and its cost (~0.55 ms per token
  on every request); Save (⌘S), Revert and Reset to Default; and a live **Try this prompt** playground (`POST /prompts/test`) to
  test your draft on a sample input without saving or disturbing the active prompt.
- **Benchmark & Cases**: **Your test cases** in the same two-box editor (typed text | what comes next; for proofreading, text |
  expected output), saved per prompt as you type, outside the repo; plus the **Benchmark** on the built-in test cases (200 texts
  from `bench/cases.json` and `bench/styles.json`, at least 25 per category: Chat, Email, Work documents, Academic, Code, General,
  Terminal, plus 10 texts per language you write in besides English from `bench/languages.json`). View… opens them read-only, per
  category. A case that shares text with one of the prompt's examples is left out (a note says how many, and the viewer marks its
  line): it would test recall, not prediction. Run Full Benchmark runs the draft (or the saved prompt) on all of them plus your
  cases; Run Your Cases runs only yours; Run Default runs the shipped prompt for comparison. A progress bar counts the cases (a
  full run takes about a minute; suggestions pause meanwhile). It runs with your settings, so words to suggest changes the numbers.
  The results table has a row per category, All categories, and Your cases as its own row: cases, next word right, words right
  (mean matching leading words), word completions right, shown and latency p50, with the difference to the default prompt in green
  or red. Proofreading: fully corrected and word match on 12 sentences with known mistakes; rewriting and tone modes: length and
  latency only.
- **History**: the last 20 saved versions per prompt, with their benchmark results. Load puts one back in the editor.
- An ⓘ next to each section and column name explains it when the pointer rests on it (also on the Statistics tab).

Every suggestion type has its own examples, chosen on separate tuning cases and checked on the benchmark (bench/RESULTS.md):
Email, Work documents and Academic have their own instructions and six examples; Chat has General's instructions with a line about
chat and six chat examples; Code keeps General's instructions, four of its mixed examples and two code examples, because six
code-only examples lost to the mixed ones.
Prompts and history are kept by the engine in `~/.config/homeword/` (`prompts.json`, `prompt-history.json`), outside the
repo, so `pred try` and the agent integrations use them too; your test cases are in `test-cases.json` there. Results from an
older version of the built-in cases are not shown (they are not comparable).

**Statistics.** Timeframe picker (`Today`, `7 days`, `30 days`, `All time`), suggestions shown and accepted with acceptance-rate
bars, words, keystrokes saved, key → pop-up latency, direct vs typed-keys source breakdown, by writing style and by app, and
proofreading outcomes. Reveal the file, Reset, Refresh.

**Engine.** A colored dot: green running, yellow starting or stopping, red stopped, along with the active on-device model variant.
Start, Stop and Restart. After Stop, suggestions and proofreading pause and the app does not restart the engine until Start. The
engine's port (47321) and the OpenAI-compatible API's (47320) can be changed: Apply and Restart saves them to
`~/.config/homeword/config.json` (`serverPort`) and `predictd.json` (`httpPort`), which `pred` reads too (the pi and Claude Code
integrations have their own port setting). The API section shows the base URL, model and key, a **Copy Snippet** menu (`curl` or
Python SDK), and its own status dot. Permissions shows the Accessibility state, with a **Diagnostics…** button.

## Metrics

One JSON object per line in `~/Library/Application Support/Homeword/metrics.jsonl`. **No text is ever recorded**: only counts,
lengths, timings, outcomes, the writing style and the app's bundle ID. `bench/app_metrics.py` summarises it (`--json`, `--since
2026-11-01`). It stays on the machine: don't commit it.

| `kind` | When | Fields |
|---|---|---|
| `suggestion` | a shown suggestion ends (used up, replaced by a new one, dismissed) | `style`, `latency_ms` (key → pop-up), `model_ms`, `words`, `chars`, `accepted_words` (Tab presses), `accepted_chars`, `typed_along` (characters typed that matched it), `outcome` |
| `request` | a request shows nothing | `style`, `outcome` (`empty`, `suppressed: invalid_word`, `error: …`), `latency_ms` |
| `keys` | every minute | `n`: characters typed and deleted in readable text fields, per app |
| `proofread` | the panel closes | `mode`, `outcome` (`replaced`, `copied`, `cancelled`, `failed`), `latency_ms`, `chars_in`, `chars_out`, `edits` |

`outcome` of a suggestion: `accepted_all`, `accepted_part`, `typed_along` (typed along at least 2 characters without Tab), else how
it ended: `ignored` (typed something else), `dismissed` (Esc, click, app switch), `replaced`. Keystrokes saved = `accepted_chars` −
Tab presses.

## Source

| File | What |
|---|---|
| `Sources/App.swift` | entry, menu bar item and menu (active app style override, pause/resume), shortcuts, permissions, the Settings window |
| `Sources/SettingsView.swift` | the Settings tabs: General (Launch at Login, accept keys, pop-up size), Apps & Websites, Statistics (timeframes, bars), Engine (model variant, API snippets) |
| `Sources/PromptsView.swift` | the Prompts tab: Editor (with live test playground), Benchmark & Cases, and History sub-tabs |
| `Sources/PairedLinesEditor.swift` | the two-box, line-paired editor (examples and test cases) |
| `Sources/Styles.swift` | writing styles: built-in tables by bundle ID and web host, user app and website (`hostStyles`) choices |
| `Sources/Hotkeys.swift` | shortcuts: matching, display, the recorder |
| `Sources/Predictor.swift` | the suggestion loop: read the field, pick the style, LRU cache & continuation prefetch, ask, check unchanged, show, follow, accept, snooze |
| `Sources/SuggestionPanel.swift` | the pop-up: a borderless panel that never takes focus, configurable text size and fade |
| `Sources/Proofreader.swift` | selection → `/proofread/stream` → streaming diff panel (mode switcher, clickable per-change toggles, editable Result) → paste |
| `Sources/ActionsPalette.swift` | Quick Writing Actions floating palette (`⌃⌥Space`) for picking any proofreading or tone mode |
| `Sources/OnboardingView.swift` | first-run Welcome Guide with interactive live typing and proofreading sandbox |
| `Sources/DiagnosticsView.swift` | in-app Diagnostics & Troubleshooting window (permissions, engine health, per-app field reads) |
| `Sources/AX.swift` | Accessibility: focused field, text before the caret, caret rect, selection, a browser page's host |
| `Sources/Input.swift` | the key tap, synthetic typing (tagged so the tap ignores it), pasteboard save and restore |
| `Sources/Services.swift` | preferences and migration, the engine client: requests, health, model variant, start/stop, ports |
| `Sources/Metrics.swift` | the metrics file, timeframe filtering and the summary |
| `Sources/Localization.swift` | `L()`: every text in the interface language; Homeword's language setting |
| `Localization/` | the translations (`<language>.lproj`: `Localizable.strings`, plural forms in `Localizable.stringsdict`) and `strings.py`, which checks them |

Design notes for this version: [DESIGN.md](DESIGN.md).

## Icon

`Icon/icon.svg` (the app icon: a house holding a line of text, the cursor and the suggested words) and `Icon/menubar.svg` (the menu
bar version, black on transparent: macOS tints it as a template image). `build.sh` renders them with AppKit (`Icon/svg2png.swift`)
into `AppIcon.icns` (16 to 1024 px, via `iconutil`) and `MenuBarIcon.png` / `@2x`. Edit the SVGs and rebuild.

## Developing

`app/build.sh` compiles with the command line tools' `swiftc`. On macOS 27 SDKs SwiftUI's `@State` is a macro whose plugin
ships only with Xcode, so the views keep their state in `ObservableObject`s (`@StateObject`, `@ObservedObject`, `@AppStorage`
compile without it). Launch arguments for checking the UI without a target app:

```sh
open app/build/Homeword.app --args -show prompts                # general, apps, prompts, stats, engine
open app/build/Homeword.app --args -show prompts -promptsSelect predict-chat -promptsAnchor bench   # a prompt's benchmark
open app/build/Homeword.app --args -show prompts -promptsSuite 1      # the built-in test cases viewer
open app/build/Homeword.app --args -show prompts -infoTip "How often"  # opens the ⓘ whose text starts with this
open app/build/Homeword.app --args -show prompts -pairedHighlight 2    # line 3 of the paired editors shown as current
open app/build/Homeword.app --args -show general -languagesSheet 1    # the list of languages you write in
open app/build/Homeword.app --args -show general -inlinePrediction 1  # as if macOS inline predictive text were on
open app/build/Homeword.app --args -demoProofread file.txt [-demoMode rewrite]   # the panel on a file's text (fix|rewrite|concise|formal|friendly); Replace is off
open app/build/Homeword.app --args -showOnboarding 1                  # opens the first-run Welcome Guide
open app/build/Homeword.app --args -showDiagnostics 1                 # opens the Diagnostics window
open app/build/Homeword.app --args -demoPalette 1                     # opens the Writing Actions palette in demo mode
```

## Interface languages

Every text the user reads goes through `L("English text", args...)` (`Sources/Localization.swift`): the English text is the key, a
format with `%d`/`%@` when it takes values (never `\(…)` inside it), split with `+` over lines if long. A phrase with a count also
gets plural forms in `Localization/en.lproj/Localizable.stringsdict`. Texts the engine sends (prompt titles, category names) are
named by their id in the app. `build.sh` copies `Localization/*.lproj` into the app. After adding or changing a text, translate it
in every language (`python3 -I app/Localization/strings.py --export` lists them all) and run `python3 -I
app/Localization/strings.py`: it reports missing texts, texts no longer in the code and format specifiers that differ. To see
the app in a language without changing the setting: `open app/build/Homeword.app --args -AppleLanguages '(de)' -show general`.

## Known limits

- Prototype. Single-line `NSTextField`s in some apps report no caret rect: the pop-up sits under the field.
- Synthetic typing goes to the focused app. If focus moves between the Tab press and the insertion, the word lands there.
- Every writing style has its own prompt, so the first keystroke after switching to another style is ~70 ms slower; switching apps
  warms it in advance. After a proofread, the first keystroke is slower once too.
- Web app detection is untested in Firefox; where no page URL is exposed, web apps use the browser's style (General).
- On a managed Mac, check whether Apple Intelligence features may be used before relying on this.
