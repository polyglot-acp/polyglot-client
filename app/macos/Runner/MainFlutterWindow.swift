import ApplicationServices
import Cocoa
import FlutterMacOS

/// Borderless floating NSPanel that can accept keyboard focus for typing.
private final class QuickPromptPanel: NSPanel {
  var onEscapePressed: (() -> Void)?

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  override func cancelOperation(_ sender: Any?) {
    if let inputClient = firstResponder as? NSTextInputClient,
       inputClient.hasMarkedText() {
      return
    }
    onEscapePressed?()
  }

  override func keyDown(with event: NSEvent) {
    if event.keyCode == 53,
       event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
      if let inputClient = firstResponder as? NSTextInputClient,
         inputClient.hasMarkedText() {
        super.keyDown(with: event)
        return
      }
      onEscapePressed?()
      return
    }
    super.keyDown(with: event)
  }
}

/// Transparent NSView container adding native Finder file drag-and-drop on top
/// of the embedded FlutterViewController inside QuickPromptPanel.
private final class QuickPromptDropContainerView: NSView {
  var onDroppedFiles: (([String]) -> Void)?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    registerForDraggedTypes([.fileURL])
  }

  required init?(coder: NSCoder) {
    super.init(coder: coder)
    registerForDraggedTypes([.fileURL])
  }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    return .copy
  }

  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    guard
      let urls = sender.draggingPasteboard.readObjects(
        forClasses: [NSURL.self],
        options: [.urlReadingFileURLsOnly: true]
      ) as? [URL]
    else {
      return false
    }
    let paths = urls.map { $0.path }.filter { !$0.isEmpty }
    if !paths.isEmpty {
      onDroppedFiles?(paths)
      return true
    }
    return false
  }
}

/// Hosts a dedicated, frameless, transparent, always-on-top Quick-Prompt
/// NSPanel powered by a lightweight secondary FlutterEngine (`quickPromptMain`),
/// keeping the main Polyglot workbench window completely untouched.
final class QuickPromptHostController {
  private weak var mainWindow: NSWindow?
  private var mainChannel: FlutterMethodChannel?

  private var panel: QuickPromptPanel?
  private var panelEngine: FlutterEngine?
  private var panelViewController: FlutterViewController?
  private var panelChannel: FlutterMethodChannel?

  private var panelReady = false
  private var pendingShow = false
  private var isVisible = false
  private var logicalWidth: CGFloat = 640
  private var logicalHeight: CGFloat = 168
  private var latestStateJson: String = ""
  private var pendingAnchorRect: [CGFloat]?
  private var pendingInitialPaths: [String] = []
  private var localEscapeMonitor: Any?
  private var globalEscapeMonitor: Any?

  deinit {
    removeEscapeMonitors()
  }

  init(mainWindow: NSWindow, mainMessenger: FlutterBinaryMessenger) {
    self.mainWindow = mainWindow
    let channel = FlutterMethodChannel(
      name: "polyglot/quick_prompt_host",
      binaryMessenger: mainMessenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handleMainMethodCall(call, result: result)
    }
    self.mainChannel = channel
  }

  func tearDown() {
    removeEscapeMonitors()
    mainChannel?.setMethodCallHandler(nil)
    panelChannel?.setMethodCallHandler(nil)
    panel?.orderOut(nil)
    panel?.close()
    panel = nil
    panelViewController = nil
    panelEngine?.shutDownEngine()
    panelEngine = nil
    panelChannel = nil
    mainChannel = nil
    isVisible = false
    panelReady = false
    pendingShow = false
  }

