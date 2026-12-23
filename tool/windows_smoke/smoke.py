"""End-to-end check of NextDesk on Windows, run by CI on a GitHub runner.

Starts a test window (test_window.ps1) behind Notepad, then drives NextDesk
over MCP: reads the screen and UI trees, works in the test window in the
background (the foreground window and the pointer must not change), types
into Notepad for real, and checks the stop shortcut. Exits non-zero on any
failure.

    NEXTDESK_TOKEN=... python smoke.py OUT_DIR
"""
import base64
import ctypes
import ctypes.wintypes as wt
import json
import os
import subprocess
import sys
import time
import urllib.request

URL = "http://127.0.0.1:7457/mcp"
TOKEN = os.environ["NEXTDESK_TOKEN"]
OUT = sys.argv[1] if len(sys.argv) > 1 else "."
HERE = os.path.dirname(os.path.abspath(__file__))
user32 = ctypes.windll.user32
failures = []


def check(name, ok, detail=""):
    print(("PASS " if ok else "FAIL ") + name + (f"  ({detail})" if detail else ""))
    if not ok:
        failures.append(name)


class Mcp:
    def __init__(self):
        self.session, self.next_id = None, 0
        self.rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                "clientInfo": {"name": "windows-smoke", "version": "1"}})
        self.rpc("notifications/initialized", None, notify=True)

    def rpc(self, method, params, notify=False):
        body = {"jsonrpc": "2.0", "method": method}
        if params is not None:
            body["params"] = params
        if not notify:
            self.next_id += 1
            body["id"] = self.next_id
        headers = {"Content-Type": "application/json",
                   "Accept": "application/json, text/event-stream",
                   "Authorization": f"Bearer {TOKEN}"}
        if self.session:
            headers["Mcp-Session-Id"] = self.session
        req = urllib.request.Request(URL, json.dumps(body).encode(), headers)
        with urllib.request.urlopen(req, timeout=120) as res:
            self.session = res.headers.get("Mcp-Session-Id") or self.session
            raw = res.read().decode()
        if notify or not raw:
            return None
        reply = json.loads(raw)
        if "error" in reply:
            raise RuntimeError(reply["error"])
        return reply["result"]

    def call(self, name, args=None):
        result = self.rpc("tools/call", {"name": name, "arguments": args or {}})
        for c in result["content"]:
            if c.get("type") == "image":
                with open(os.path.join(OUT, "screenshot.jpg"), "wb") as f:
                    f.write(base64.b64decode(c["data"]))
        text = "".join(c.get("text", "") for c in result["content"] if c.get("type") == "text")
        try:
            data = json.loads(text)
        except json.JSONDecodeError:
            data = {"success": False, "message": text}
        if result.get("isError"):
            data.setdefault("success", False)
        print(f"  {name} {json.dumps(args or {})} -> {str(data)[:300]}")
        return data


def title(hwnd):
    buf = ctypes.create_unicode_buffer(512)
    user32.GetWindowTextW(hwnd, buf, 512)
    return buf.value


def find_window(prefix):
    found = []
    proc = ctypes.WINFUNCTYPE(ctypes.c_bool, wt.HWND, wt.LPARAM)

    def cb(hwnd, _):
        if user32.IsWindowVisible(hwnd) and title(hwnd).startswith(prefix):
            found.append(hwnd)
        return True
    user32.EnumWindows(proc(cb), 0)
    return found[0] if found else None


def cursor():
    p = wt.POINT()
    user32.GetCursorPos(ctypes.byref(p))
    return (p.x, p.y)


def notepad_text(hwnd):
    edit = user32.FindWindowExW(hwnd, None, "Edit", None) or \
        user32.FindWindowExW(hwnd, None, "RichEditD2DPT", None)
    if not edit:
        return None
    buf = ctypes.create_unicode_buffer(4096)
    user32.SendMessageW(edit, 0x000D, 4096, buf)  # WM_GETTEXT
    return buf.value


def wait_for(fn, seconds=10):
    end = time.time() + seconds
    while time.time() < end:
        value = fn()
        if value:
            return value
        time.sleep(0.25)
    return fn()


