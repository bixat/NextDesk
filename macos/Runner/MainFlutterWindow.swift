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
      let args = call.arguments as? [String: Any]
      let maxElements = args?["maxElements"] as? Int ?? 300
      guard AXIsProcessTrusted() else {
        result(FlutterError(
          code: "no_accessibility",
          message: "Accessibility permission is not granted to NextDesk.",
          details: nil))
        return
      }
      axQueue.async {
        let tree = AccessibilityReader(maxElements: maxElements).readFrontmostApp()
        DispatchQueue.main.async { result(tree) }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func appInfo(_ app: NSRunningApplication?) -> [String: Any] {
    guard let app = app else { return ["name": "", "bundleId": "", "pid": 0] }
    return [
      "name": app.localizedName ?? "",
      "bundleId": app.bundleIdentifier ?? "",
      "pid": Int(app.processIdentifier),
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

/// Walks the accessibility tree of the frontmost application and returns a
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

  func readFrontmostApp() -> [String: Any] {
    guard let app = NSWorkspace.shared.frontmostApplication else {
      return ["app": "", "window": "", "elements": [], "truncated": false]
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
      }
      if depth < maxDepth, let children: [AXUIElement] = attribute(element, kAXChildrenAttribute) {
        // Collapsed menus have hidden children; skip their items.
        let role: String = attribute(element, kAXRoleAttribute) ?? ""
        if role == "AXMenu" && depth > 1 { continue }
        queue.append(contentsOf: children.map { ($0, depth + 1) })
      }
    }

    return [
      "app": app.localizedName ?? "",
      "window": windowTitle,
      "elements": elements,
      "truncated": truncated,
    ]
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
