#include "native_bridge.h"

#include <ShlObj.h>
#include <UIAutomation.h>
#include <dwmapi.h>
#include <flutter/standard_method_codec.h>
#include <wrl/client.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cwctype>
#include <filesystem>
#include <set>
#include <map>
#include <string>
#include <vector>

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;
using Microsoft::WRL::ComPtr;

namespace {

constexpr UINT kRunMessage = WM_APP + 0x51;
constexpr int kStopHotkeyId = 0x4E44;  // "ND"
constexpr char kSelfBundleId[] = "com.bixat.nextdesk";

// ------------------------------------------------------------------ strings

std::string Utf8(const std::wstring& text) {
  if (text.empty()) return {};
  int size = WideCharToMultiByte(CP_UTF8, 0, text.data(),
                                 static_cast<int>(text.size()), nullptr, 0,
                                 nullptr, nullptr);
  std::string out(size, '\0');
  WideCharToMultiByte(CP_UTF8, 0, text.data(), static_cast<int>(text.size()),
                      out.data(), size, nullptr, nullptr);
  return out;
}

std::wstring Wide(const std::string& text) {
  if (text.empty()) return {};
  int size = MultiByteToWideChar(CP_UTF8, 0, text.data(),
                                 static_cast<int>(text.size()), nullptr, 0);
  std::wstring out(size, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, text.data(), static_cast<int>(text.size()),
                      out.data(), size);
  return out;
}

std::wstring Lower(std::wstring text) {
  std::transform(text.begin(), text.end(), text.begin(),
                 [](wchar_t c) { return static_cast<wchar_t>(towlower(c)); });
  return text;
}

std::wstring Trim(const std::wstring& text) {
  size_t start = text.find_first_not_of(L" \t\r\n");
  if (start == std::wstring::npos) return {};
  size_t end = text.find_last_not_of(L" \t\r\n");
  return text.substr(start, end - start + 1);
}

std::wstring TakeBstr(BSTR value) {
  std::wstring out = value ? std::wstring(value, SysStringLen(value)) : L"";
  if (value) SysFreeString(value);
  return out;
}

// ---------------------------------------------------------------- arguments

const EncodableMap* Args(const flutter::MethodCall<EncodableValue>& call) {
  return std::get_if<EncodableMap>(call.arguments());
}

const EncodableValue* Arg(const EncodableMap* args, const char* key) {
  if (!args) return nullptr;
  auto it = args->find(EncodableValue(key));
  if (it == args->end() || it->second.IsNull()) return nullptr;
  return &it->second;
}

bool HasInt(const EncodableMap* args, const char* key) {
  const EncodableValue* v = Arg(args, key);
  return v && (std::holds_alternative<int32_t>(*v) ||
               std::holds_alternative<int64_t>(*v) ||
               std::holds_alternative<double>(*v));
}

int64_t IntArg(const EncodableMap* args, const char* key, int64_t fallback) {
  const EncodableValue* v = Arg(args, key);
  if (!v) return fallback;
  if (auto i = std::get_if<int32_t>(v)) return *i;
  if (auto l = std::get_if<int64_t>(v)) return *l;
  if (auto d = std::get_if<double>(v)) return static_cast<int64_t>(std::lround(*d));
  return fallback;
}

bool BoolArg(const EncodableMap* args, const char* key, bool fallback) {
  const EncodableValue* v = Arg(args, key);
  if (auto b = v ? std::get_if<bool>(v) : nullptr) return *b;
  return fallback;
}

std::string StringArg(const EncodableMap* args, const char* key) {
  const EncodableValue* v = Arg(args, key);
  if (auto s = v ? std::get_if<std::string>(v) : nullptr) return *s;
  return {};
}

// Results computed off the platform thread, delivered on it.
struct Reply {
  bool ok = true;
  EncodableValue value;
  std::string code;
  std::string message;
};

Reply Ok(EncodableValue value = EncodableValue()) {
  return Reply{true, std::move(value), "", ""};
}

Reply Fail(const std::string& code, const std::string& message) {
  return Reply{false, EncodableValue(), code, message};
}

// -------------------------------------------------------------------- apps

std::wstring ExePath(DWORD pid) {
  HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (!process) return {};
  wchar_t path[MAX_PATH * 2];
  DWORD size = static_cast<DWORD>(std::size(path));
  std::wstring out;
  if (QueryFullProcessImageNameW(process, 0, path, &size)) out.assign(path, size);
  CloseHandle(process);
  return out;
}

// "Telegram.exe" for C:\...\Telegram.exe.
std::wstring ExeFile(DWORD pid) {
  std::wstring path = ExePath(pid);
  size_t slash = path.find_last_of(L"\\/");
  return slash == std::wstring::npos ? path : path.substr(slash + 1);
}

// "Telegram": the name app rules and agents use.
std::wstring AppName(DWORD pid) {
  std::wstring file = ExeFile(pid);
  if (file.size() > 4 && Lower(file.substr(file.size() - 4)) == L".exe") {
    file.resize(file.size() - 4);
  }
  return file;
}

struct ChildSearch {
  DWORD frame_pid;
  DWORD found;
};

BOOL CALLBACK FindHostedApp(HWND child, LPARAM param) {
  auto* search = reinterpret_cast<ChildSearch*>(param);
  DWORD pid = 0;
  GetWindowThreadProcessId(child, &pid);
  if (pid != search->frame_pid) {
    search->found = pid;
    return FALSE;
  }
  return TRUE;
}

// The process an app window belongs to. Store apps (Calculator, Settings)
// draw inside a frame owned by ApplicationFrameHost; this returns the app.
DWORD AppPidForWindow(HWND window) {
  if (!window) return 0;
  DWORD pid = 0;
  GetWindowThreadProcessId(window, &pid);
  if (Lower(ExeFile(pid)) == L"applicationframehost.exe") {
    ChildSearch search{pid, 0};
    EnumChildWindows(window, FindHostedApp, reinterpret_cast<LPARAM>(&search));
    if (search.found) return search.found;
  }
  return pid;
}

bool IsAppWindow(HWND window) {
  if (!IsWindowVisible(window) || GetWindow(window, GW_OWNER)) return false;
  if (GetWindowLongW(window, GWL_EXSTYLE) & WS_EX_TOOLWINDOW) return false;
  if (GetWindowTextLengthW(window) == 0) return false;
  BOOL cloaked = FALSE;
  DwmGetWindowAttribute(window, DWMWA_CLOAKED, &cloaked, sizeof(cloaked));
  return !cloaked;
}

BOOL CALLBACK CollectAppWindows(HWND window, LPARAM param) {
  if (IsAppWindow(window)) {
    reinterpret_cast<std::vector<HWND>*>(param)->push_back(window);
  }
  return TRUE;
}

// App windows, frontmost first.
std::vector<HWND> AppWindows() {
  std::vector<HWND> windows;
  EnumWindows(CollectAppWindows, reinterpret_cast<LPARAM>(&windows));
  return windows;
}

// The window to read or act on for [pid]: the foreground window if it is
// the app's, else its frontmost window.
HWND MainWindowFor(DWORD pid) {
  HWND foreground = GetForegroundWindow();
  if (foreground && AppPidForWindow(foreground) == pid) return foreground;
  for (HWND window : AppWindows()) {
    if (AppPidForWindow(window) == pid) return window;
  }
  return nullptr;
}

EncodableValue AppInfo(DWORD pid) {
  if (!pid) {
    return EncodableValue(EncodableMap{
        {EncodableValue("name"), EncodableValue("")},
        {EncodableValue("bundleId"), EncodableValue("")},
        {EncodableValue("pid"), EncodableValue(0)},
    });
  }
  bool self = pid == GetCurrentProcessId();
  return EncodableValue(EncodableMap{
      {EncodableValue("name"), EncodableValue(self ? "NextDesk" : Utf8(AppName(pid)))},
      {EncodableValue("bundleId"),
       EncodableValue(self ? std::string(kSelfBundleId) : Utf8(Lower(ExeFile(pid))))},
      {EncodableValue("pid"), EncodableValue(static_cast<int32_t>(pid))},
      {EncodableValue("frontmost"),
       EncodableValue(AppPidForWindow(GetForegroundWindow()) == pid)},
  });
}

// SetForegroundWindow only works for the app the user is in; borrowing the
// foreground thread's input state lets NextDesk hand focus back and forth.
void BringToFront(HWND window) {
  if (!window) return;
  if (IsIconic(window)) ShowWindow(window, SW_RESTORE);
  DWORD foreground = GetWindowThreadProcessId(GetForegroundWindow(), nullptr);
  DWORD self = GetCurrentThreadId();
  bool attached = foreground && foreground != self &&
                  AttachThreadInput(foreground, self, TRUE);
  SetForegroundWindow(window);
  BringWindowToTop(window);
  if (attached) AttachThreadInput(foreground, self, FALSE);
}

// Some controls take focus when pressed through UI Automation (classic
// buttons get a simulated click), which can bring their window forward. A
// background action must leave the user's window in front, so this puts
// [before] back if the foreground changes within a moment.
void KeepForeground(HWND before) {
  if (!before) return;
  for (int i = 0; i < 8; i++) {
    if (GetForegroundWindow() != before) {
      BringToFront(before);
      return;
    }
    Sleep(50);
  }
}

// ------------------------------------------------------------ user idle time

std::atomic<ULONGLONG> g_last_user_input{0};
HHOOK g_mouse_hook = nullptr;
HHOOK g_keyboard_hook = nullptr;

// Only real devices count: NextDesk's own (injected) input must not look
// like the user.
LRESULT CALLBACK MouseHook(int code, WPARAM wparam, LPARAM lparam) {
  if (code == HC_ACTION &&
      !(reinterpret_cast<MSLLHOOKSTRUCT*>(lparam)->flags & LLMHF_INJECTED)) {
    g_last_user_input = GetTickCount64();
  }
  return CallNextHookEx(nullptr, code, wparam, lparam);
}

LRESULT CALLBACK KeyboardHook(int code, WPARAM wparam, LPARAM lparam) {
  if (code == HC_ACTION &&
      !(reinterpret_cast<KBDLLHOOKSTRUCT*>(lparam)->flags & LLKHF_INJECTED)) {
    g_last_user_input = GetTickCount64();
  }
  return CallNextHookEx(nullptr, code, wparam, lparam);
}

// ------------------------------------------------------------- agent cursor

// A ring that briefly marks where an agent acted. Click-through, never
// takes focus.
class AgentCursor {
 public:
  void Show(int x, int y, UINT dpi) {
    if (!EnsureWindow()) return;
    size_ = static_cast<int>(44 * dpi / 96);
    if (size_ < 8) size_ = 44;
    Draw(dpi);
    POINT position{x - size_ / 2, y - size_ / 2};
    alpha_ = 255;
    Update(&position);
    SetWindowPos(window_, HWND_TOPMOST, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW);
    KillTimer(window_, kFadeTimer);
    SetTimer(window_, kHoldTimer, 700, nullptr);
  }

