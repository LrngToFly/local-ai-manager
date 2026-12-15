# Local AI Manager

A small Mac app (window and menu bar icon) for the local AI models on this Mac and the apps that use them.

The window has a sidebar: **Models**, **Families**, **Usage**, **History**, and a page for each registered app
([screenshots](#screenshots)).

- **Models**: at the top, **Memory** (below). Then each installed model, whether it's in memory, whether
  ollama.com has a newer version (with a link to its page), and every registered app that uses it with its last
  test result. An app is flagged when the model or Ollama changed since its last test. Problems with `apps.json`
  show here too: a file that isn't valid JSON (the window keeps showing the last good list) and entries that
  were left out, with the reason.
- **Families**: model families you watch, each a name and name patterns (`gemma*`, `*gemma*`). With every
  update check the manager reads ollama.com's library and tells you (on the page, in the menu bar and with one
  notification) when a new model matching a family appears, such as `gemma5` or `medgemma2`. A family's models
  are listed with their sizes, whether ollama.com only runs them in its cloud, and when ollama.com last changed
  them (flagged after a year without a change). What a family matches when you add it or change its patterns
  counts as known; only later arrivals are new until you mark them seen. Installed ollama.com models that no
  family covers get a suggested family. Each model card shows its family and when ollama.com last changed it.
  Nothing is downloaded: try a new model by pulling it yourself, then trying it from an app's page.
- **An app's page**: its folder, check command and notes; anything in its entry that needs a look (a chosen
  model that isn't in its list, a model that isn't installed, no check, a missing folder, an id that isn't
  lowercase with dashes); its last check with its summary, whether the output named the model it was asked to
  use, and what the Mac was doing meanwhile; the other models tried; a chart of how long its checks took per
  model; its recorded usage as a table; and its recent checks.
- **Check output** opens in the window: search it, copy it, or compare it with the run before (lines that
  differ only in numbers count as unchanged). The newest 20 outputs per app are kept in `test-output/`.
- **Update…**: downloads the new version while the current one is held under `<model>-updating`. Only if the
  version really changed does the old one become `<model>-prev` (shares files, almost no extra space), so an
  update that finds nothing new never replaces an older backup. Then each app's AI check runs one after another.
  **Go Back…** restores the backup and re-tests. **Update Ollama…** runs `brew upgrade ollama`, restarts the
  service and re-tests every app; a "What's new" link opens Ollama's release notes.
- **Choosing an app's model**: the model menu on an app's page can **try** another installed model (runs the
  app's check with `LOCAL_AI_MODEL` set, changes nothing), **switch** the app to it (writes `model` in the app's
  entry in `apps.json` and adds the model to its `models` list, keeping its own default first), or go back to
  **its default** (removes `model`). Only that entry changes; any other field in the file is kept as it was.
  Apps read their model from there before their work, so none of this needs a rebuild.
- **Did the check use that model?** After a check passes, the manager looks for the model's name in its output.
  If it names another installed model instead, the check fails (the app probably doesn't read
  `LOCAL_AI_MODEL`). If it names none, it counts as passed with warnings.
- **Usage recording** (off unless you turn it on): an app's page records how it uses its model for 1–30 days,
  as numbers only (tokens in and out, speed, whether the model had to load, the day). When the time is up, even
  if the manager wasn't open, the lines become one summary per model and are deleted. The manager checks every
  recorded line: a field that isn't allowed (a title, a URL) or a day with a time in it is shown in red with a
  notification, and you can delete the lines without a summary.
- **Memory**: which models are in memory, how much of the Mac they take, when Ollama will free each one, and
  which registered apps are set to use it. It warns about two copies of the same model loaded under different
  names, and about high memory pressure. View only: the manager never unloads a model, because another app may
  need it.
- **Usage**: charts from recorded usage: tokens per day per app, how close the largest single request came to
  the context size, and answer speed. Finished recordings keep one total per day (numbers only).
- **History**: every model and Ollama version seen, including changes made outside the app (an `ollama pull`
  in Terminal is noticed and logged), and every test run with the versions it ran against and its full output.
