#!/usr/bin/env python3
"""Click-accuracy benchmark: NextDesk vs screenshot-only clicking.

For each target, both approaches are asked where to click a named element of a
real macOS app. The right answer comes from the macOS accessibility tree (the
element's exact frame), and a guess counts as a hit when it falls inside it.

Arms:
  nextdesk           NextDesk's find_element over MCP (accessibility tree
                     first, then its vision model)
  <model>            screenshot only: the model sees a screenshot and answers
                     with a point, the way screenshot-based computer use works

Only read-only tools are used: nothing is clicked or typed. Other apps are
hidden during the run so screenshots show only the app under test, and shown
again at the end.

Needs NextDesk running with the MCP server on, Accessibility and Screen
Recording granted, and an OpenRouter key.

  NEXTDESK_TOKEN=... OPENROUTER_API_KEY=... python3 -I click_benchmark.py out_dir
"""

import base64
import json
import os
import random
import re
import subprocess
import sys
import time
import urllib.request

MCP_URL = os.environ.get("NEXTDESK_URL", "http://127.0.0.1:7457/mcp")
TOKEN = os.environ["NEXTDESK_TOKEN"]
OPENROUTER_KEY = os.environ["OPENROUTER_API_KEY"]

APPS = ["Calculator", "Font Book", "Dictionary", "Digital Color Meter"]
PER_APP = int(os.environ.get("PER_APP", "10"))
MODELS = os.environ.get(
    "MODELS",
    "anthropic/claude-sonnet-5.6,anthropic/claude-opus-5.6,"
    "qwen/qwen3-vl-235b-a22b-instruct",
).split(",")
IMAGE_WIDTH = 1280  # what Anthropic recommends for computer-use screenshots

ROLE_WORDS = {
    "Button": "button",
    "MenuBarItem": "menu",
    "CheckBox": "checkbox",
    "RadioButton": "option",
    "PopUpButton": "pop-up menu",
    "TextField": "text field",
    "SearchField": "search field",
    "Tab": "tab",
    "MenuButton": "menu button",
    "SegmentedControl": "control",
    "Slider": "slider",
}
ROW = re.compile(r'^(\S+) (\S+) "(.*)" @(-?\d+),(-?\d+) (\d+)x(\d+)$')


# --- NextDesk over MCP -------------------------------------------------------

class Mcp:
    def __init__(self):
        self.session = None
        self.next_id = 0
        self.rpc("initialize", {
            "protocolVersion": "2025-06-18",
            "capabilities": {},
            "clientInfo": {"name": "click-benchmark", "version": "1"},
        })
        self.rpc("notifications/initialized", None, notify=True)

    def rpc(self, method, params, notify=False):
        body = {"jsonrpc": "2.0", "method": method}
        if params is not None:
            body["params"] = params
        if not notify:
            self.next_id += 1
            body["id"] = self.next_id
        headers = {
            "Content-Type": "application/json",
            "Accept": "application/json, text/event-stream",
            "Authorization": f"Bearer {TOKEN}",
        }
        if self.session:
            headers["Mcp-Session-Id"] = self.session
        req = urllib.request.Request(
            MCP_URL, json.dumps(body).encode(), headers)
        with urllib.request.urlopen(req, timeout=120) as res:
            self.session = res.headers.get("Mcp-Session-Id") or self.session
            raw = res.read().decode()
        if notify or not raw:
            return None
        reply = json.loads(raw)
        if "error" in reply:
            raise RuntimeError(reply["error"])
        return reply["result"]

    def tool(self, name, args):
        result = self.rpc("tools/call", {"name": name, "arguments": args})
        text = "".join(c.get("text", "") for c in result["content"]
                       if c.get("type") == "text")
        try:
            return json.loads(text)
        except json.JSONDecodeError:
            return {"success": False, "message": text}


# --- Screen helpers ------------------------------------------------------------

def osa(script):
    return subprocess.run(["osascript", "-e", script], capture_output=True,
                          text=True).stdout.strip()


def visible_apps():
    names = osa('tell application "System Events" to get name of every '
                'process whose visible is true and background only is false')
    return [n.strip() for n in names.split(",") if n.strip()]