  ~AgentCursor() {
    if (window_) DestroyWindow(window_);
    if (bitmap_) DeleteObject(bitmap_);
    if (dc_) DeleteDC(dc_);
  }

 private:
  static constexpr UINT_PTR kHoldTimer = 1;
  static constexpr UINT_PTR kFadeTimer = 2;

  static LRESULT CALLBACK Proc(HWND window, UINT message, WPARAM wparam,
                               LPARAM lparam) {
    auto* self = reinterpret_cast<AgentCursor*>(
        GetWindowLongPtrW(window, GWLP_USERDATA));
    if (message == WM_TIMER && self) {
      if (wparam == kHoldTimer) {
        KillTimer(window, kHoldTimer);
        SetTimer(window, kFadeTimer, 30, nullptr);
      } else if (wparam == kFadeTimer) {
        self->alpha_ = std::max(0, self->alpha_ - 28);
        if (self->alpha_ == 0) {
          KillTimer(window, kFadeTimer);
          ShowWindow(window, SW_HIDE);
        } else {
          self->Update(nullptr);
        }
      }
      return 0;
    }
    if (message == WM_NCHITTEST) return HTTRANSPARENT;
    return DefWindowProcW(window, message, wparam, lparam);
  }

  bool EnsureWindow() {
    if (window_) return true;
    WNDCLASSW cls{};
    cls.lpfnWndProc = Proc;
    cls.hInstance = GetModuleHandleW(nullptr);
    cls.lpszClassName = L"NextDeskAgentCursor";
    RegisterClassW(&cls);
    window_ = CreateWindowExW(
        WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_TOPMOST | WS_EX_TOOLWINDOW |
            WS_EX_NOACTIVATE,
        cls.lpszClassName, L"", WS_POPUP, 0, 0, 1, 1, nullptr, nullptr,
        cls.hInstance, nullptr);
    if (!window_) return false;
    SetWindowLongPtrW(window_, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(this));
    return true;
  }

