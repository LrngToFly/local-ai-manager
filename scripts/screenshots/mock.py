#!/usr/bin/env python3
"""Mock data for the README's screenshots: made-up apps, tests and usage, with real ollama.com models.

    scripts/screenshots/mock.py <folder> [port]

Writes apps.json, history.jsonl, watch.json, watch-state.json, test-output/ and usage/ into <folder>
(it must be empty or missing), then serves a stand-in for Ollama's read-only API (/api/version, /api/tags,
/api/ps) on 127.0.0.1:<port> (default 11535) until Ctrl-C. Run the manager against both:

    LOCAL_AI_MANAGER_APPS=<folder>/apps.json LOCAL_AI_MANAGER_OLLAMA=http://127.0.0.1:11535 <the app's binary>

Run a copy of the built app whose CFBundleIdentifier is changed (and launch it with `open -n --env ...`), so its
notifications and settings stay apart from the real app's.

The stand-in is not Ollama: it can't load or run a model, and it never touches the real server.
Update checks and Families still read ollama.com, so they show the real library. Every date is relative
to today, so the screenshots can be taken again later. The mock apps' folders are under ~/Developer;
create them (empty) while taking screenshots, or their pages say the folder wasn't found.
"""
import json
import os
import re
import sys
import urllib.request
import uuid
from datetime import date, datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, HTTPServer

NOW = datetime.now(timezone.utc).replace(microsecond=0)
GB = 1_000_000_000

# Real ollama.com models. A digest equal to the tag's id on ollama.com reads as up to date;
# qwen3.5:9b gets an older made-up one, so it shows an update.
OLD_GEMMA = "8f3a51c2d7e94b0a6c1e5d2f7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b"
MODELS = [
    ("gemma4:12b", "c7597fc90b86aff6965317f37dd5465402284e26382d9b4bf2dfe3ef1491f4b6", 7_714_091_504, 8),
    ("gemma4:12b-prev", OLD_GEMMA, 7_714_091_504, 8),
    ("gemma4:e4b", "009acb0d7fe10ad5a7bfc90d5a0262bf7e4f7ed5768c8eb9eb51c915b4db077f", 5_640_211_880, 41),
    ("qwen3.5:9b", "5be1c0a7d93e42f81a6c0b3d2e9f7a4c8b1d6e0f3a2c5b7d9e1f4a6c8b0d2e3f", 6_591_773_120, 63),
    ("granite4.2:8b", "f586c02fdecdf151b656207c339aa003997345774a41768bac1fd6d2fb85913b", 5_347_929_340, 4),
    ("embeddinggemma-2:440m", "b750e83c282e5d5df675dd3a015101e31dc946b004fdcbd23313c6718d869987", 918_442_310, 22),
]
OLLAMA = "0.40.22"
OLLAMA_BEFORE = "0.40.21"
OLLAMA_FIRST = "0.40.18"


def short(name):
    return next(d for n, d, _, _ in MODELS if n == name)[:12]


def iso(t):
    return t.strftime("%Y-%m-%dT%H:%M:%SZ")


def ago(days, hour=10, minute=0):
    local = (datetime.now() - timedelta(days=days)).replace(hour=hour, minute=minute, second=0, microsecond=0)
    return local.astimezone(timezone.utc)


def day(days):
    return (date.today() - timedelta(days=days)).isoformat()


APPS = [
    {
        "id": "recipe-box", "name": "Recipe Box", "folder": "~/Developer/Recipe Box",
        "models": ["gemma4:12b", "gemma4:e4b"], "check": "npm run ai-check", "background": False,
        "notes": "Tags saved recipes, scales ingredient lists and suggests substitutions. "
                 "Uses gemma4:e4b for quick suggestions while you type.",
    },
    {
        "id": "photo-captioner", "name": "Photo Captioner", "folder": "~/Developer/Photo Captioner",
        "models": ["gemma4:e4b"], "check": "swift run ai-check", "background": True,
        "notes": "Writes alt text and keywords for new photos while the Mac is idle.",
    },
    {
        "id": "meeting-notes", "name": "Meeting Notes", "folder": "~/Developer/Meeting Notes",
        "models": ["qwen3.5:9b", "gemma4:12b"], "model": "gemma4:12b",
        "check": "uv run python -m notes.ai_check", "background": False,
        "notes": "Turns meeting transcripts into decisions and action items.",
    },
    {
        "id": "journal-search", "name": "Journal Search", "folder": "/Volumes/Archive/Journal Search",
        "models": ["embeddinggemma-2:440m", "gemma4:12b"], "check": "make ai-check", "background": True,
        "notes": "Indexes journal entries overnight and answers questions about them. Lives on the Archive drive.",
    },
]
NAMES = {a["id"]: a["name"] for a in APPS}