- **Test Apps That Need It** (sidebar, menu bar, ⇧⌘T) runs the checks of apps never tested or out of date.
  ⌘T tests every app, ⌘. stops, ⌘R refreshes.
- **Re-test while you're away** (Settings or the menu bar, off by default): when an app's test is out of date
  because its model or Ollama changed, the manager runs its check itself once the screen is locked or the Mac
  has been idle for 10 minutes, if memory pressure is normal and nothing else runs; each app at most once every
  6 hours, at background priority. You get a notification with the results.
- **Notifications**: one per new model version, new model in a family you watch, or Ollama version (checked
  every 6 hours), when checks finish while the window isn't in front (naming any that failed), and when an app
  records more than numbers.
- **Menu bar**: Ollama's version, the models and which are in memory, a running job with **Stop**, each app's
  status (click to open its page), updates, how many models are new in your families (click to open
  Families), Test Apps That Need It, and the two settings.

While a check runs, the manager samples the Mac every 3 seconds (memory pressure, swap, the models in
memory from `/api/ps`, GPU busy %) and logs the totals with the test, so a slowdown after an update can be
told apart from a memory shortage. These are cheap read-only readings; the Neural Engine has no public
reading, so it isn't shown.

A check runs in its own process group. **Stop** (and the 45-minute limit) sends SIGTERM to everything the
check started, not only the shell, and SIGKILL 5 seconds later if anything is left. Processes a check leaves
running after it exits are stopped too, and the result says so.

Nothing changes without you confirming it, except re-testing while you're away if you turn it on. The app
never sends prompts itself, so it never loads a model or changes how long Ollama keeps one in memory; the
apps' own checks do that and leave memory as they found it.

## Screenshots

These use made-up apps and history with real models from ollama.com (the Families page shows ollama.com's
real library). The mock apps:

- **Recipe Box** (`gemma4:12b`, and `gemma4:e4b` for quick suggestions): tags recipes and suggests
  substitutions. Passed its last check, has tried `qwen3.5:9b` and `granite4.2:8b`, and is recording usage.
- **Photo Captioner** (`gemma4:e4b`, runs in the background): writes alt text while the Mac is idle. Was
  re-tested by itself after an Ollama update.
- **Meeting Notes** (default `qwen3.5:9b`, switched to `gemma4:12b` in the manager): needs a new test
  because Ollama was updated since its last one.
- **Journal Search** (`embeddinggemma-2:440m` and `gemma4:12b`, runs in the background): lives on an external
  drive that isn't connected, so its page says the folder wasn't found.

**Models**: Memory at the top, then each model with its update status and the apps that use it.

![The Models page](docs/screenshots/models.png)

**Families**: Gemma and Qwen are watched. `medgemma2` is new on ollama.com, and `granite4.2:8b` gets a
suggested family.

![The Families page](docs/screenshots/families.png)

**Usage**: two finished recordings and one still running.

![The Usage page](docs/screenshots/usage.png)

**History**: model and Ollama versions, tests, model switches and recordings, by day.

![The History page](docs/screenshots/history.png)

**An app's page**: Recipe Box, from its last check down to its recent checks.