  // Premultiplied BGRA ring with a light fill, like the macOS one.
  void Draw(UINT dpi) {
    if (bitmap_) DeleteObject(bitmap_);
    if (!dc_) dc_ = CreateCompatibleDC(nullptr);
    BITMAPINFO info{};
    info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    info.bmiHeader.biWidth = size_;
    info.bmiHeader.biHeight = -size_;
    info.bmiHeader.biPlanes = 1;
    info.bmiHeader.biBitCount = 32;
    info.bmiHeader.biCompression = BI_RGB;
    void* bits = nullptr;
    bitmap_ = CreateDIBSection(dc_, &info, DIB_RGB_COLORS, &bits, nullptr, 0);
    if (!bitmap_) return;
    SelectObject(dc_, bitmap_);
    const float scale = static_cast<float>(dpi) / 96.0f;
    const float center = static_cast<float>(size_) / 2.0f;
    const float radius = center - 4 * scale;
    const float half_line = 2 * scale;
    auto* pixels = static_cast<uint32_t*>(bits);
    for (int y = 0; y < size_; y++) {
      for (int x = 0; x < size_; x++) {
        float d = std::hypot(static_cast<float>(x) + 0.5f - center,
                             static_cast<float>(y) + 0.5f - center);
        float ring = std::clamp(half_line + 0.5f - std::fabs(d - radius), 0.0f, 1.0f);
        float fill = std::clamp(radius - d + 0.5f, 0.0f, 1.0f);
        float a = std::max(ring * 0.95f, fill * 0.25f);
        auto channel = [a](float c) { return static_cast<uint32_t>(c * a * 255); };
        pixels[y * size_ + x] = (static_cast<uint32_t>(a * 255) << 24) |
                                (channel(0.33f) << 16) | (channel(0.62f) << 8) |
                                channel(0.98f);
      }
    }
  }

  void Update(POINT* position) {
    BLENDFUNCTION blend{AC_SRC_OVER, 0, static_cast<BYTE>(alpha_), AC_SRC_ALPHA};
    if (position) {
      SIZE size{size_, size_};
      POINT origin{0, 0};
      HDC screen = GetDC(nullptr);
      UpdateLayeredWindow(window_, screen, position, &size, dc_, &origin, 0,
                          &blend, ULW_ALPHA);
      ReleaseDC(nullptr, screen);
    } else {
      UpdateLayeredWindow(window_, nullptr, nullptr, nullptr, nullptr, nullptr,
                          0, &blend, ULW_ALPHA);
    }
  }