def event(kind, at, **fields):
    e = {"id": str(uuid.uuid4()).upper(), "at": iso(at), "kind": kind}
    e.update({k: v for k, v in fields.items() if v is not None})
    return e


def metrics(seconds, model_gb, gpu=78.0, pressure="normal", swap=0):
    return {"samples": max(1, int(seconds / 3)), "peakPressure": pressure, "peakModelBytes": int(model_gb * GB),
            "swapGrowthBytes": swap, "gpuAverage": gpu, "gpuPeak": min(100.0, gpu + 17), "ramBytes": 24 * 1024**3}


OUTPUT = """> {name} AI check
Model: {model} (from LOCAL_AI_MODEL)
Ollama {ollama} at 127.0.0.1:11434, num_ctx 16384

✓ tags a recipe (3 samples)                {t1:.1f}s
✓ scales an ingredient list (4 samples)    {t2:.1f}s
✓ suggests substitutions (3 samples)       {t3:.1f}s
✓ quick suggestion while typing            {t4:.1f}s
✓ long prompt reaches the model whole (14,212 of 14,212 tokens)
✓ replies are valid JSON (10 of 10)
{warn}
Speed: {tps:.1f} tokens/s ({cmp})
Model memory: left unloaded, as it was found.
{result}
"""


def write_output(folder, app, at, model, seconds, tps, cmp, warn="", ollama=OLLAMA):
    stamp = (at.astimezone()).strftime("%Y-%m-%d-%H%M%S")
    path = os.path.join(folder, "test-output", f"{app}-{stamp}.txt")
    result = "All 6 checks passed" + (" with 1 warning." if warn else ".")
    s = seconds / 4
    with open(path, "w") as f:
        f.write(OUTPUT.format(name=NAMES[app], model=model, ollama=ollama, t1=s * 1.1, t2=s * 0.9, t3=s * 1.2,
                              t4=s * 0.3, warn=warn, tps=tps, cmp=cmp, result=result))
    return path, result


def test(folder, app, at, model, seconds, tps, cmp, digests, ollama=OLLAMA, trial=None, automatic=None,
         warn="", model_gb=9.8, gpu=78.0, pressure="normal"):
    path, summary = write_output(folder, app, at, model, seconds, tps, cmp, warn, ollama)
    return event("test", at, app=app, appName=NAMES[app], model=model, result="warnings" if warn else "passed",
                 seconds=seconds, digests=digests, ollama=ollama, summary=summary, outputFile=path, trial=trial,
                 automatic=automatic, modelReport="matched", metrics=metrics(seconds, model_gb, gpu, pressure))


