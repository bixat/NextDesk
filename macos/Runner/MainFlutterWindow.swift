import ApplicationServices
import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var nativeBridge: NativeBridge?

  override func awakeFromNib() {
    migrateSandboxPreferences()
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    nativeBridge = NativeBridge(messenger: flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }

  /// Earlier versions ran in the App Sandbox, which keeps preferences inside
  /// the app's container. Copy them once so saved settings and API keys
  /// survive the move out of the sandbox.
  private func migrateSandboxPreferences() {
    let defaults = UserDefaults.standard
    let flag = "nextdesk.migratedSandboxPreferences"
    guard !defaults.bool(forKey: flag),
          let bundleId = Bundle.main.bundleIdentifier else { return }
    let containerPlist = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Containers/\(bundleId)/Data/Library/Preferences/\(bundleId).plist")
    if let old = NSDictionary(contentsOf: containerPlist) as? [String: Any] {
      for (key, value) in old where key.hasPrefix("flutter.") && defaults.object(forKey: key) == nil {
        defaults.set(value, forKey: key)
      }
    }
    defaults.set(true, forKey: flag)
  }
}


/// Native macOS services for NextDesk, exposed on the `nextdesk/native` channel:
/// screen geometry, permission checks and the accessibility tree of the
/// frontmost app.
///
/// All coordinates are global screen points with the origin at the top-left of
/// the primary display, the same space `CGEvent` (and so bixat_key_mouse) uses.
final class NativeBridge {
  private let channel: FlutterMethodChannel
  private let axQueue = DispatchQueue(label: "dev.bixat.nextdesk.ax", qos: .userInitiated)