  HWND window_ = nullptr;
  HDC dc_ = nullptr;
  HBITMAP bitmap_ = nullptr;
  int size_ = 44;
  int alpha_ = 255;
};

AgentCursor& Cursor() {
  static AgentCursor cursor;
  return cursor;
}

// ------------------------------------------------------------ screen capture

// The primary display as top-down BGRA with opaque alpha. With per-monitor
// DPI awareness these are physical pixels, the same space as the mouse.
Reply CaptureScreen() {
  int width = GetSystemMetrics(SM_CXSCREEN);
  int height = GetSystemMetrics(SM_CYSCREEN);
  HDC screen = GetDC(nullptr);
  HDC memory = CreateCompatibleDC(screen);
  BITMAPINFO info{};
  info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  info.bmiHeader.biWidth = width;
  info.bmiHeader.biHeight = -height;
  info.bmiHeader.biPlanes = 1;
  info.bmiHeader.biBitCount = 32;
  info.bmiHeader.biCompression = BI_RGB;
  void* bits = nullptr;
  HBITMAP bitmap = CreateDIBSection(screen, &info, DIB_RGB_COLORS, &bits, nullptr, 0);
  Reply reply = Fail("capture_failed", "The screen could not be captured.");
  if (bitmap) {
    HGDIOBJ old = SelectObject(memory, bitmap);
    if (BitBlt(memory, 0, 0, width, height, screen, 0, 0, SRCCOPY | CAPTUREBLT)) {
      GdiFlush();
      std::vector<uint8_t> bytes(static_cast<uint8_t*>(bits),
                                 static_cast<uint8_t*>(bits) + width * height * 4);
      for (size_t i = 3; i < bytes.size(); i += 4) bytes[i] = 255;
      reply = Ok(EncodableValue(EncodableMap{
          {EncodableValue("width"), EncodableValue(width)},
          {EncodableValue("height"), EncodableValue(height)},
          {EncodableValue("bytes"), EncodableValue(std::move(bytes))},
      }));
    }
    SelectObject(memory, old);
    DeleteObject(bitmap);
  }
  DeleteDC(memory);
  ReleaseDC(nullptr, screen);
  return reply;
}

// ------------------------------------------------------------- UI Automation
// Everything here runs on the automation thread only.

ComPtr<IUIAutomation> g_uia;
std::map<DWORD, std::vector<ComPtr<IUIAutomationElement>>> g_elements;

IUIAutomation* Uia() {
  if (!g_uia) {
    CoCreateInstance(__uuidof(CUIAutomation), nullptr, CLSCTX_INPROC_SERVER,
                     IID_PPV_ARGS(&g_uia));
  }
  return g_uia.Get();
}

// Role names shared with macOS, so the element matcher works the same.
const char* RoleName(CONTROLTYPEID type) {
  switch (type) {
    case UIA_ButtonControlTypeId: return "Button";
    case UIA_CheckBoxControlTypeId: return "CheckBox";
    case UIA_ComboBoxControlTypeId: return "ComboBox";
    case UIA_EditControlTypeId: return "TextField";
    case UIA_DocumentControlTypeId: return "TextArea";
    case UIA_HyperlinkControlTypeId: return "Link";
    case UIA_ImageControlTypeId: return "Image";
    case UIA_ListItemControlTypeId: return "ListItem";
    case UIA_ListControlTypeId: return "List";
    case UIA_MenuControlTypeId: return "Menu";
    case UIA_MenuBarControlTypeId: return "MenuBar";
    case UIA_MenuItemControlTypeId: return "MenuItem";
    case UIA_RadioButtonControlTypeId: return "RadioButton";
    case UIA_SliderControlTypeId: return "Slider";
    case UIA_SpinnerControlTypeId: return "Incrementor";
    case UIA_SplitButtonControlTypeId: return "MenuButton";
    case UIA_TabControlTypeId: return "TabGroup";
    case UIA_TabItemControlTypeId: return "Tab";
    case UIA_TextControlTypeId: return "StaticText";
    case UIA_ToolBarControlTypeId: return "Toolbar";
    case UIA_TreeControlTypeId: return "Outline";
    case UIA_TreeItemControlTypeId: return "Row";
    case UIA_DataGridControlTypeId:
    case UIA_TableControlTypeId: return "Table";
    case UIA_DataItemControlTypeId: return "Cell";
    case UIA_HeaderItemControlTypeId: return "HeaderItem";
    case UIA_ProgressBarControlTypeId: return "ProgressIndicator";
    case UIA_ScrollBarControlTypeId: return "ScrollBar";
    case UIA_StatusBarControlTypeId: return "StatusBar";
    case UIA_TitleBarControlTypeId: return "TitleBar";
    case UIA_WindowControlTypeId: return "Window";
    case UIA_GroupControlTypeId:
    case UIA_PaneControlTypeId: return "Group";
    default: return "Unknown";
  }
}

bool TakesInput(CONTROLTYPEID type) {
  return type == UIA_EditControlTypeId || type == UIA_DocumentControlTypeId ||
         type == UIA_ComboBoxControlTypeId || type == UIA_SliderControlTypeId;
}

std::wstring CachedString(IUIAutomationElement* element, PROPERTYID property) {
  VARIANT value;
  VariantInit(&value);
  std::wstring out;
  if (SUCCEEDED(element->GetCachedPropertyValue(property, &value)) &&
      value.vt == VT_BSTR && value.bstrVal) {
    out.assign(value.bstrVal, SysStringLen(value.bstrVal));
  }
  VariantClear(&value);
  return out;
}

bool CachedBool(IUIAutomationElement* element, PROPERTYID property, bool fallback) {
  VARIANT value;
  VariantInit(&value);
  bool out = fallback;
  if (SUCCEEDED(element->GetCachedPropertyValue(property, &value)) &&
      value.vt == VT_BOOL) {
    out = value.boolVal != VARIANT_FALSE;
  }
  VariantClear(&value);
  return out;
}

// Labelled, on-screen elements of [pid]'s window (the foreground app when
// [pid] is 0), with ids that pressElement and insertText accept.
Reply ReadTree(DWORD pid, int max_elements) {
  IUIAutomation* uia = Uia();
  if (!uia) return Fail("no_automation", "UI Automation is not available.");
  HWND window = pid ? MainWindowFor(pid) : GetForegroundWindow();
  if (!pid) pid = AppPidForWindow(window);
  if (!window || !pid) {
    return Fail("no_window", "That app has no open window.");
  }

  ComPtr<IUIAutomationElement> root;
  if (FAILED(uia->ElementFromHandle(window, &root)) || !root) {
    return Fail("no_window", "The app's window could not be read.");
  }
  ComPtr<IUIAutomationCondition> control_view, on_screen, condition;
  uia->get_ControlViewCondition(&control_view);
  VARIANT not_offscreen;
  VariantInit(&not_offscreen);
  not_offscreen.vt = VT_BOOL;
  not_offscreen.boolVal = VARIANT_FALSE;
  uia->CreatePropertyCondition(UIA_IsOffscreenPropertyId, not_offscreen, &on_screen);
  uia->CreateAndCondition(control_view.Get(), on_screen.Get(), &condition);

  // One cross-process call for the whole tree instead of one per property.
  ComPtr<IUIAutomationCacheRequest> request;
  uia->CreateCacheRequest(&request);
  for (PROPERTYID property :
       {UIA_NamePropertyId, UIA_ControlTypePropertyId,
        UIA_BoundingRectanglePropertyId, UIA_HelpTextPropertyId,
        UIA_ValueValuePropertyId, UIA_IsEnabledPropertyId}) {
    request->AddProperty(property);
  }
  ComPtr<IUIAutomationElementArray> found;
  if (FAILED(root->FindAllBuildCache(TreeScope_Descendants, condition.Get(),
                                     request.Get(), &found)) ||
      !found) {
    return Fail("tree_failed", "The app's controls could not be read.");
  }

  int length = 0;
  found->get_Length(&length);
  EncodableList elements;
  std::vector<ComPtr<IUIAutomationElement>> refs;
  bool truncated = false;
  for (int i = 0; i < length; i++) {
    ComPtr<IUIAutomationElement> element;
    if (FAILED(found->GetElement(i, &element)) || !element) continue;
    CONTROLTYPEID type = 0;
    element->get_CachedControlType(&type);
    RECT rect{};
    element->get_CachedBoundingRectangle(&rect);
    int width = rect.right - rect.left;
    int height = rect.bottom - rect.top;
    if (width < 2 || height < 2) continue;

    BSTR name_value = nullptr;
    element->get_CachedName(&name_value);
    std::wstring label = Trim(TakeBstr(name_value));
    if (label.empty()) label = Trim(CachedString(element.Get(), UIA_HelpTextPropertyId));
    if (label.empty() && TakesInput(type)) {
      label = Trim(CachedString(element.Get(), UIA_ValueValuePropertyId));
    }
    if (label.empty() && !TakesInput(type)) continue;
    // Disabled unlabelled-looking text is usually decoration.
    if (type == UIA_TextControlTypeId &&
        !CachedBool(element.Get(), UIA_IsEnabledPropertyId, true)) {
      continue;
    }
    if (static_cast<int>(elements.size()) >= max_elements) {
      truncated = true;
      break;
    }
    if (label.size() > 120) label.resize(120);
    elements.push_back(EncodableValue(EncodableMap{
        {EncodableValue("id"), EncodableValue(static_cast<int32_t>(elements.size()))},
        {EncodableValue("role"), EncodableValue(RoleName(type))},
        {EncodableValue("label"), EncodableValue(Utf8(label))},
        {EncodableValue("x"), EncodableValue(static_cast<int32_t>(rect.left + width / 2))},
        {EncodableValue("y"), EncodableValue(static_cast<int32_t>(rect.top + height / 2))},
        {EncodableValue("width"), EncodableValue(width)},
        {EncodableValue("height"), EncodableValue(height)},
    }));
    refs.push_back(element);
  }
  g_elements[pid] = std::move(refs);

  wchar_t title[512] = L"";
  GetWindowTextW(window, title, static_cast<int>(std::size(title)));
  return Ok(EncodableValue(EncodableMap{
      {EncodableValue("app"), EncodableValue(Utf8(AppName(pid)))},
      {EncodableValue("pid"), EncodableValue(static_cast<int32_t>(pid))},
      {EncodableValue("window"), EncodableValue(Utf8(title))},
      {EncodableValue("elements"), EncodableValue(std::move(elements))},
      {EncodableValue("truncated"), EncodableValue(truncated)},
  }));
}

IUIAutomationElement* CachedElement(DWORD pid, int64_t id) {
  auto it = g_elements.find(pid);
  if (it == g_elements.end() || id < 0 ||
      id >= static_cast<int64_t>(it->second.size())) {
    return nullptr;
  }
  return it->second[static_cast<size_t>(id)].Get();
}

Reply StaleElement() {
  return Fail("stale_element",
              "That element is no longer known; read the app's UI tree again.");
}

// Presses [element] the way its control supports, without the mouse.
Reply Press(IUIAutomationElement* element, bool menu) {
  if (menu) {
    ComPtr<IUIAutomationElement3> element3;
    if (SUCCEEDED(element->QueryInterface(IID_PPV_ARGS(&element3))) &&
        SUCCEEDED(element3->ShowContextMenu())) {
      return Ok(EncodableValue(true));
    }
    return Fail("menu_unsupported",
                "This element has no context menu that opens in the background.");
  }
  ComPtr<IUIAutomationInvokePattern> invoke;
  if (SUCCEEDED(element->GetCurrentPatternAs(UIA_InvokePatternId, IID_PPV_ARGS(&invoke))) &&
      invoke && SUCCEEDED(invoke->Invoke())) {
    return Ok(EncodableValue(true));
  }
  ComPtr<IUIAutomationTogglePattern> toggle;
  if (SUCCEEDED(element->GetCurrentPatternAs(UIA_TogglePatternId, IID_PPV_ARGS(&toggle))) &&
      toggle && SUCCEEDED(toggle->Toggle())) {
    return Ok(EncodableValue(true));
  }
  ComPtr<IUIAutomationSelectionItemPattern> select;
  if (SUCCEEDED(element->GetCurrentPatternAs(UIA_SelectionItemPatternId, IID_PPV_ARGS(&select))) &&
      select && SUCCEEDED(select->Select())) {
    return Ok(EncodableValue(true));
  }
  ComPtr<IUIAutomationExpandCollapsePattern> expand;
  if (SUCCEEDED(element->GetCurrentPatternAs(UIA_ExpandCollapsePatternId, IID_PPV_ARGS(&expand))) &&
      expand) {
    ExpandCollapseState state = ExpandCollapseState_Collapsed;
    expand->get_CurrentExpandCollapseState(&state);
    HRESULT hr = state == ExpandCollapseState_Expanded ? expand->Collapse() : expand->Expand();
    if (SUCCEEDED(hr)) return Ok(EncodableValue(true));
  }
  ComPtr<IUIAutomationLegacyIAccessiblePattern> legacy;
  if (SUCCEEDED(element->GetCurrentPatternAs(UIA_LegacyIAccessiblePatternId, IID_PPV_ARGS(&legacy))) &&
      legacy && SUCCEEDED(legacy->DoDefaultAction())) {
    return Ok(EncodableValue(true));
  }
  return Fail("press_unsupported", "This element cannot be pressed in the background.");
}

bool IsEditWindow(HWND window) {
  wchar_t name[64] = L"";
  GetClassNameW(window, name, static_cast<int>(std::size(name)));
  return Lower(name).find(L"edit") != std::wstring::npos;
}

// Inserts [text] at the caret of a classic edit control (like typing), or
// appends it to the value of any other text control.
Reply Insert(DWORD pid, const std::wstring& text, bool has_id, int64_t id) {
  ComPtr<IUIAutomationElement> element;
  HWND target = nullptr;
  if (has_id) {
    element = CachedElement(pid, id);
    if (!element) return StaleElement();
    UIA_HWND handle = nullptr;
    element->get_CurrentNativeWindowHandle(&handle);
    target = static_cast<HWND>(handle);
  } else {
    HWND window = MainWindowFor(pid);
    if (!window) return Fail("no_window", "That app has no open window.");
    GUITHREADINFO thread{sizeof(GUITHREADINFO)};
    if (GetGUIThreadInfo(GetWindowThreadProcessId(window, nullptr), &thread)) {
      target = thread.hwndFocus;
    }
    if (!target || !IsEditWindow(target)) {
      return Fail("no_focus",
                  "No focused text field could be found in that app. Pass the "
                  "id of a text field from get_ui_tree.");
    }
  }
  if (target && IsEditWindow(target)) {
    DWORD_PTR ignored = 0;
    if (SendMessageTimeoutW(target, EM_REPLACESEL, TRUE,
                            reinterpret_cast<LPARAM>(text.c_str()),
                            SMTO_ABORTIFHUNG, 3000, &ignored)) {
      return Ok(EncodableValue("inserted"));
    }
  }
  if (element) {
    ComPtr<IUIAutomationValuePattern> value;
    if (SUCCEEDED(element->GetCurrentPatternAs(UIA_ValuePatternId, IID_PPV_ARGS(&value))) &&
        value) {
      BOOL read_only = TRUE;
      value->get_CurrentIsReadOnly(&read_only);
      if (!read_only) {
        BSTR current = nullptr;
        value->get_CurrentValue(&current);
        std::wstring next = TakeBstr(current) + text;
        BSTR updated = SysAllocStringLen(next.data(), static_cast<UINT>(next.size()));
        HRESULT hr = value->SetValue(updated);
        SysFreeString(updated);
        if (SUCCEEDED(hr)) return Ok(EncodableValue("appended"));
      }
    }
  }
  return Fail("not_editable", "That element does not accept text in the background.");
}

// ------------------------------------------------------------- background keys

bool IsExtendedKey(UINT key) {
  switch (key) {
    case VK_LEFT: case VK_RIGHT: case VK_UP: case VK_DOWN:
    case VK_HOME: case VK_END: case VK_PRIOR: case VK_NEXT:
    case VK_INSERT: case VK_DELETE: case VK_DIVIDE:
      return true;
    default:
      return false;
  }
}

// Posts key presses to the focused control of [pid]'s window. Modifiers
// cannot be held this way: Windows apps read them from the real keyboard.
Reply PostKeys(DWORD pid, const EncodableList& codes, int64_t flags,
               HWND element_window) {
  if (flags != 0) {
    return Fail("modifiers_unsupported",
                "Windows apps read Ctrl, Alt, Shift and Win from the real "
                "keyboard, so shortcuts cannot be sent in the background. "
                "Leave out \"app\" to press them for real.");
  }
  HWND window = MainWindowFor(pid);
  if (!window) return Fail("no_window", "That app has no open window.");
  HWND target = window;
  GUITHREADINFO thread{sizeof(GUITHREADINFO)};
  if (element_window) {
    target = element_window;
  } else if (GetGUIThreadInfo(GetWindowThreadProcessId(window, nullptr), &thread) &&
             thread.hwndFocus) {
    target = thread.hwndFocus;
  }
  for (const EncodableValue& value : codes) {
    UINT key = 0;
    if (auto i = std::get_if<int32_t>(&value)) key = static_cast<UINT>(*i);
    else if (auto l = std::get_if<int64_t>(&value)) key = static_cast<UINT>(*l);
    if (!key) continue;
    UINT scan = MapVirtualKeyW(key, MAPVK_VK_TO_VSC);
    LPARAM down = 1 | (static_cast<LPARAM>(scan) << 16) |
                  (IsExtendedKey(key) ? (1 << 24) : 0);
    LPARAM up = down | (static_cast<LPARAM>(1) << 30) | (static_cast<LPARAM>(1) << 31);
    PostMessageW(target, WM_KEYDOWN, key, down);
    Sleep(8);
    PostMessageW(target, WM_KEYUP, key, up);
    Sleep(8);
  }
  return Ok(EncodableValue(true));
}

// ------------------------------------------------------------ installed apps

// Programs in the Start menu (all users and this user), by the program name
// NextDesk uses for app rules. Runs on the automation thread (COM).
Reply InstalledApps() {
  std::set<std::wstring> seen;
  EncodableList apps;
  for (REFKNOWNFOLDERID folder : {FOLDERID_CommonPrograms, FOLDERID_Programs}) {
    PWSTR path = nullptr;
    if (FAILED(SHGetKnownFolderPath(folder, 0, nullptr, &path))) continue;
    std::filesystem::path root(path);
    CoTaskMemFree(path);
    std::error_code error;
    for (auto it = std::filesystem::recursive_directory_iterator(
             root, std::filesystem::directory_options::skip_permission_denied, error);
         it != std::filesystem::recursive_directory_iterator(); it.increment(error)) {
      if (error) break;
      const std::filesystem::path& file = it->path();
      if (Lower(file.extension().wstring()) != L".lnk") continue;
      std::wstring display = file.stem().wstring();
      if (Lower(display).find(L"uninstall") != std::wstring::npos) continue;
      ComPtr<IShellLinkW> link;
      ComPtr<IPersistFile> persist;
      if (FAILED(CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER,
                                  IID_PPV_ARGS(&link))) ||
          FAILED(link.As(&persist)) ||
          FAILED(persist->Load(file.c_str(), STGM_READ))) {
        continue;
      }
      wchar_t target[MAX_PATH] = L"";
      if (FAILED(link->GetPath(target, MAX_PATH, nullptr, SLGP_RAWPATH)) || !target[0]) continue;
      wchar_t expanded[MAX_PATH] = L"";
      ExpandEnvironmentStringsW(target, expanded, MAX_PATH);
      std::filesystem::path exe(expanded);
      if (Lower(exe.extension().wstring()) != L".exe") continue;
      std::wstring name = exe.stem().wstring();
      std::wstring key = Lower(name);
      if (key.find(L"uninst") != std::wstring::npos || seen.count(key)) continue;
      seen.insert(key);
      apps.push_back(EncodableValue(EncodableMap{
          {EncodableValue("name"), EncodableValue(Utf8(name))},
          {EncodableValue("bundleId"), EncodableValue(Utf8(Lower(exe.filename().wstring())))},
          {EncodableValue("displayName"), EncodableValue(Utf8(display))},
      }));
    }
  }
  return Ok(EncodableValue(std::move(apps)));
}

}  // namespace