def history(folder):
    h = []
    first = 44
    h.append(event("ollamaChanged", ago(first, 9, 2), to=OLLAMA_FIRST, by="first seen"))
    for name in ["embeddinggemma-2:440m", "gemma4:12b", "gemma4:e4b", "qwen3.5:9b"]:
        digest = OLD_GEMMA[:12] if name == "gemma4:12b" else short(name)
        h.append(event("firstSeen", ago(first, 9, 2), model=name, to=digest, by="first seen"))
    rb = lambda g: {"gemma4:12b": g, "gemma4:e4b": short("gemma4:e4b")}
    h.append(test(folder, "recipe-box", ago(first, 9, 6), "gemma4:12b", 61.4, 38.9, "first run", rb(OLD_GEMMA[:12]),
                  ollama=OLLAMA_FIRST))
    h.append(test(folder, "photo-captioner", ago(first, 9, 8), "gemma4:e4b", 32.0, 61.2, "first run",
                  {"gemma4:e4b": short("gemma4:e4b")}, ollama=OLLAMA_FIRST, model_gb=6.4))
    h.append(event("ollamaChanged", ago(27, 8, 40), **{"from": OLLAMA_FIRST}, to=OLLAMA_BEFORE, by="outside"))
    h.append(test(folder, "recipe-box", ago(27, 8, 45), "gemma4:12b", 58.2, 40.6, "+4% vs 38.9", rb(OLD_GEMMA[:12]),
                  ollama=OLLAMA_BEFORE))
    h.append(test(folder, "photo-captioner", ago(27, 8, 47), "gemma4:e4b", 30.9, 62.8, "+3% vs 61.2",
                  {"gemma4:e4b": short("gemma4:e4b")}, ollama=OLLAMA_BEFORE, model_gb=6.4))
    h.append(test(folder, "meeting-notes", ago(27, 8, 50), "qwen3.5:9b", 74.5, 33.1, "first run",
                  {"qwen3.5:9b": short("qwen3.5:9b"), "gemma4:12b": OLD_GEMMA[:12]}, ollama=OLLAMA_BEFORE, model_gb=8.1))
    h.append(test(folder, "meeting-notes", ago(25, 14, 10), "gemma4:12b", 66.0, 40.2, "first run with this model",
                  {"gemma4:12b": OLD_GEMMA[:12]}, ollama=OLLAMA_BEFORE, trial=True))
    h.append(event("modelChosen", ago(25, 14, 14), app="meeting-notes", appName="Meeting Notes", model="gemma4:12b",
                   **{"from": "qwen3.5:9b"}, to="gemma4:12b", by="manager"))
    h.append(test(folder, "meeting-notes", ago(25, 14, 16), "gemma4:12b", 65.1, 40.5, "+1% vs 40.2",
                  {"qwen3.5:9b": short("qwen3.5:9b"), "gemma4:12b": OLD_GEMMA[:12]}, ollama=OLLAMA_BEFORE))
    h.append(test(folder, "journal-search", ago(24, 2, 30), "embeddinggemma-2:440m", 22.4, 0, "first run",
                  {"embeddinggemma-2:440m": short("embeddinggemma-2:440m"), "gemma4:12b": OLD_GEMMA[:12]},
                  ollama=OLLAMA_BEFORE, automatic=True, warn="WARN index has 2 entries longer than num_ctx; they were split",
                  model_gb=1.1, gpu=41.0))
    # gemma4:12b updated in the manager, with a backup.
    h.append(event("backupMade", ago(8, 18, 31), model="gemma4:12b-prev", to=OLD_GEMMA[:12], by="manager"))
    h.append(event("modelChanged", ago(8, 18, 36), model="gemma4:12b", **{"from": OLD_GEMMA[:12]},
                   to=short("gemma4:12b"), by="manager"))
    h.append(test(folder, "recipe-box", ago(8, 18, 38), "gemma4:12b", 55.3, 42.7, "+5% vs 40.6",
                  rb(short("gemma4:12b")), ollama=OLLAMA_BEFORE, model_gb=10.4))
    h.append(test(folder, "meeting-notes", ago(8, 18, 40), "gemma4:12b", 63.8, 42.1, "+4% vs 40.5",
                  {"qwen3.5:9b": short("qwen3.5:9b"), "gemma4:12b": short("gemma4:12b")}, ollama=OLLAMA_BEFORE,
                  model_gb=10.4))
    h.append(event("ollamaChanged", ago(5, 7, 55), **{"from": OLLAMA_BEFORE}, to=OLLAMA, by="outside"))
    h.append(test(folder, "photo-captioner", ago(5, 23, 12), "gemma4:e4b", 29.7, 64.0, "+2% vs 62.8",
                  {"gemma4:e4b": short("gemma4:e4b")}, automatic=True, model_gb=6.4))
    h.append(test(folder, "recipe-box", ago(4, 9, 20), "gemma4:12b", 54.1, 43.4, "+2% vs 42.7",
                  rb(short("gemma4:12b")), model_gb=10.4))
    h.append(event("modelAdded", ago(4, 9, 41), model="granite4.2:8b", to=short("granite4.2:8b"), by="outside"))
    h.append(test(folder, "recipe-box", ago(4, 9, 48), "granite4.2:8b", 47.9, 51.6, "first run with this model",
                  {"granite4.2:8b": short("granite4.2:8b")}, trial=True, warn="WARN 1 substitution named an ingredient not in the recipe",
                  model_gb=6.9))
    h.append(test(folder, "recipe-box", ago(4, 9, 53), "qwen3.5:9b", 66.8, 36.2, "first run with this model",
                  {"qwen3.5:9b": short("qwen3.5:9b")}, trial=True, model_gb=8.1))
    h.append(event("usageRecording", ago(3, 8, 0), app="recipe-box", appName="Recipe Box", by="manager",
                   summary="Started recording usage for 7 days."))
    h.append(test(folder, "recipe-box", ago(1, 17, 5), "gemma4:12b", 53.6, 43.9, "+1% vs 43.4",
                  rb(short("gemma4:12b")), model_gb=10.4, gpu=81.0))
    for start, end, app in [(34, 21, "photo-captioner"), (20, 7, "meeting-notes")]:
        h.append(event("usageRecording", ago(start, 8, 0), app=app, appName=NAMES[app], by="manager",
                       summary="Started recording usage for 14 days."))
        h.append(event("usageRecording", ago(end, 8, 1), app=app, appName=NAMES[app], by="manager",
                       summary=f"Finished recording usage: {612 if app == 'photo-captioner' else 148} requests (summary kept, details deleted)."))
    h.sort(key=lambda e: e["at"])
    return h