  private var hotkeyMonitors: [Any] = []
  /// The elements of the last tree read for each app, by id, so background
  /// actions can act on them. Only touched on [axQueue].
  private var elementCache: [pid_t: [AXUIElement]] = [:]
  private lazy var agentCursor = AgentCursor()

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "nextdesk/native", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    installStopHotkey()
  }

  /// Control-Option-Command-Period stops all desktop control, from any app.
  /// Watching keys in other apps needs the Accessibility permission; without
  /// it the shortcut works only while NextDesk is in front.
  private func installStopHotkey() {
    let isStopShortcut: (NSEvent) -> Bool = { event in
      let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
      return event.keyCode == 47 && mods.contains([.control, .option, .command])
    }
    if let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
      if isStopShortcut(event) { self?.channel.invokeMethod("stopHotkey", arguments: nil) }
    }) {
      hotkeyMonitors.append(global)
    }
    if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
      if isStopShortcut(event) {
        self?.channel.invokeMethod("stopHotkey", arguments: nil)
        return nil
      }
      return event
    }) {
      hotkeyMonitors.append(local)
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "getScreenInfo":
      result(screenInfo())
    case "checkPermissions":
      result([
        "accessibility": AXIsProcessTrusted(),
        "screenRecording": CGPreflightScreenCaptureAccess(),
      ])
    case "requestAccessibility":
      let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
      result(AXIsProcessTrustedWithOptions(options))
    case "requestScreenRecording":
      result(CGRequestScreenCaptureAccess())
    case "openPrivacySettings":
      let pane = (call.arguments as? [String: Any])?["pane"] as? String ?? "Privacy_Accessibility"
      if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
        NSWorkspace.shared.open(url)
      }
      result(nil)
    case "keyboardTargets":
      // Where keystrokes may go. The frontmost app and the app with keyboard
      // focus can disagree for a moment (e.g. right after an app launches),
      // so report both and let the caller apply the stricter rule.
      var apps: [NSRunningApplication] = []
      if let front = NSWorkspace.shared.frontmostApplication { apps.append(front) }
      if AXIsProcessTrusted() {
        var focused: CFTypeRef?
        var pid: pid_t = 0
        if AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(),
                                         kAXFocusedApplicationAttribute as CFString,
                                         &focused) == .success,
           let focusedApp = focused,
           CFGetTypeID(focusedApp) == AXUIElementGetTypeID(),
           AXUIElementGetPid(focusedApp as! AXUIElement, &pid) == .success,
           let app = NSRunningApplication(processIdentifier: pid),
           !apps.contains(where: { $0.processIdentifier == pid }) {
          apps.append(app)
        }
      }
      result(apps.map { appInfo($0) })
    case "appAtPoint":
      // The app that owns the window under a screen point: where a click lands.
      let args = call.arguments as? [String: Any]
      let x = (args?["x"] as? NSNumber)?.floatValue ?? 0
      let y = (args?["y"] as? NSNumber)?.floatValue ?? 0
      var element: AXUIElement?
      var pid: pid_t = 0
      if AXIsProcessTrusted(),
         AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), x, y, &element) == .success,
         let element = element,
         AXUIElementGetPid(element, &pid) == .success {
        result(appInfo(NSRunningApplication(processIdentifier: pid)))
      } else {
        result(appInfo(NSWorkspace.shared.frontmostApplication))
      }
    case "activateApp":
      let pid = (call.arguments as? [String: Any])?["pid"] as? Int ?? 0
      let app = NSRunningApplication(processIdentifier: pid_t(pid))
      result(app?.activate(options: [.activateAllWindows]) ?? false)
    case "hideSelf":
      NSApp.hide(nil)
      result(true)
    case "activateSelf":
      NSApp.unhide(nil)
      NSApp.activate(ignoringOtherApps: true)
      NSApp.windows.first?.makeKeyAndOrderFront(nil)
      result(true)
    case "getUiTree":
      // The frontmost app, or the app with "pid" (works while it is behind
      // other windows).
      let args = call.arguments as? [String: Any]
      let maxElements = args?["maxElements"] as? Int ?? 300
      guard AXIsProcessTrusted() else {
        result(noAccessibility())
        return
      }
      let app: NSRunningApplication?
      if let pid = args?["pid"] as? Int, pid > 0 {
        app = NSRunningApplication(processIdentifier: pid_t(pid))
        if app == nil {
          result(FlutterError(code: "no_app", message: "That app is not running.", details: nil))
          return
        }
      } else {
        app = NSWorkspace.shared.frontmostApplication
      }
      axQueue.async {
        let (tree, refs) = AccessibilityReader(maxElements: maxElements).read(app)
        if let app = app { self.elementCache[app.processIdentifier] = refs }
        DispatchQueue.main.async { result(tree) }
      }
    case "findApp":
      // A running app with windows, by name or bundle id.
      let query = ((call.arguments as? [String: Any])?["name"] as? String ?? "")
        .trimmingCharacters(in: .whitespaces).lowercased()
      let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
      let match = apps.first { ($0.localizedName ?? "").lowercased() == query || ($0.bundleIdentifier ?? "").lowercased() == query }
        ?? apps.first { ($0.localizedName ?? "").lowercased().contains(query) && !query.isEmpty }
      result(match.map { appInfo($0) })
    case "pressElement":
      // Presses an element from the last tree read of its app, without
      // moving the pointer or bringing the app forward.
      let args = call.arguments as? [String: Any]
      let pid = pid_t(args?["pid"] as? Int ?? 0)
      let id = args?["id"] as? Int ?? -1
      let action = (args?["menu"] as? Bool ?? false) ? kAXShowMenuAction : kAXPressAction
      axQueue.async {
        let outcome: Any?
        if let element = self.cachedElement(pid, id) {
          let error = AXUIElementPerformAction(element, action as CFString)
          outcome = error == .success ? true : FlutterError(
            code: "ax_\(error.rawValue)",
            message: error == .actionUnsupported
              ? "This element cannot be pressed in the background."
              : "The app did not accept the action (AX error \(error.rawValue)).",
            details: nil)
        } else {
          outcome = self.staleElement()
        }
        DispatchQueue.main.async { result(outcome) }
      }
    case "insertText":
      // Inserts text at the caret of an element (or the app's focused
      // element) through the accessibility API: no keystrokes, no focus change.
      let args = call.arguments as? [String: Any]
      let pid = pid_t(args?["pid"] as? Int ?? 0)
      let text = args?["text"] as? String ?? ""
      let id = args?["id"] as? Int
      axQueue.async {
        let outcome: Any?
        var target: AXUIElement?
        if let id = id {
          target = self.cachedElement(pid, id)
        } else {
          var focused: CFTypeRef?
          let appElement = AXUIElementCreateApplication(pid)
          if AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
             let focused = focused, CFGetTypeID(focused) == AXUIElementGetTypeID() {
            target = (focused as! AXUIElement)
          }
        }
        if let element = target {
          outcome = Self.insert(text, into: element) ?? FlutterError(
            code: "not_editable",
            message: "That element does not accept text in the background.",
            details: nil)
        } else {
          outcome = id == nil
            ? FlutterError(code: "no_focus", message: "The app has no focused text field. Pass the id of a text field from get_ui_tree.", details: nil)
            : self.staleElement()
        }
        DispatchQueue.main.async { result(outcome) }
      }
    case "postKeys":
      // Sends key presses to one app only. Modifiers go in "flags".
      let args = call.arguments as? [String: Any]
      let pid = pid_t(args?["pid"] as? Int ?? 0)
      let codes = args?["keyCodes"] as? [Int] ?? []
      let flags = CGEventFlags(rawValue: UInt64(args?["flags"] as? Int ?? 0))
      // With "id", focus that element first (within its app only; the app
      // does not come forward).
      if let id = args?["id"] as? Int {
        var element: AXUIElement?
        axQueue.sync { element = self.cachedElement(pid, id) }
        guard let target = element else {
          result(staleElement())
          return
        }
        AXUIElementSetAttributeValue(target, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        usleep(30_000)
      }
      // A private source keeps the user's own modifier keys out of it.
      let source = CGEventSource(stateID: .privateState)
      for code in codes {
        for down in [true, false] {
          if let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down) {
            event.flags = flags
            event.postToPid(pid)
          }
          usleep(8_000)
        }
      }
      result(true)
    case "installedApps":
      // Apps in the usual folders, for picking an app in the rules list.
      DispatchQueue.global(qos: .userInitiated).async {
        let apps = Self.installedApps()
        DispatchQueue.main.async { result(apps) }
      }
    case "hidIdleSeconds":
      // Seconds since the user last touched a real mouse, trackpad or key.
      // Synthetic events do not count.
      result(CGEventSource.secondsSinceLastEventType(
        .hidSystemState, eventType: CGEventType(rawValue: ~0)!))
    case "showAgentCursor":
      let args = call.arguments as? [String: Any]
      agentCursor.show(
        x: (args?["x"] as? NSNumber)?.doubleValue ?? 0,
        y: (args?["y"] as? NSNumber)?.doubleValue ?? 0)
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static func installedApps() -> [[String: Any]] {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let folders = ["/Applications", "/Applications/Utilities", "/System/Applications",
                   "/System/Applications/Utilities", "\(home)/Applications"]
    var seen = Set<String>()
    var apps: [[String: Any]] = []
    for folder in folders {
      let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
      for file in names where file.hasSuffix(".app") {
        let bundle = Bundle(path: "\(folder)/\(file)")
        let bundleId = bundle?.bundleIdentifier ?? ""
        let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
          ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
          ?? String(file.dropLast(4))
        let key = bundleId.isEmpty ? name.lowercased() : bundleId.lowercased()
        guard !seen.contains(key) else { continue }
        seen.insert(key)
        apps.append(["name": name, "bundleId": bundleId, "displayName": String(file.dropLast(4))])
      }
    }
    return apps
  }

  private func noAccessibility() -> FlutterError {
    FlutterError(code: "no_accessibility",
                 message: "Accessibility permission is not granted to NextDesk.",
                 details: nil)
  }

  private func staleElement() -> FlutterError {
    FlutterError(code: "stale_element",
                 message: "That element is no longer known; read the app's UI tree again.",
                 details: nil)
  }

  private func cachedElement(_ pid: pid_t, _ id: Int) -> AXUIElement? {
    guard let refs = elementCache[pid], id >= 0, id < refs.count else { return nil }
    return refs[id]
  }

  /// Inserts [text] at the caret (replacing any selection), or appends it to
  /// the value. Returns how, or nil when the element does not take text.
  private static func insert(_ text: String, into element: AXUIElement) -> String? {
    var settable: DarwinBoolean = false
    if AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success,
       settable.boolValue,
       AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success {
      return "inserted"
    }
    if AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success,
       settable.boolValue {
      var current: CFTypeRef?
      AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &current)
      let value = ((current as? String) ?? "") + text
      if AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, value as CFString) == .success {
        return "appended"
      }
    }
    return nil
  }

  private func appInfo(_ app: NSRunningApplication?) -> [String: Any] {
    guard let app = app else { return ["name": "", "bundleId": "", "pid": 0] }
    return [
      "name": app.localizedName ?? "",
      "bundleId": app.bundleIdentifier ?? "",
      "pid": Int(app.processIdentifier),
      "frontmost": app.isActive,
    ]
  }

  private func screenInfo() -> [String: Any] {
    // The primary display (index 0) holds the global coordinate origin.
    guard let screen = NSScreen.screens.first else {
      return ["width": 0, "height": 0, "scale": 1.0]
    }
    return [
      "width": Int(screen.frame.width),
      "height": Int(screen.frame.height),
      "scale": Double(screen.backingScaleFactor),
    ]
  }
}