  private func ensureCreated(width: CGFloat, height: CGFloat) -> Bool {
    if panel != nil && panelEngine != nil {
      return true
    }
    let clampedW = max(520, min(920, width))
    let clampedH = max(164, min(560, height))
    logicalWidth = clampedW
    logicalHeight = clampedH

    let engine = FlutterEngine(name: "polyglot_quick_prompt", project: nil)
    guard engine.run(withEntrypoint: "quickPromptMain") else {
      return false
    }
    let vc = FlutterViewController(engine: engine, nibName: nil, bundle: nil)
    // Required for Impeller Metal clear-alpha transparency behind rounded corners.
    vc.backgroundColor = .clear
    vc.view.wantsLayer = true
    vc.view.layer?.isOpaque = false
    vc.view.layer?.backgroundColor = NSColor.clear.cgColor

    let initialFrame = computeSpotlightFrame(width: clampedW, height: clampedH)
    let floatingPanel = QuickPromptPanel(
      contentRect: initialFrame,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    floatingPanel.isOpaque = false
    floatingPanel.backgroundColor = .clear
    floatingPanel.title = "Polyglot Quick Prompt"
    floatingPanel.hasShadow = true
    floatingPanel.level = .floating
    floatingPanel.hidesOnDeactivate = false
    floatingPanel.isReleasedWhenClosed = false
    floatingPanel.becomesKeyOnlyIfNeeded = false
    floatingPanel.onEscapePressed = { [weak self] in
      self?.hideNow()
    }
    floatingPanel.collectionBehavior = [
      .canJoinAllSpaces,
      .fullScreenAuxiliary,
      .transient,
    ]

    let container = QuickPromptDropContainerView(
      frame: NSRect(origin: .zero, size: initialFrame.size)
    )
    container.autoresizingMask = [.width, .height]
    vc.view.frame = container.bounds
    vc.view.autoresizingMask = [.width, .height]
    container.addSubview(vc.view)
    container.onDroppedFiles = { [weak self] paths in
      guard let self = self, self.panelReady else { return }
      self.panelChannel?.invokeMethod("onDroppedFiles", arguments: paths)
    }

    floatingPanel.contentView = container

    let channel = FlutterMethodChannel(
      name: "polyglot/quick_prompt_panel",
      binaryMessenger: engine.binaryMessenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handlePanelMethodCall(call, result: result)
    }

    self.panelEngine = engine
    self.panelViewController = vc
    self.panel = floatingPanel
    self.panelChannel = channel
    return true
  }

  private func computeSpotlightFrame(width: CGFloat, height: CGFloat) -> NSRect {
    if let rect = pendingAnchorRect, rect.count >= 4, rect[2] > 0, rect[3] > 0 {
      let ax = rect[0]
      let ay = rect[1]
      let aw = rect[2]
      let ah = rect[3]
      // Godot DisplayServer on macOS normalizes virtual desktop origin (0, 0) to
      // the top-left of the union bounding box of ALL screens, whereas AppKit
      // places (0, 0) at the bottom-left of the primary screen (left/upper displays
      // have negative minX or higher maxY). Re-anchor via the screen union box so
      // both single-monitor and multi-monitor layouts map 1:1.
      let screens = NSScreen.screens
      let unionMinX = screens.map { $0.frame.minX }.min() ?? 0
      let unionMaxY = screens.map { $0.frame.maxY }.max()
        ?? NSScreen.main?.frame.maxY
        ?? 1080
      let appKitX = unionMinX + ax
      let appKitTopY = unionMaxY - ay
      let appKitCenter = NSPoint(
        x: appKitX + aw * 0.5,
        y: unionMaxY - (ay + ah * 0.5)
      )
      let targetScreen =
        screens.first(where: { NSPointInRect(appKitCenter, $0.frame) })
        ?? NSScreen.main
        ?? screens.first
      if let screen = targetScreen {
        let work = screen.visibleFrame
        let anchorH = min(work.height, max(height, 470))
        let margin: CGFloat = 16
        let gap: CGFloat = 12
        let leftCandidate = appKitX - gap - width
        let rightCandidate = appKitX + aw + gap
        let x: CGFloat
        if leftCandidate >= work.minX + margin {
          x = leftCandidate
        } else if rightCandidate + width <= work.maxX - margin {
          x = rightCandidate
        } else {
          let maxX = max(work.minX, work.maxX - width - margin)
          let clamped = max(work.minX + margin, min(maxX, leftCandidate))
          x = clamped
        }
        let desiredTopY = appKitTopY - ah * 0.12
        let minTopY = min(work.maxY - margin, work.minY + anchorH)
        let topY = max(minTopY, min(work.maxY - margin, desiredTopY))
        let y = max(work.minY, topY - height)
        return NSRect(x: x, y: y, width: width, height: height)
      }
    }

    let mouse = NSEvent.mouseLocation
    let targetScreen =
      NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
      ?? NSScreen.main
      ?? NSScreen.screens.first
    guard let screen = targetScreen else {
      return NSRect(x: 200, y: 200, width: width, height: height)
    }
    let work = screen.visibleFrame
    let anchorH = min(work.height, max(height, 470))
    let x = work.origin.x + max(0, (work.width - width) / 2.0)
    // AppKit origin is bottom-left; keep top edge anchored ~34% down from top.
    let topOffset = max(24, (work.height - anchorH) * 0.34)
    let topY = work.maxY - topOffset
    let y = max(work.minY, topY - height)
    return NSRect(x: x, y: y, width: width, height: height)
  }

  private func showNow(width: CGFloat, height: CGFloat) {
    guard let floatingPanel = panel else { return }
    pendingShow = false
    logicalWidth = max(520, min(920, width))
    logicalHeight = max(164, min(560, height))

    let targetFrame = computeSpotlightFrame(
      width: logicalWidth,
      height: logicalHeight
    )
    floatingPanel.setFrame(targetFrame, display: true)
    // Make the non-activating panel key without calling NSApp.activate so the
    // main Polyglot workbench window is never yanked over other apps/Spaces.
    floatingPanel.orderFrontRegardless()
    floatingPanel.makeKeyAndOrderFront(nil)
    if let vc = panelViewController {
      floatingPanel.makeFirstResponder(vc.view)
    }
    isVisible = true
    installEscapeMonitors()
    if panelReady {
      panelChannel?.invokeMethod("onShown", arguments: nil)
      if !pendingInitialPaths.isEmpty {
        let paths = pendingInitialPaths
        pendingInitialPaths = []
        panelChannel?.invokeMethod("onDroppedFiles", arguments: paths)
      }
    }
  }

  private func hideNow() {
    removeEscapeMonitors()
    pendingShow = false
    let wasVisible = isVisible
    isVisible = false
    panel?.orderOut(nil)
    if wasVisible {
      mainChannel?.invokeMethod("onDismissed", arguments: nil)
    }
  }

  private func installEscapeMonitors() {
    removeEscapeMonitors()
    localEscapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
      [weak self] event in
      guard let self = self, self.isVisible else { return event }
      let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
      guard event.keyCode == 53, mods.isEmpty else { return event }
      if let inputClient = self.panel?.firstResponder as? NSTextInputClient,
         inputClient.hasMarkedText() {
        return event
      }
      self.hideNow()
      return nil
    }
    globalEscapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) {
      [weak self] event in
      let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
      guard event.keyCode == 53, mods.isEmpty else { return }
      DispatchQueue.main.async {
        guard let self = self, self.isVisible else { return }
        self.hideNow()
      }
    }
  }

  private func removeEscapeMonitors() {
    if let monitor = localEscapeMonitor {
      NSEvent.removeMonitor(monitor)
      localEscapeMonitor = nil
    }
    if let monitor = globalEscapeMonitor {
      NSEvent.removeMonitor(monitor)
      globalEscapeMonitor = nil
    }
  }

  private func resizeNow(width: CGFloat, height: CGFloat) {
    guard let floatingPanel = panel else { return }
    let clampedW = max(520, min(920, width))
    let clampedH = max(164, min(560, height))
    logicalWidth = clampedW
    logicalHeight = clampedH

    var frame = floatingPanel.frame
    if abs(frame.size.width - clampedW) < 4 && abs(frame.size.height - clampedH) < 4 {
      return
    }
    // Keep top edge anchored while expanding/shrinking downward.
    let topY = frame.maxY
    frame.size.width = clampedW
    frame.size.height = clampedH
    frame.origin.y = topY - clampedH
    floatingPanel.setFrame(frame, display: true, animate: false)
  }

  private func focusMainWindow() {
    hideNow()
    guard let main = mainWindow else { return }
    if main.isMiniaturized {
      main.deminiaturize(nil)
    }
    NSApp.activate(ignoringOtherApps: true)
    main.makeKeyAndOrderFront(nil)
  }

  private func handleMainMethodCall(
    _ call: FlutterMethodCall,
    result: @escaping FlutterResult
  ) {
    switch call.method {
    case "isSupported":
      result(true)
    case "isVisible":
      result(isVisible)
    case "prewarm":
      result(ensureCreated(width: logicalWidth, height: logicalHeight))
    case "show":
      let args = call.arguments as? [String: Any] ?? [:]
      let w = CGFloat((args["width"] as? NSNumber)?.doubleValue ?? 640)
      let h = CGFloat((args["height"] as? NSNumber)?.doubleValue ?? 168)
      let stateJson = args["stateJson"] as? String ?? ""
      if let rawAnchor = args["anchorRect"] as? [NSNumber], rawAnchor.count >= 4 {
        pendingAnchorRect = rawAnchor.prefix(4).map { CGFloat($0.doubleValue) }
      } else {
        pendingAnchorRect = nil
      }
      if let rawPaths = args["initialPaths"] as? [String] {
        pendingInitialPaths = rawPaths
          .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
          .filter { !$0.isEmpty }
      } else {
        pendingInitialPaths = []
      }
      guard ensureCreated(width: w, height: h) else {
        result(false)
        return
      }
      if !stateJson.isEmpty {
        latestStateJson = stateJson
        if panelReady {
          panelChannel?.invokeMethod("onState", arguments: stateJson)
        }
      }
      logicalWidth = max(520, min(920, w))
      logicalHeight = max(164, min(560, h))
      if panelReady {
        DispatchQueue.main.async { [weak self] in
          guard let self = self else { return }
          self.showNow(width: self.logicalWidth, height: self.logicalHeight)
        }
      } else {
        pendingShow = true
      }
      result(true)
    case "hide":
      DispatchQueue.main.async { [weak self] in
        self?.hideNow()
      }
      result(true)
    case "pushState":
      if let args = call.arguments as? [String: Any],
         let stateJson = args["stateJson"] as? String,
         !stateJson.isEmpty {
        latestStateJson = stateJson
        if panelReady {
          panelChannel?.invokeMethod("onState", arguments: stateJson)
        }
      }
      result(nil)
    case "resize":
      let args = call.arguments as? [String: Any] ?? [:]
      let w = CGFloat((args["width"] as? NSNumber)?.doubleValue ?? Double(logicalWidth))
      let h = CGFloat((args["height"] as? NSNumber)?.doubleValue ?? Double(logicalHeight))
      DispatchQueue.main.async { [weak self] in
        self?.resizeNow(width: w, height: h)
      }
      result(nil)
    case "focusMainWindow":
      DispatchQueue.main.async { [weak self] in
        self?.focusMainWindow()
      }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func handlePanelMethodCall(
    _ call: FlutterMethodCall,
    result: @escaping FlutterResult
  ) {
    switch call.method {
    case "ready":
      panelReady = true
      if !latestStateJson.isEmpty {
        panelChannel?.invokeMethod("onState", arguments: latestStateJson)
      }
      if pendingShow {
        DispatchQueue.main.async { [weak self] in
          guard let self = self else { return }
          self.showNow(width: self.logicalWidth, height: self.logicalHeight)
        }
      }
      result(true)
    case "resize":
      let args = call.arguments as? [String: Any] ?? [:]
      let w = CGFloat((args["width"] as? NSNumber)?.doubleValue ?? Double(logicalWidth))
      let h = CGFloat((args["height"] as? NSNumber)?.doubleValue ?? Double(logicalHeight))
      DispatchQueue.main.async { [weak self] in
        self?.resizeNow(width: w, height: h)
      }
      result(nil)
    case "startDrag":
      if let floatingPanel = panel, let event = NSApp.currentEvent {
        floatingPanel.performDrag(with: event)
      }
      result(nil)
    case "dismiss":
      DispatchQueue.main.async { [weak self] in
        self?.hideNow()
      }
      result(nil)
    case "expandToMain":
      DispatchQueue.main.async { [weak self] in
        self?.focusMainWindow()
      }
      mainChannel?.invokeMethod("onExpandToMain", arguments: call.arguments)
      result(nil)
    case "submit":
      mainChannel?.invokeMethod("onSubmit", arguments: call.arguments)
      result(nil)
    case "selectTarget":
      mainChannel?.invokeMethod("onSelectTarget", arguments: call.arguments)
      result(nil)
    case "selectAgent":
      mainChannel?.invokeMethod("onSelectAgent", arguments: call.arguments)
      result(nil)
    case "respondPermission":
      mainChannel?.invokeMethod("onRespondPermission", arguments: call.arguments)
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}

/// Zero-idle-CPU click-through screen border overlay shown only while Polyglot
/// Computer Use (`M4-K`) is actively executing an OS action.
final class ComputerUseOverlayController {
  private var channel: FlutterMethodChannel?
  private var overlayWindow: NSWindow?

  init(mainMessenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(
      name: "polyglot/cu_overlay",
      binaryMessenger: mainMessenger
    )
    ch.setMethodCallHandler { [weak self] call, result in
      self?.handleCall(call, result: result)
    }
    self.channel = ch
  }

  func tearDown() {
    channel?.setMethodCallHandler(nil)
    channel = nil
    overlayWindow?.orderOut(nil)
    overlayWindow?.close()
    overlayWindow = nil
  }

  private func handleCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "isSupported":
      result(true)
    case "show":
      let args = call.arguments as? [String: Any] ?? [:]
      let argb = (args["colorArgb"] as? NSNumber)?.uint64Value ?? 0xFFF06428
      DispatchQueue.main.async { [weak self] in
        self?.showOverlay(argb: argb)
      }
      result(true)
    case "hide":
      DispatchQueue.main.async { [weak self] in
        self?.overlayWindow?.orderOut(nil)
      }
      result(true)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func showOverlay(argb: UInt64) {
    guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
    let r = CGFloat((argb >> 16) & 0xFF) / 255.0
    let g = CGFloat((argb >> 8) & 0xFF) / 255.0
    let b = CGFloat(argb & 0xFF) / 255.0
    let borderColor = NSColor(srgbRed: r, green: g, blue: b, alpha: 0.9)

    let window: NSWindow
    if let existing = overlayWindow {
      window = existing
      window.setFrame(screen.frame, display: true)
    } else {
      window = NSWindow(
        contentRect: screen.frame,
        styleMask: [.borderless],
        backing: .buffered,
        defer: false
      )
      window.isOpaque = false
      window.backgroundColor = .clear
      window.title = "Polyglot Computer Use Guard"
      window.sharingType = .none
      window.ignoresMouseEvents = true
      window.hasShadow = false
      window.level = .statusBar
      window.isReleasedWhenClosed = false
      window.collectionBehavior = [
        .canJoinAllSpaces,
        .fullScreenAuxiliary,
        .stationary,
        .ignoresCycle,
      ]
      let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
      view.wantsLayer = true
      view.layer?.backgroundColor = NSColor.clear.cgColor
      view.layer?.borderWidth = 4
      view.layer?.cornerRadius = 6
      window.contentView = view
      overlayWindow = window
    }
    window.contentView?.layer?.borderColor = borderColor.cgColor
    window.orderFrontRegardless()
  }
}

/// In-process macOS TCC permission probe & explicit registration helper
/// (`AXIsProcessTrustedWithOptions`, `CGRequestScreenCaptureAccess`, and Finder
/// reveal) so `polyglot.app` appears cleanly in System Settings lists.
final class MacOsPermissionsController {
  private var channel: FlutterMethodChannel?

  init(mainMessenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(
      name: "polyglot/macos_permissions",
      binaryMessenger: mainMessenger
    )
    ch.setMethodCallHandler { [weak self] call, result in
      self?.handleCall(call, result: result)
    }
    self.channel = ch
  }

  func tearDown() {
    channel?.setMethodCallHandler(nil)
    channel = nil
  }

  private func handleCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "checkPermissions":
      let axTrusted = AXIsProcessTrusted()
      let screenGranted = CGPreflightScreenCaptureAccess()
      result([
        "accessibility": axTrusted,
        "screenRecording": screenGranted,
      ])
    case "requestAccessibility":
      DispatchQueue.main.async {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        result(trusted)
      }
    case "requestScreenRecording":
      DispatchQueue.main.async {
        let granted = CGRequestScreenCaptureAccess()
        result(granted)
      }
    case "revealAppInFinder":
      DispatchQueue.main.async {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        result(true)
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}

class MainFlutterWindow: NSWindow {
  private static let customTitleBarHeight: CGFloat = 40.0

  private var quickPromptHost: QuickPromptHostController?
  private var cuOverlay: ComputerUseOverlayController?
  private var macPermissions: MacOsPermissionsController?
  private var trafficLightObservers: [NSObjectProtocol] = []
  private var screenParametersObserver: NSObjectProtocol?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    if #available(macOS 11.0, *) {
      self.titlebarSeparatorStyle = .none
    }

    RegisterGeneratedPlugins(registry: flutterViewController)

    self.quickPromptHost = QuickPromptHostController(
      mainWindow: self,
      mainMessenger: flutterViewController.engine.binaryMessenger
    )
    self.cuOverlay = ComputerUseOverlayController(
      mainMessenger: flutterViewController.engine.binaryMessenger
    )
    self.macPermissions = MacOsPermissionsController(
      mainMessenger: flutterViewController.engine.binaryMessenger
    )

    installTrafficLightObservers()
    installScreenParametersObserver()
    DispatchQueue.main.async { [weak self] in
      self?.ensureOnVisibleScreen(bringToFront: false)
      self?.alignTrafficLights()
    }

    super.awakeFromNib()
  }

  override func restoreState(with coder: NSCoder) {
    super.restoreState(with: coder)
    DispatchQueue.main.async { [weak self] in
      self?.ensureOnVisibleScreen(bringToFront: false)
      self?.alignTrafficLights()
    }
  }

  override func layoutIfNeeded() {
    super.layoutIfNeeded()
    alignTrafficLights()
  }

  private func installTrafficLightObservers() {
    let center = NotificationCenter.default
    let names: [NSNotification.Name] = [
      NSWindow.didResizeNotification,
      NSWindow.didEndLiveResizeNotification,
      NSWindow.didBecomeKeyNotification,
      NSWindow.didResignKeyNotification,
      NSWindow.didExitFullScreenNotification,
    ]
    for name in names {
      let token = center.addObserver(
        forName: name,
        object: self,
        queue: .main
      ) { [weak self] _ in
        self?.alignTrafficLights()
      }
      trafficLightObservers.append(token)
    }
  }

  /// Vertically centers macOS close/minimize/zoom buttons inside Polyglot's
  /// 40px custom title bar (`PolyglotTitleBar.height`) so they align cleanly
  /// with the sidebar toggle and centered title.
  private func alignTrafficLights() {
    if styleMask.contains(.fullScreen) { return }
    guard
      let closeBtn = standardWindowButton(.closeButton),
      let miniBtn = standardWindowButton(.miniaturizeButton),
      let zoomBtn = standardWindowButton(.zoomButton),
      !closeBtn.isHidden,
      let titlebarView = closeBtn.superview,
      let titlebarContainer = titlebarView.superview
    else {
      return
    }

    let barHeight = Self.customTitleBarHeight
    if let themeFrame = titlebarContainer.superview {
      let targetY = themeFrame.isFlipped
        ? 0.0
        : (themeFrame.bounds.height - barHeight)
      var containerFrame = titlebarContainer.frame
      if abs(containerFrame.height - barHeight) > 0.5
        || abs(containerFrame.origin.y - targetY) > 0.5
      {
        containerFrame.size.height = barHeight
        containerFrame.origin.y = targetY
        titlebarContainer.frame = containerFrame
      }
    }

    var tbFrame = titlebarView.frame
    if abs(tbFrame.height - barHeight) > 0.5 || abs(tbFrame.origin.y) > 0.5 {
      tbFrame.size.height = barHeight
      tbFrame.origin.y = 0
      titlebarView.frame = tbFrame
    }

    let buttons = [closeBtn, miniBtn, zoomBtn]
    let leadingX: CGFloat = 14.0
    let spacing: CGFloat = 20.0
    for (idx, button) in buttons.enumerated() {
      let originX = leadingX + CGFloat(idx) * spacing
      let originY = ((barHeight - button.frame.height) / 2.0).rounded()
      if abs(button.frame.origin.x - originX) > 0.5
        || abs(button.frame.origin.y - originY) > 0.5
      {
        button.setFrameOrigin(NSPoint(x: originX, y: originY))
      }
    }
  }

  private func installScreenParametersObserver() {
    screenParametersObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      DispatchQueue.main.async { [weak self] in
        self?.ensureOnVisibleScreen(bringToFront: false)
        self?.alignTrafficLights()
      }
    }
  }

  /// Ensures this window sits visibly within a currently connected `NSScreen`
  /// (recovering windows stranded on an unplugged external display or restored
  /// off-screen by macOS state restoration).
  func ensureOnVisibleScreen(bringToFront: Bool) {
    if styleMask.contains(.fullScreen) {
      if bringToFront {
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
      }
      return
    }

    if isMiniaturized {
      guard bringToFront else { return }
      deminiaturize(nil)
    }

    let screens = NSScreen.screens
    if !screens.isEmpty {
      let current = frame
      let titleBarBand = NSRect(
        x: current.minX,
        y: current.maxY - Self.customTitleBarHeight,
        width: current.width,
        height: Self.customTitleBarHeight
      )
      let minVisibleWidth = min(120.0, current.width * 0.5)
      let minVisibleHeight = min(80.0, current.height * 0.5)

      let isAdequatelyVisible =
        current.width >= 200.0
        && current.height >= 200.0
        && screens.contains { screen in
          let visible = screen.visibleFrame
          let bodyOverlap = current.intersection(visible)
          let titleOverlap = titleBarBand.intersection(visible)
          return !bodyOverlap.isNull
            && bodyOverlap.width >= minVisibleWidth
            && bodyOverlap.height >= minVisibleHeight
            && !titleOverlap.isNull
            && titleOverlap.width >= min(80.0, current.width * 0.25)
            && titleOverlap.height >= 12.0
        }

      if !isAdequatelyVisible {
        let targetScreen = NSScreen.main ?? screens[0]
        let visible = targetScreen.visibleFrame
        let desiredW = current.width >= 200.0 ? current.width : 1200.0
        let desiredH = current.height >= 200.0 ? current.height : 780.0
        let clampedW = min(max(desiredW, minSize.width), visible.width)
        let clampedH = min(max(desiredH, minSize.height), visible.height)
        let centeredOrigin = NSPoint(
          x: (visible.minX + (visible.width - clampedW) / 2.0).rounded(),
          y: (visible.minY + (visible.height - clampedH) / 2.0).rounded()
        )
        let recoveredFrame = NSRect(
          origin: centeredOrigin,
          size: NSSize(width: clampedW.rounded(), height: clampedH.rounded())
        )
        setFrame(recoveredFrame, display: true, animate: false)
        alignTrafficLights()
      }
    }

    if bringToFront {
      if !isVisible {
        orderFrontRegardless()
      }
      NSApp.activate(ignoringOtherApps: true)
      makeKeyAndOrderFront(nil)
    }
  }

  override func close() {
    let center = NotificationCenter.default
    for token in trafficLightObservers {
      center.removeObserver(token)
    }
    trafficLightObservers.removeAll()
    if let screenObserver = screenParametersObserver {
      center.removeObserver(screenObserver)
      screenParametersObserver = nil
    }
    macPermissions?.tearDown()
    macPermissions = nil
    cuOverlay?.tearDown()
    cuOverlay = nil
    quickPromptHost?.tearDown()
    quickPromptHost = nil
    super.close()
  }
}