def daily(start, days, requests, prompt, output, weekday_only=False, seed=1):
    out = []
    for i in range(days):
        d = date.today() - timedelta(days=start - i)
        if weekday_only and d.weekday() >= 5:
            continue
        wobble = 0.6 + ((i * 37 + seed * 11) % 9) / 10
        n = max(1, int(requests * wobble))
        out.append({"day": d.isoformat(), "requests": n, "promptTokens": n * prompt, "outputTokens": n * output})
    return out


def summaries():
    pc = daily(34, 14, 44, 1_310, 96, seed=3)
    mn = daily(20, 14, 14, 9_850, 1_140, weekday_only=True, seed=5)
    return [
        {"id": str(uuid.uuid4()).upper(), "app": "photo-captioner", "appName": "Photo Captioner", "model": "gemma4:e4b",
         "firstDay": day(34), "lastDay": day(21), "days": 14, "requests": sum(d["requests"] for d in pc),
         "promptMedian": 1_288, "promptP90": 1_402, "promptMax": 1_540, "outputMedian": 92, "outputMax": 188,
         "contextSize": 4_096, "secondsMedian": 3.1, "tokensPerSecondMedian": 63.4, "coldLoads": 14,
         "loadSecondsMedian": 6.8, "finishedAt": iso(ago(21, 8, 1)), "daily": pc, "largestRequest": 1_702},
        {"id": str(uuid.uuid4()).upper(), "app": "meeting-notes", "appName": "Meeting Notes", "model": "gemma4:12b",
         "firstDay": day(20), "lastDay": day(7), "days": 14, "requests": sum(d["requests"] for d in mn),
         "promptMedian": 9_610, "promptP90": 13_980, "promptMax": 15_204, "outputMedian": 1_090, "outputMax": 2_310,
         "contextSize": 16_384, "secondsMedian": 38.6, "tokensPerSecondMedian": 41.9, "coldLoads": 9,
         "loadSecondsMedian": 11.2, "finishedAt": iso(ago(7, 8, 1)), "daily": mn, "largestRequest": 16_020},
    ]


def usage_lines():
    lines = []
    for back, n in [(3, 11), (2, 23), (1, 17), (0, 6)]:
        for i in range(n):
            quick = i % 3 == 0
            model = "gemma4:e4b" if quick else "gemma4:12b"
            prompt = 380 + (i * 53) % 220 if quick else 2_400 + (i * 397) % 3_100
            out = 40 + (i * 7) % 30 if quick else 310 + (i * 61) % 420
            tps = 64.0 + (i % 5) if quick else 42.5 + (i % 4) * 0.6
            load = 7.4 if i == 0 else 0.1
            lines.append({"v": 1, "day": day(back), "model": model, "numCtx": 2_048 if quick else 8_192,
                          "promptTokens": prompt, "outputTokens": out,
                          "seconds": round(out / tps + prompt / 900 + load, 2), "loadSeconds": load,
                          "tokensPerSecond": round(tps, 1)})
    return lines