/// A ring that briefly marks where an agent acted, so the user can see it.
/// It never takes focus or mouse events.
private final class AgentCursor {
  private let size: CGFloat = 44
  private lazy var panel: NSPanel = {
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: size, height: size),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.ignoresMouseEvents = true
    panel.level = .screenSaver
    panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    panel.contentView = RingView(frame: NSRect(x: 0, y: 0, width: size, height: size))
    return panel
  }()
  private var hideWork: DispatchWorkItem?

  /// [x],[y] are global points with the origin at the top-left of the
  /// primary display.
  func show(x: Double, y: Double) {
    let height = NSScreen.screens.first?.frame.height ?? 0
    panel.setFrameOrigin(NSPoint(x: x - Double(size) / 2, y: Double(height) - y - Double(size) / 2))
    panel.alphaValue = 1
    panel.orderFrontRegardless()
    hideWork?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let panel = self?.panel else { return }
      NSAnimationContext.runAnimationGroup({ context in
        context.duration = 0.4
        panel.animator().alphaValue = 0
      }, completionHandler: { panel.orderOut(nil) })
    }
    hideWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: work)
  }

  private final class RingView: NSView {
    override func draw(_ dirtyRect: NSRect) {
      let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 4, dy: 4))
      ring.lineWidth = 4
      NSColor(red: 0.33, green: 0.62, blue: 0.98, alpha: 0.95).setStroke()
      ring.stroke()
      NSColor(red: 0.33, green: 0.62, blue: 0.98, alpha: 0.25).setFill()
      ring.fill()
    }
  }
}