// ------------------------------------------------------------------- bridge

NativeBridge::NativeBridge(flutter::BinaryMessenger* messenger, HWND window)
    : window_(window) {
  channel_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      messenger, "nextdesk/native", &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
        Handle(call, Result(std::move(result)));
      });
  automation_thread_ = std::thread([this] { AutomationLoop(); });

  // Ctrl+Alt+Shift+Period stops all control, from any app.
  RegisterHotKey(window_, kStopHotkeyId,
                 MOD_CONTROL | MOD_ALT | MOD_SHIFT | MOD_NOREPEAT, VK_OEM_PERIOD);
  g_mouse_hook = SetWindowsHookExW(WH_MOUSE_LL, MouseHook, GetModuleHandleW(nullptr), 0);
  g_keyboard_hook =
      SetWindowsHookExW(WH_KEYBOARD_LL, KeyboardHook, GetModuleHandleW(nullptr), 0);
}

NativeBridge::~NativeBridge() {
  UnregisterHotKey(window_, kStopHotkeyId);
  if (g_mouse_hook) UnhookWindowsHookEx(g_mouse_hook);
  if (g_keyboard_hook) UnhookWindowsHookEx(g_keyboard_hook);
  g_mouse_hook = g_keyboard_hook = nullptr;
  {
    std::lock_guard<std::mutex> lock(mutex_);
    stopping_ = true;
  }
  wake_.notify_all();
  if (automation_thread_.joinable()) automation_thread_.join();
}