def library_names():
    """ollama.com's library, newest first, the way the manager reads it."""
    req = urllib.request.Request("https://ollama.com/library?sort=newest", headers={"User-Agent": "mock-data"})
    html = urllib.request.urlopen(req, timeout=30).read().decode()
    names = []
    for item in html.split("<li")[1:]:
        m = re.search(r'href="/library/([a-z0-9._-]+)"', item)
        if m and m.group(1) not in names:
            names.append(m.group(1))
    return names


def families(folder):
    from fnmatch import fnmatchcase
    watch = [{"name": "Gemma", "patterns": ["gemma*", "*gemma*"]}, {"name": "Qwen", "patterns": ["qwen*"]}]
    names = library_names()
    state = {}
    for fam, new_count in zip(watch, [1, 2]):
        members = [n for n in names if any(fnmatchcase(n, p) for p in fam["patterns"])]
        # The newest ones arrived since the last check; the rest were already known.
        new = [n for n in members if n not in ("embeddinggemma-2",)][:new_count]
        state[fam["name"]] = {"patterns": fam["patterns"], "known": sorted(set(members) - set(new)),
                              "new": {n: iso(ago(1 + i, 6, 12)) for i, n in enumerate(new)}}
    json.dump({"families": watch}, open(os.path.join(folder, "watch.json"), "w"), indent=2)
    json.dump(state, open(os.path.join(folder, "watch-state.json"), "w"), indent=2, sort_keys=True)


def write(folder):
    if os.path.exists(folder) and os.listdir(folder):
        sys.exit(f"{folder} isn't empty: give a new folder.")
    os.makedirs(os.path.join(folder, "test-output"), exist_ok=True)
    os.makedirs(os.path.join(folder, "usage"), mode=0o700, exist_ok=True)
    json.dump({"apps": APPS}, open(os.path.join(folder, "apps.json"), "w"), indent=2)
    with open(os.path.join(folder, "history.jsonl"), "w") as f:
        for e in history(folder):
            f.write(json.dumps(e, sort_keys=True) + "\n")
    usage = os.path.join(folder, "usage")
    json.dump(summaries(), open(os.path.join(usage, "summaries.json"), "w"), indent=2, sort_keys=True)
    json.dump({"until": iso(ago(-4, 8, 0)), "started": iso(ago(3, 8, 0))},
              open(os.path.join(usage, "recipe-box.capture.json"), "w"))
    with open(os.path.join(usage, "recipe-box.jsonl"), "w") as f:
        for line in usage_lines():
            f.write(json.dumps(line, separators=(",", ":")) + "\n")
    for name in os.listdir(usage):
        os.chmod(os.path.join(usage, name), 0o600)
    families(folder)


def tags():
    return {"models": [{"name": n, "model": n, "digest": d, "size": s,
                        "modified_at": iso(NOW - timedelta(days=age)),
                        "details": {"format": "safetensors", "runner": "mlx"}} for n, d, s, age in MODELS]}


def ps():
    loaded = [("gemma4:12b", 10_412_000_000, 3 * 60 + 40)]
    return {"models": [{"name": n, "model": n, "size": size, "digest": short(n),
                        "expires_at": iso(datetime.now(timezone.utc) + timedelta(seconds=secs))} for n, size, secs in loaded]}


class StandIn(BaseHTTPRequestHandler):
    def do_GET(self):
        routes = {"/api/version": lambda: {"version": OLLAMA}, "/api/tags": tags, "/api/ps": ps}
        if self.path not in routes:
            self.send_response(404)
            self.end_headers()
            return
        body = json.dumps(routes[self.path]()).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        self.send_response(404)
        self.end_headers()

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    write(os.path.abspath(os.path.expanduser(sys.argv[1])))
    port = int(sys.argv[2]) if len(sys.argv) > 2 else 11535
    print(f"Mock data in {sys.argv[1]}; stand-in Ollama API on http://127.0.0.1:{port} (Ctrl-C to stop).", flush=True)
    HTTPServer(("127.0.0.1", port), StandIn).serve_forever()