/// Walks the accessibility tree of an application and returns a
/// flat list of visible, labelled or interactive elements.
private struct AccessibilityReader {
  let maxElements: Int
  private let maxDepth = 30

  private static let interactiveRoles: Set<String> = [
    "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton",
    "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXSlider",
    "AXLink", "AXMenuItem", "AXMenuBarItem", "AXTab", "AXTabGroup", "AXCell",
    "AXRow", "AXDisclosureTriangle", "AXIncrementor", "AXColorWell", "AXSwitch",
    "AXToolbarButton", "AXDockItem",
  ]

  /// Reads [app]'s focused window (or first windows) and menu bar. Returns
  /// the tree and the elements behind its ids.
  func read(_ app: NSRunningApplication?) -> ([String: Any], [AXUIElement]) {
    guard let app = app else {
      return (["app": "", "window": "", "elements": [], "truncated": false], [])
    }
    let appElement = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(appElement, 1.0)

    var roots: [AXUIElement] = []
    var windowTitle = ""
    if let window: AXUIElement = attribute(appElement, kAXFocusedWindowAttribute) {
      roots.append(window)
      windowTitle = attribute(window, kAXTitleAttribute) ?? ""
    } else if let windows: [AXUIElement] = attribute(appElement, kAXWindowsAttribute) {
      roots.append(contentsOf: windows.prefix(3))
    }
    if let menuBar: AXUIElement = attribute(appElement, kAXMenuBarAttribute) {
      roots.append(menuBar)
    }

    var elements: [[String: Any]] = []
    var refs: [AXUIElement] = []
    var truncated = false
    var queue: [(AXUIElement, Int)] = roots.map { ($0, 0) }
    var index = 0
    while index < queue.count {
      let (element, depth) = queue[index]
      index += 1
      if elements.count >= maxElements {
        truncated = true
        break
      }
      if let info = describe(element) {
        elements.append(info.merging(["id": elements.count]) { $1 })
        refs.append(element)
      }
      if depth < maxDepth, let children: [AXUIElement] = attribute(element, kAXChildrenAttribute) {
        // Collapsed menus have hidden children; skip their items.
        let role: String = attribute(element, kAXRoleAttribute) ?? ""
        if role == "AXMenu" && depth > 1 { continue }
        queue.append(contentsOf: children.map { ($0, depth + 1) })
      }
    }

    return ([
      "app": app.localizedName ?? "",
      "pid": Int(app.processIdentifier),
      "window": windowTitle,
      "elements": elements,
      "truncated": truncated,
    ], refs)
  }

