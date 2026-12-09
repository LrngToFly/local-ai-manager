# Local AI Manager

A small Mac app (window and menu bar icon) for the local AI models on this Mac and the apps that use them.

- **Models and Apps**: each installed model, whether it's in memory, whether ollama.com has a newer version,
  and under it every registered app that uses it with its last test result. An app is flagged when the
  model or Ollama changed since its last test.
- **Update…**: keeps the current version as `<model>-prev` (shares files, almost no extra space), downloads
  the new version, then runs each app's AI check one after another. **Go Back…** restores the backup and
  re-tests. **Update Ollama…** runs `brew upgrade ollama`, restarts the service and re-tests every app.
- **Choosing an app's model**: each app's model menu can **try** another installed model (runs the app's
  check with `LOCAL_AI_MODEL` set, changes nothing) or **switch** the app to it (writes `model` in the app's
  entry in `apps.json`). Apps read their model from there before their work, so neither needs a rebuild.
- **Usage recording** (off unless you turn it on): each app's chart menu records how it uses its model for
  1–30 days, as numbers only (tokens in and out, speed, whether the model had to load, the day). When the
  time is up, even if the manager wasn't open, the lines become one summary per model and are deleted. The
  summary shows typical and largest input against the context size, speed, and how often the model loaded.
- **Memory**: at the top of Models and Apps, which models are in memory, how much of the Mac they take,
  when Ollama will free each one, and which registered apps are set to use it. It warns about two copies of
  the same model loaded under different names, and about high memory pressure. View only: the manager never
  unloads a model, because another app may need it.
- **Usage tab**: charts from recorded usage: tokens per day per app, how close the largest request came to
  the context size, and answer speed. Finished recordings keep one total per day (numbers only).
- **History**: every model and Ollama version seen, including changes made outside the app (an `ollama pull`
  in Terminal is noticed and logged), and every test run with the versions it ran against and its full output.
- Checks ollama.com and Homebrew for updates every 6 hours and sends one notification per new version.

While a check runs, the manager samples the Mac every 3 seconds (memory pressure, swap, the models in
memory from `/api/ps`, GPU busy %) and logs the totals with the test, so a slowdown after an update can be
told apart from a memory shortage. These are cheap read-only readings; the Neural Engine has no public
reading, so it isn't shown.

Nothing changes without you confirming it. The app never sends prompts itself, so it never loads a model or
changes how long Ollama keeps one in memory; the apps' own checks do that and leave memory as they found it.

## Build and run

```bash
scripts/build-app.sh             # builds the app in ~/Library/Caches/LocalAIManager-build/app
scripts/build-app.sh release --install   # also copies it to /Applications
```

## Files

In `~/Library/Application Support/Local AI Manager/`:

| File | What it is |
| --- | --- |
| `apps.json` | The registry. One entry per app: `id`, `name`, `folder`, `models`, `model` (the chosen one, optional), `check`, `background`, `notes`. |
| `history.jsonl` | The log, one event per line. |
| `test-output/` | Full output of every check and Ollama upgrade. |
| `usage/` | Usage recording, readable by you only: `<app>.capture.json` (on until a date), `<app>.jsonl` (one line of numbers per request while on), `summaries.json` (what's kept). |

An app picks its model in this order: the `LOCAL_AI_MODEL` environment variable, then `model` in its
entry here, then its own default. It never writes `apps.json`.

A check is any shell command run in the app's folder by a login shell, with `LOCAL_AI_MODEL` set to the
model to test: exit code 0 means passed. Output with
"N warnings" or lines starting with "WARN" counts as passed with warnings.

## Adding an app

An app that uses a local model registers itself by adding one entry to `apps.json` (in the folder above).
The window picks up changes within 20 seconds. Keep the file valid JSON.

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
| `model` | Optional. The model chosen in the manager. The manager writes it; the app and you don't need to. |
| `check` | The shell command for the app's live AI check (below). Without it the app is listed but can't be tested. |
| `background` | `true` if the app uses the model on its own, without you. |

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
- **print the model it used and where the choice came from** (`LOCAL_AI_MODEL`, the entry, or its default);
- compare speed only with earlier checks **of the same model**;
- leave the model loaded or unloaded as it found it;
- set `LOCAL_AI_USAGE=off` so test data isn't recorded as usage;
- **exit 0 if everything works, non-zero if not.** Print `N warnings` or lines starting with `WARN` for
  things that work but need a look. The last line that mentions passing or failing becomes the summary.

The manager runs it with `LOCAL_AI_MODEL` set: to the app's chosen model for a normal test, or to another
installed model for **Try with…**. Give the app's own unit tests a missing `LOCAL_AI_MANAGER_APPS` file and no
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
`null` if unknown). **Never record prompts, replies, file names, titles, URLs or exact times.** Create the file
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