bool NativeBridge::HandleMessage(UINT message, WPARAM wparam, LPARAM lparam) {
  if (message == kRunMessage) {
    auto* work = reinterpret_cast<std::function<void()>*>(lparam);
    (*work)();
    delete work;
    return true;
  }
  if (message == WM_HOTKEY && wparam == static_cast<WPARAM>(kStopHotkeyId)) {
    channel_->InvokeMethod("stopHotkey", nullptr);
    return true;
  }
  return false;
}

void NativeBridge::PostToPlatform(std::function<void()> work) {
  auto* boxed = new std::function<void()>(std::move(work));
  if (!PostMessageW(window_, kRunMessage, 0, reinterpret_cast<LPARAM>(boxed))) {
    delete boxed;
  }
}

void NativeBridge::RunOnAutomationThread(std::function<void()> work) {
  {
    std::lock_guard<std::mutex> lock(mutex_);
    tasks_.push(std::move(work));
  }
  wake_.notify_one();
}

void NativeBridge::AutomationLoop() {
  CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  while (true) {
    std::function<void()> work;
    {
      std::unique_lock<std::mutex> lock(mutex_);
      wake_.wait(lock, [this] { return stopping_ || !tasks_.empty(); });
      if (stopping_) break;
      work = std::move(tasks_.front());
      tasks_.pop();
    }
    work();
  }
  g_elements.clear();
  g_uia.Reset();
  CoUninitialize();
}