def show_only(app):
    subprocess.run(["open", "-a", app], check=True)
    time.sleep(2.5)
    osa(f'tell application "{app}" to activate')
    osa('tell application "System Events" to set visible of every process '
        f'whose visible is true and name is not "{app}" to false')
    time.sleep(1.5)


def screenshot(path_png, path_jpg):
    subprocess.run(["screencapture", "-x", "-m", "-t", "png", path_png],
                   check=True)
    subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions",
                    "85", "--resampleWidth", str(IMAGE_WIDTH), path_png,
                    "--out", path_jpg], check=True, capture_output=True)
    out = subprocess.run(["sips", "-g", "pixelWidth", "-g", "pixelHeight",
                          path_jpg], capture_output=True, text=True).stdout
    w = int(re.search(r"pixelWidth: (\d+)", out).group(1))
    h = int(re.search(r"pixelHeight: (\d+)", out).group(1))
    return w, h


# --- Screenshot-only models ----------------------------------------------------

def prompt_for(model, description, w, h):
    if model.startswith("qwen/"):
        # NextDesk's own prompt for Qwen (lib/services/grounding.dart).
        return (f'Locate "{description}" in the screenshot and output the '
                'point at its centre in JSON format: '
                '{"point_2d": [x, y], "label": "short description"}. '
                'If it is not in the screenshot, output '
                '{"found": false, "label": "what is on screen instead"}.')
    return (f"This is a {w}x{h} pixel screenshot of a Mac. You want to click "
            f'"{description}". Reply with only a JSON object '
            '{"x": <int>, "y": <int>} giving the pixel coordinates of the '
            'centre of that element in this image (0,0 is the top-left '
            'corner).')


def parse_point(model, text, w, h):
    nums = None
    m = re.search(r'"point_2d"\s*:\s*\[\s*(-?[\d.]+)\s*,\s*(-?[\d.]+)', text)
    if m:
        nums = float(m.group(1)), float(m.group(2))
    else:
        mx = re.search(r'"x"\s*:\s*(-?[\d.]+)', text)
        my = re.search(r'"y"\s*:\s*(-?[\d.]+)', text)
        if mx and my:
            nums = float(mx.group(1)), float(my.group(1))
    if nums is None:
        return None
    if model.startswith("qwen/"):  # Qwen3-VL answers on a 0-1000 grid
        return nums[0] / 1000 * w, nums[1] / 1000 * h
    return nums


def ask_model(model, description, jpg, w, h):
    image = base64.b64encode(open(jpg, "rb").read()).decode()
    body = {
        "model": model,
        "temperature": 0,
        "max_tokens": 200,
        "usage": {"include": True},
        "messages": [{"role": "user", "content": [
            {"type": "text", "text": prompt_for(model, description, w, h)},
            {"type": "image_url",
             "image_url": {"url": f"data:image/jpeg;base64,{image}"}},
        ]}],
    }
    req = urllib.request.Request(
        "https://openrouter.ai/api/v1/chat/completions",
        json.dumps(body).encode(),
        {"Content-Type": "application/json",
         "Authorization": f"Bearer {OPENROUTER_KEY}"})
    start = time.time()
    try:
        with urllib.request.urlopen(req, timeout=120) as res:
            reply = json.loads(res.read().decode())
    except Exception as e:  # noqa: BLE001 - recorded as a miss
        return None, time.time() - start, 0.0, f"error: {e}"
    seconds = time.time() - start
    text = reply["choices"][0]["message"].get("content") or ""
    cost = float((reply.get("usage") or {}).get("cost") or 0)
    return parse_point(model, text, w, h), seconds, cost, text[:200]


# --- Targets -------------------------------------------------------------------