![Recipe Box's page](docs/screenshots/app.png)

To take them again, run `scripts/screenshots/mock.py` (its first lines say how). It writes the mock files to
a folder of your choosing and serves a stand-in for Ollama's read-only API on another port, so neither your
files nor your Ollama server are touched; `LOCAL_AI_MANAGER_OLLAMA` points the manager at the stand-in.
`scripts/screenshots/stitch.swift` joins two captures of a page that's taller than the window.

## Build and run

```bash
scripts/build-app.sh             # builds the app in ~/Library/Caches/LocalAIManager-build/app
scripts/build-app.sh release --install   # also copies it to /Applications
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test   # the tests (they need Xcode's toolchain)
```

The tests set `LOCAL_AI_MANAGER_APPS` to a temporary folder, so they never touch your real files. The manager
reads that variable the same way the apps do: point it at another `apps.json` and the log, check output and
usage files move next to it (handy for trying a build on a copy of your data).
`LOCAL_AI_MANAGER_OLLAMA` (for example `http://127.0.0.1:11535`) points the manager, and only the manager,
at another server instead of Ollama at `127.0.0.1:11434`; the screenshots use it.

## Files

In `~/Library/Application Support/Local AI Manager/`:

| File | What it is |
| --- | --- |
| `apps.json` | The registry. One entry per app: `id`, `name`, `folder`, `models`, `model` (the chosen one, optional), `check`, `background`, `notes`. |
| `history.jsonl` | The log, one event per line. |
| `watch.json` | The model families you watch: `{"families": [{"name": "Gemma", "patterns": ["gemma*"]}]}`. Edit it here or in the window. |
| `watch-state.json` | Per family, the models already known and the new ones not yet marked seen. The manager's own. |
| `test-output/` | Full output of every check and Ollama upgrade; the newest 20 per app are kept. |
| `usage/` | Usage recording, readable by you only: `<app>.capture.json` (on until a date), `<app>.jsonl` (one line of numbers per request while on), `<app>.ending.jsonl` (briefly, while a recording is summarized), `summaries.json` (what's kept; a damaged one is set aside as `summaries.damaged-….json`, not overwritten). |

An app picks its model in this order: the `LOCAL_AI_MODEL` environment variable, then `model` in its
entry here, then its own default. It never writes `apps.json`.

A check is any shell command run in the app's folder by a login shell, with `LOCAL_AI_MODEL` set to the
model to test: exit code 0 means passed. Output with
"N warnings" or lines starting with "WARN" counts as passed with warnings.

## Adding an app

An app that uses a local model registers itself by adding one entry to `apps.json` (in the folder above).
The window picks up changes within 20 seconds. Keep the file valid JSON: an entry that can't be read is
left out (the window says which and why), and a file that isn't valid JSON is ignored until it's fixed.

```json
{
  "apps": [
    {
      "id": "my-app",
      "name": "My App",
      "folder": "~/Developer/My App",
      "models": ["gemma4:12b"],
      "check": "pnpm ai-check",
      "background": false,
      "notes": "Optional free text."
    }
  ]
}
```

| Field | Meaning |
| --- | --- |
| `id` | Short and stable (lowercase, dashes). Names the app's usage files, so don't change it later. |
| `name` | What the window shows. |
| `folder` | The app's project folder. The check runs here. `~` works. |
| `models` | Exact names from `ollama list`. Every model the app can use, with its default first. The manager uses this to know which apps to test when a model updates. |
| `model` | Optional. The model chosen in the manager. The manager writes it (and removes it for "use its default"); the app and you don't need to. |
| `check` | The shell command for the app's live AI check (below). Without it the app is listed but can't be tested. |
| `background` | `true` if the app uses the model on its own, without you. |
| `notes` | Optional free text, shown on the app's page. |

The manager keeps any other field you add.

### What an app must do

- **Choose its model in one place**, in its Ollama client, in this order: the `LOCAL_AI_MODEL` environment
  variable, then the `model` field of its own entry in `apps.json` (found by its `id`), then a built-in
  default. A missing or unreadable `apps.json` is not an error: use the default. Background apps read the choice
  again before each batch of work so a switch takes effect without a restart; others read it at launch or
  before each request.
- **Never write `apps.json`.** Only the manager changes `model`. When you change an app's default, update its
  `models` list to match.
- **Say so if the chosen model isn't installed** and do no AI work. Never pull a model or quietly use another.
- **Send `options.num_ctx`** with every request. Without it Ollama may use a small default and cut long
  inputs short without saying so.
- **Save the model's name** with anything stored from the AI, so results from different models can be told
  apart and redone.

### Writing the check

The check is what confirms the app still works after a model or Ollama update. Make it a command you could
run yourself in Terminal (for example `pnpm ai-check`). It should:

- run the app's **real prompts** on **made-up sample data**, not your own files;
- confirm a **long prompt reaches the model whole** (the `num_ctx` test), since that is what breaks silently;
- **print the model it used and where the choice came from** (`LOCAL_AI_MODEL`, the entry, or its default).
  The manager checks this: output that names another installed model fails, output that names none passes
  with warnings;
- compare speed only with earlier checks **of the same model**;
- leave the model loaded or unloaded as it found it;
- set `LOCAL_AI_USAGE=off` so test data isn't recorded as usage (the manager sets it too when it runs the check,
  but the check should also set it, for when you run it yourself);
- clean up when it gets SIGTERM (Stop sends it to every process the check started), and leave nothing running
  after it exits;
- **exit 0 if everything works, non-zero if not.** Print `N warnings` or lines starting with `WARN` for
  things that work but need a look. The last line that mentions passing or failing becomes the summary.

The manager runs it with `LOCAL_AI_MODEL` set (to the app's chosen model for a normal test, or to another
installed model for **Try with…**) and `LOCAL_AI_USAGE=off`. Give the app's own unit tests a missing `LOCAL_AI_MANAGER_APPS` file and no
`LOCAL_AI_MODEL`, so they don't depend on what's chosen on this Mac. Output is saved in `test-output/`, and each
result is logged with the model and Ollama versions it ran against, so the window can tell when a test is stale.

### Supporting usage recording

Recording is off until you turn it on for an app in the manager, for a number of days. The app has no setting
for it. Before each AI request the app's Ollama client reads `usage/<id>.capture.json` (in the same folder as
`apps.json`, so `LOCAL_AI_MANAGER_APPS` moves it too). If it exists and `until` is in the future, the app
appends one line to `usage/<id>.jsonl`:

```json
{"v":1,"day":"2026-12-08","model":"gemma4:12b","numCtx":8192,"promptTokens":812,"outputTokens":240,"seconds":9.4,"loadSeconds":0.1,"tokensPerSecond":31.5}
```

`day` is the local date with no time. The numbers come from Ollama's reply (`prompt_eval_count`,
`eval_count`, `total_duration`, `load_duration`, and `eval_count / eval_duration`; `tokensPerSecond` is
`null` if unknown). **Never record prompts, replies, file names, titles, URLs or exact times.** A line may have
only these fields; the manager flags any other field, a `day` with a time in it, or a value that isn't a number. Create the file
readable by you only (mode 600), append one line at a time, and ignore any error: recording must never fail
or slow the AI work. Live checks and tests on made-up data don't record. Apps only append; the manager ends
recording, keeps the summary and deletes the lines, so apps never read, summarize or delete them.

### Being a good neighbour

Apps share one Ollama server and one copy of each model. Use the existing server at `127.0.0.1:11434`; don't
start another or change its settings. Don't pull, remove or upgrade models without asking. Don't keep a model
loaded indefinitely (no `keep_alive: -1`), and read `GET /api/ps` before a request so you don't shorten the time
another app asked for. Ollama answers one request at a time, so use long timeouts and retry politely when it's
busy. Do background work only when you're away from the Mac.

## How update checks work

A model tag on ollama.com can be a list of variants (llama.cpp and MLX for Apple chips). The app asks the
registry for the tag's variant list and compares the installed model's digest with it, without downloading
anything. Ollama's newest version comes from Homebrew's formula API.

Families come from ollama.com's library page (`ollama.com/library?sort=newest`, which lists the whole library),
because ollama.com has no machine-readable list of its library (`ollama.com/api/tags` lists only its cloud
models). Reading a web page can break when ollama.com redesigns it: if the page yields fewer than 50 models,
the Families page says it couldn't be read and nothing is marked new or forgotten. Two partial changes are
caught too. If most of the models your families already knew are missing from the page at once, its model
names have probably changed (ollama.com almost never removes models), so the read is refused rather than
flagging every model as new; a burst of new models with the known ones still there is taken as a real
launch. If the models are found but no dates, sizes or descriptions can be read, the page says which, and
what depends on them (the "not updated in a year" flag, "cloud only") isn't shown. Either way the rest of the
app is unaffected: the read is the last step of the update check, and it can't stop the others. Ollama's own record of an
installed model names its architecture (`gemma4_unified`), not its lineage, and Hugging Face's lineage tags
are too inconsistent to filter on, so a family is what your patterns say.