  private func describe(_ element: AXUIElement) -> [String: Any]? {
    let role: String = attribute(element, kAXRoleAttribute) ?? ""
    let title: String = attribute(element, kAXTitleAttribute) ?? ""
    let description: String = attribute(element, kAXDescriptionAttribute) ?? ""
    let help: String = attribute(element, kAXHelpAttribute) ?? ""
    let value = stringValue(element)
    let label = [title, description, help, value]
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .first { !$0.isEmpty } ?? ""

    let interactive = Self.interactiveRoles.contains(role)
    guard interactive || !label.isEmpty else { return nil }
    guard let frame = frame(element), frame.width >= 2, frame.height >= 2 else { return nil }
    if let enabled: Bool = attribute(element, kAXEnabledAttribute), !enabled, label.isEmpty {
      return nil
    }

    return [
      "role": role.hasPrefix("AX") ? String(role.dropFirst(2)) : role,
      "label": String(label.prefix(120)),
      "x": Int(frame.midX.rounded()),
      "y": Int(frame.midY.rounded()),
      "width": Int(frame.width.rounded()),
      "height": Int(frame.height.rounded()),
    ]
  }

  private func stringValue(_ element: AXUIElement) -> String {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
          let string = value as? String else { return "" }
    return string
  }

  private func frame(_ element: AXUIElement) -> CGRect? {
    var positionRef: CFTypeRef?
    var sizeRef: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionRef) == .success,
          AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
          let positionValue = positionRef, let sizeValue = sizeRef,
          CFGetTypeID(positionValue) == AXValueGetTypeID(),
          CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
    var point = CGPoint.zero
    var size = CGSize.zero
    AXValueGetValue(positionValue as! AXValue, .cgPoint, &point)
    AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
    return CGRect(origin: point, size: size)
  }

  private func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value as? T
  }
}