def targets_for(mcp, app):
    tree = mcp.tool("get_ui_tree", {"max_elements": 400})
    rows = []
    for line in tree.get("elements", []):
        m = ROW.match(line)
        if not m:
            continue
        _, role, label, x, y, w, h = m.groups()
        x, y, w, h = int(x), int(y), int(w), int(h)
        if role not in ROLE_WORDS or not label.strip() or w < 6 or h < 6:
            continue
        if label in ("Apple",) or len(label) > 40:
            continue
        rows.append(dict(role=role, label=label, x=x, y=y, w=w, h=h))
    # Only unambiguous labels: one element per label.
    counts = {}
    for r in rows:
        counts[r["label"].lower()] = counts.get(r["label"].lower(), 0) + 1
    rows = [r for r in rows if counts[r["label"].lower()] == 1]
    menus = [r for r in rows if r["role"] == "MenuBarItem"]
    window = [r for r in rows if r["role"] != "MenuBarItem"]
    rng = random.Random(app)  # same picks every run
    picks = rng.sample(window, min(len(window), PER_APP - 2))
    picks += rng.sample(menus, min(len(menus), PER_APP - len(picks)))
    for r in picks:
        r["app"] = app
        r["description"] = f'the "{r["label"]}" {ROLE_WORDS[r["role"]]}'
    return picks, tree.get("app")


def hit(px, py, t, tol=0):
    return (abs(px - t["x"]) <= t["w"] / 2 + tol
            and abs(py - t["y"]) <= t["h"] / 2 + tol)


# --- Run -----------------------------------------------------------------------

def main(out):
    os.makedirs(out, exist_ok=True)
    mcp = Mcp()
    info = mcp.tool("get_screen_info", {})
    sw, sh = info["screen"]["width"], info["screen"]["height"]
    if not all(info["permissions"].values()):
        sys.exit(f"NextDesk is missing permissions: {info['permissions']}")
    before = visible_apps()
    results = []
    try:
        for app in APPS:
            show_only(app)
            targets, front = targets_for(mcp, app)
            print(f"\n== {app} (front: {front}): {len(targets)} targets",
                  flush=True)
            for i, t in enumerate(targets):
                png = os.path.join(out, f"{app}-{i}.png")
                jpg = os.path.join(out, f"{app}-{i}.jpg")
                w, h = screenshot(png, jpg)
                os.remove(png)
                row = dict(t)

                start = time.time()
                r = mcp.tool("find_element", {"description": t["description"]})
                secs = time.time() - start
                ok = r.get("success") and hit(r["x"], r["y"], t)
                row["nextdesk"] = dict(
                    hit=bool(ok), seconds=round(secs, 3),
                    source=r.get("source"),
                    point=[r.get("x"), r.get("y")])

                for model in MODELS:
                    p, secs, cost, text = ask_model(
                        model, t["description"], jpg, w, h)
                    if p:  # image pixels -> screen points
                        p = p[0] * sw / w, p[1] * sh / h
                    row[model] = dict(
                        hit=bool(p and hit(p[0], p[1], t)),
                        near=bool(p and hit(p[0], p[1], t, tol=4)),
                        seconds=round(secs, 3), cost=cost,
                        point=[round(p[0]), round(p[1])] if p else None,
                        answer=text)
                marks = " ".join(
                    ("✓" if row[a]["hit"] else "✗")
                    for a in ["nextdesk"] + MODELS)
                print(f"  {marks}  {t['description']}", flush=True)
                results.append(row)
    finally:
        for name in before:
            osa('tell application "System Events" to set visible of '
                f'process "{name}" to true')
    json.dump(results, open(os.path.join(out, "results.json"), "w"),
              indent=1, ensure_ascii=False)
    summarize(results)


def summarize(results):
    arms = ["nextdesk"] + MODELS
    n = len(results)
    print(f"\n{n} targets in {len(APPS)} apps\n")
    print(f"{'approach':40} {'hits':>9} {'median s':>9} {'cost/1000':>10}")
    for a in arms:
        hits = sum(r[a]["hit"] for r in results)
        secs = sorted(r[a]["seconds"] for r in results)
        med = secs[len(secs) // 2] if secs else 0
        cost = sum(r[a].get("cost", 0) for r in results) / max(n, 1) * 1000
        print(f"{a:40} {hits:>3}/{n:<3} {hits / max(n, 1):>4.0%}"
              f" {med:>8.2f} {'$%.2f' % cost:>10}")
    ax = sum(r["nextdesk"]["source"] == "accessibility" for r in results)
    print(f"\nNextDesk answered {ax}/{n} from the accessibility tree "
          "(no model call, no cost).")


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "benchmark_out")