def main():
    # Wait for the server.
    mcp = None
    for _ in range(90):
        try:
            mcp = Mcp()
            break
        except Exception:
            time.sleep(1)
    check("MCP server is reachable", mcp is not None)
    if not mcp:
        return

    info = mcp.call("get_screen_info")
    check("screen size is known", info.get("screen", {}).get("width", 0) > 0, str(info.get("screen")))

    # Test window first, then Notepad on top of it.
    subprocess.Popen(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass",
                      "-File", os.path.join(HERE, "test_window.ps1")])
    test = wait_for(lambda: find_window("NDTest"), 20)
    check("test window opened", bool(test))
    subprocess.Popen(["notepad.exe"])
    time.sleep(3)
    notepad = wait_for(lambda: find_window("Untitled") or find_window("*Untitled"), 15)
    if notepad:
        user32.SetForegroundWindow(notepad)
    time.sleep(1)
    front_before = user32.GetForegroundWindow()
    print("foreground:", title(front_before))
    user32.SetCursorPos(200, 600)
    pointer_before = cursor()

    shot = mcp.call("screenshot")
    check("screenshot", os.path.exists(os.path.join(OUT, "screenshot.jpg")), str(shot)[:120])

    tree = mcp.call("get_ui_tree", {"app": "NDTest"})
    rows = tree.get("elements", [])
    check("UI tree of a background window has its button",
          any('"Press me"' in r for r in rows), f"{len(rows)} elements")

    found = mcp.call("find_element", {"app": "NDTest", "description": 'the "Press me" button'})
    check("find_element in the background", found.get("success") is True)

    pressed = mcp.call("click", {"app": "NDTest", "element": 'the "Press me" button'})
    check("background click succeeds", pressed.get("success") is True)
    check("the button was pressed", wait_for(lambda: title(test) == "NDTest pressed", 5), title(test))

    typed = mcp.call("type_text", {"app": "NDTest", "element": '"Notes" field', "text": "hello"})
    check("background type_text succeeds", typed.get("success") is True)
    check("the text arrived", wait_for(lambda: title(test).endswith("hello"), 5), title(test))

    keys = mcp.call("press_keys", {"app": "NDTest", "element": '"Notes" field', "keys": ["x"]})
    check("background press_keys succeeds", keys.get("success") is True)
    check("the key arrived", wait_for(lambda: title(test).endswith("x"), 5), title(test))

    refused = mcp.call("press_keys", {"app": "NDTest", "keys": ["ctrl", "a"]})
    check("background shortcuts are refused clearly", refused.get("success") is not True)

    check("foreground window unchanged", user32.GetForegroundWindow() == front_before,
          title(user32.GetForegroundWindow()))
    check("pointer unchanged", cursor() == pointer_before, f"{pointer_before} -> {cursor()}")

    # Foreground: real keyboard into Notepad.
    if notepad:
        mcp.call("type_text", {"text": "typed for real"})
        check("foreground typing reaches Notepad",
              wait_for(lambda: "typed for real" in (notepad_text(notepad) or ""), 5),
              repr(notepad_text(notepad)))
        tree = mcp.call("get_ui_tree")
        check("UI tree of the foreground app", tree.get("app", "").lower() == "notepad",
              tree.get("app"))

    # Stop shortcut: Ctrl+Alt+Shift+Period.
    KEYUP = 2
    for vk in (0x11, 0x12, 0x10, 0xBE):
        user32.keybd_event(vk, 0, 0, 0)
    for vk in (0xBE, 0x10, 0x12, 0x11):
        user32.keybd_event(vk, 0, KEYUP, 0)
    time.sleep(1)
    paused = mcp.call("get_screen_info")
    check("stop shortcut pauses control", paused.get("control_paused") is True, str(paused.get("control_paused")))
    after = mcp.call("click", {"app": "NDTest", "element": 'the "Press me" button'})
    check("actions are refused while paused", after.get("success") is not True)

    shot = mcp.call("screenshot")


if __name__ == "__main__":
    os.makedirs(OUT, exist_ok=True)
    try:
        main()
    finally:
        print(f"\n{len(failures)} failure(s)" + (": " + ", ".join(failures) if failures else ""))
    sys.exit(1 if failures else 0)
