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
- **History**: every model and Ollama version seen, including changes made outside the app (an `ollama pull`
  in Terminal is noticed and logged), and every test run with the versions it ran against and its full output.
- Checks ollama.com and Homebrew for updates every 6 hours and sends one notification per new version.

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

## How update checks work

A model tag on ollama.com can be a list of variants (llama.cpp and MLX for Apple chips). The app asks the
registry for the tag's variant list and compares the installed model's digest with it, without downloading
anything. Ollama's newest version comes from Homebrew's formula API.