void NativeBridge::Handle(const flutter::MethodCall<EncodableValue>& call,
                          Result result) {
  const std::string& method = call.method_name();
  const EncodableMap* args = Args(call);
  auto deliver = [this, result](Reply reply) {
    PostToPlatform([result, reply] {
      if (reply.ok) {
        result->Success(reply.value);
      } else {
        result->Error(reply.code, reply.message);
      }
    });
  };
  auto answer = [result](const Reply& reply) {
    if (reply.ok) {
      result->Success(reply.value);
    } else {
      result->Error(reply.code, reply.message);
    }
  };

  if (method == "getScreenInfo") {
    result->Success(EncodableValue(EncodableMap{
        {EncodableValue("width"), EncodableValue(GetSystemMetrics(SM_CXSCREEN))},
        {EncodableValue("height"), EncodableValue(GetSystemMetrics(SM_CYSCREEN))},
        {EncodableValue("scale"), EncodableValue(static_cast<double>(GetDpiForWindow(window_)) / 96.0)},
    }));
  } else if (method == "checkPermissions") {
    // Windows needs no permission to read other apps or the screen.
    result->Success(EncodableValue(EncodableMap{
        {EncodableValue("accessibility"), EncodableValue(true)},
        {EncodableValue("screenRecording"), EncodableValue(true)},
    }));
  } else if (method == "requestAccessibility" || method == "requestScreenRecording") {
    result->Success(EncodableValue(true));
  } else if (method == "openPrivacySettings") {
    result->Success();
  } else if (method == "captureScreen") {
    answer(CaptureScreen());
  } else if (method == "keyboardTargets") {
    EncodableList targets;
    DWORD pid = AppPidForWindow(GetForegroundWindow());
    if (pid) targets.push_back(AppInfo(pid));
    result->Success(EncodableValue(std::move(targets)));
  } else if (method == "appAtPoint") {
    POINT point{static_cast<LONG>(IntArg(args, "x", 0)),
                static_cast<LONG>(IntArg(args, "y", 0))};
    HWND window = WindowFromPoint(point);
    result->Success(AppInfo(AppPidForWindow(window ? GetAncestor(window, GA_ROOT) : nullptr)));
  } else if (method == "activateApp") {
    BringToFront(MainWindowFor(static_cast<DWORD>(IntArg(args, "pid", 0))));
    result->Success();
  } else if (method == "activateSelf") {
    BringToFront(window_);
    result->Success();
  } else if (method == "hideSelf") {
    ShowWindow(window_, SW_MINIMIZE);
    result->Success();
  } else if (method == "findApp") {
    std::wstring query = Lower(Trim(Wide(StringArg(args, "name"))));
    DWORD exact = 0, partial = 0;
    for (HWND window : AppWindows()) {
      DWORD pid = AppPidForWindow(window);
      std::wstring name = Lower(AppName(pid));
      std::wstring file = Lower(ExeFile(pid));
      if (!exact && (name == query || file == query)) exact = pid;
      if (!partial && !query.empty() && name.find(query) != std::wstring::npos) partial = pid;
      if (!partial && !query.empty()) {
        wchar_t title[256] = L"";
        GetWindowTextW(window, title, static_cast<int>(std::size(title)));
        if (Lower(title).find(query) != std::wstring::npos) partial = pid;
      }
    }
    DWORD pid = exact ? exact : partial;
    result->Success(pid ? AppInfo(pid) : EncodableValue());
  } else if (method == "getUiTree") {
    DWORD pid = static_cast<DWORD>(IntArg(args, "pid", 0));
    int max_elements = static_cast<int>(IntArg(args, "maxElements", 300));
    RunOnAutomationThread([deliver, pid, max_elements] {
      deliver(ReadTree(pid, max_elements));
    });
  } else if (method == "pressElement") {
    DWORD pid = static_cast<DWORD>(IntArg(args, "pid", 0));
    int64_t id = IntArg(args, "id", -1);
    bool menu = BoolArg(args, "menu", false);
    RunOnAutomationThread([deliver, pid, id, menu] {
      IUIAutomationElement* element = CachedElement(pid, id);
      HWND before = GetForegroundWindow();
      Reply reply = element ? Press(element, menu) : StaleElement();
      KeepForeground(before);
      deliver(reply);
    });
  } else if (method == "insertText") {
    DWORD pid = static_cast<DWORD>(IntArg(args, "pid", 0));
    std::wstring text = Wide(StringArg(args, "text"));
    bool has_id = HasInt(args, "id");
    int64_t id = IntArg(args, "id", -1);
    RunOnAutomationThread([deliver, pid, text, has_id, id] {
      HWND before = GetForegroundWindow();
      Reply reply = Insert(pid, text, has_id, id);
      KeepForeground(before);
      deliver(reply);
    });
  } else if (method == "postKeys") {
    const EncodableValue* codes = Arg(args, "keyCodes");
    EncodableList list;
    if (auto l = codes ? std::get_if<EncodableList>(codes) : nullptr) list = *l;
    DWORD pid = static_cast<DWORD>(IntArg(args, "pid", 0));
    int64_t flags = IntArg(args, "flags", 0);
    bool has_id = HasInt(args, "id");
    int64_t id = IntArg(args, "id", -1);
    // The element's window comes from the automation thread's cache.
    RunOnAutomationThread([this, deliver, pid, list, flags, has_id, id] {
      HWND element_window = nullptr;
      if (has_id) {
        IUIAutomationElement* element = CachedElement(pid, id);
        if (!element) {
          deliver(StaleElement());
          return;
        }
        UIA_HWND handle = nullptr;
        element->get_CurrentNativeWindowHandle(&handle);
        element_window = static_cast<HWND>(handle);
        if (!element_window) element->SetFocus();
      }
      PostToPlatform([this, deliver, pid, list, flags, element_window] {
        deliver(PostKeys(pid, list, flags, element_window));
      });
    });
  } else if (method == "installedApps") {
    RunOnAutomationThread([deliver] { deliver(InstalledApps()); });
  } else if (method == "hidIdleSeconds") {
    ULONGLONG last = g_last_user_input.load();
    ULONGLONG now = GetTickCount64();
    result->Success(EncodableValue(static_cast<double>(last == 0 ? now : now - last) / 1000.0));
  } else if (method == "showAgentCursor") {
    Cursor().Show(static_cast<int>(IntArg(args, "x", 0)),
                  static_cast<int>(IntArg(args, "y", 0)),
                  GetDpiForWindow(window_));
    result->Success();
  } else {
    result->NotImplemented();
  }
}
