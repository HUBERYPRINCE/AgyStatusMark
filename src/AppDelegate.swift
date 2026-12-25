import Cocoa
import QuartzCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, StatusMarkStripDelegate {
  private enum PrefKeys {
    static let offsetX = "AgyStatusMark.offsetX"
    static let offsetY = "AgyStatusMark.offsetY"
  }

  private let windowTracker = WindowTracker()
  private let tooltipController = HoverTooltipController()
  private var stripPanel: NSPanel?
  private var stripView: StatusMarkStripView?

  private var pollTimer: Timer?
  private var geometryTimer: Timer?
  private var renderTimer: Timer?
  private var demoTimers: [DispatchWorkItem] = []

  private var bridgePort: Int?
  private var bridgeToken: String?
  private var startWithDemo: Bool = false
  private static let demoNotificationName = Notification.Name("com.hubery.agy-status-mark.playDemo")

  // State machine store: conversationId -> TrackedCircleItem
  private var trackedMap: [String: TrackedCircleItem] = [:]
  private var trackedOrder: [String] = []
  private var hasPrimedInitialSnapshot: Bool = false
  private var lastKnownActiveConvId: String? = nil
  private var lastKnownWindowTitle: String = ""
  private var lastWindowTitleProbe: CFTimeInterval = 0
  private var isDemoRunning: Bool = false

  private var userOffsetX: CGFloat {
    get { CGFloat(UserDefaults.standard.double(forKey: PrefKeys.offsetX)) }
    set {
      UserDefaults.standard.set(Double(newValue), forKey: PrefKeys.offsetX)
      syncPanelPosition()
    }
  }

  private var userOffsetY: CGFloat {
    get { CGFloat(UserDefaults.standard.double(forKey: PrefKeys.offsetY)) }
    set {
      UserDefaults.standard.set(Double(newValue), forKey: PrefKeys.offsetY)
      syncPanelPosition()
    }
  }

  func configureFromCLI() {
    let args = CommandLine.arguments
    var i = 1
    while i < args.count {
      switch args[i] {
      case "--bridge-port":
        if i + 1 < args.count, let p = Int(args[i + 1]) {
          bridgePort = p
          i += 1
        }
      case "--bridge-token":
        if i + 1 < args.count {
          bridgeToken = args[i + 1]
          i += 1
        }
      case "--demo":
        startWithDemo = true
      case "--trigger-demo":
        DistributedNotificationCenter.default().postNotificationName(
          Self.demoNotificationName,
          object: nil,
          userInfo: nil,
          deliverImmediately: true
        )
        exit(0)
      default:
        break
      }
      i += 1
    }
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    configureFromCLI()
    ensureSingleInstanceLock()
    ensureStripPanel()

    HUDLogger.log("app.launch pid=\(ProcessInfo.processInfo.processIdentifier) trusted=\(AXIsProcessTrusted()) bridgePort=\(bridgePort ?? -1)")

    windowTracker.onWindowGeometryChanged = { [weak self] in
      self?.syncPanelPosition()
    }

    DistributedNotificationCenter.default().addObserver(
      forName: Self.demoNotificationName,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor in
        self?.playDemoSequence()
      }
    }

    let wsCenter = NSWorkspace.shared.notificationCenter
    wsCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
      Task { @MainActor in self?.syncPanelPosition() }
    }
    wsCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
      Task { @MainActor in self?.syncPanelPosition() }
    }

    // Poll conversation state every 1.0s
    pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
      Task { @MainActor in
        self?.pollConversationsAndAdvanceLifecycle()
      }
    }
    RunLoop.main.add(pollTimer!, forMode: .common)

    // Lightweight window Z-order & position sync every 0.25s (plus instant AXObserver callbacks on drag)
    geometryTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
      Task { @MainActor in
        self?.syncPanelPosition()
      }
    }
    RunLoop.main.add(geometryTimer!, forMode: .common)

    pollConversationsAndAdvanceLifecycle()
    if startWithDemo {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
        self?.playDemoSequence()
      }
    }
  }

  func applicationWillTerminate(_ notification: Notification) {
    pollTimer?.invalidate()
    geometryTimer?.invalidate()
    renderTimer?.invalidate()
    windowTracker.teardownObserver()
    tooltipController.hide()
  }

  // MARK: - Single Instance PID Guard

  private func ensureSingleInstanceLock() {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let dir = "\(home)/.gemini/antigravity/plugin_data/agy-status-mark"
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let pidFile = "\(dir)/hud.pid"
    let myPID = ProcessInfo.processInfo.processIdentifier

    if let oldStr = try? String(contentsOfFile: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
       let oldPID = pid_t(oldStr),
       oldPID > 1,
       oldPID != myPID {
      if kill(oldPID, 0) == 0 {
        kill(oldPID, SIGTERM)
      }
    }
    try? "\(myPID)\n".write(toFile: pidFile, atomically: true, encoding: .utf8)
  }

  // MARK: - Strip Panel Management

  private func ensureStripPanel() {
    guard stripPanel == nil else { return }
    let view = StatusMarkStripView(frame: NSRect(x: 0, y: 0, width: StatusMarkStripView.stripWidth, height: 40))
    view.delegate = self

    let p = NSPanel(
      contentRect: view.frame,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = false
    p.ignoresMouseEvents = false
    p.level = .floating
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    p.hidesOnDeactivate = false
    p.isReleasedWhenClosed = false
    p.contentView = view

    self.stripPanel = p
    self.stripView = view
  }

  private func orderedActiveItems() -> [TrackedCircleItem] {
    trackedOrder.compactMap { trackedMap[$0] }
  }

  private func syncPanelPosition() {
    guard let panel = stripPanel, let view = stripView else { return }
    let items = orderedActiveItems()
    guard !items.isEmpty else {
      hideStripPanel()
      return
    }

    let size = StatusMarkStripView.fittingSize(itemCount: items.count)
    let myPID = ProcessInfo.processInfo.processIdentifier

    guard let resolved = windowTracker.resolveVisibleAnchor(
      hudSize: size,
      userOffsetX: userOffsetX,
      userOffsetY: userOffsetY,
      ownPID: myPID
    ) else {
      hideStripPanel()
      return
    }

    // Keep live active conversation title accurate even when the Aux Pane isn't open
    let nowMedia = CACurrentMediaTime()
    if !resolved.info.windowTitle.isEmpty {
      lastKnownWindowTitle = resolved.info.windowTitle
    } else if nowMedia - lastWindowTitleProbe > 1.0 {
      lastWindowTitleProbe = nowMedia
      if let axTitle = ConversationSwitcher.detectActiveConversationTitle(pid: resolved.info.pid) {
        lastKnownWindowTitle = axTitle
      }
    }

    let targetFrame = NSRect(origin: resolved.anchorPointAppKit, size: size)
    if view.frame.size != size {
      view.frame = NSRect(origin: .zero, size: size)
    }
    view.updateItems(items)

    if panel.frame != targetFrame {
      panel.setFrame(targetFrame, display: true)
    }
    if !panel.isVisible {
      panel.alphaValue = 1.0
      panel.orderFrontRegardless()
    }
    setRenderTimerRunning(true)
  }

  private func hideStripPanel() {
    tooltipController.hide()
    if let p = stripPanel, p.isVisible {
      p.orderOut(nil)
    }
    setRenderTimerRunning(false)
  }

  private func setRenderTimerRunning(_ running: Bool) {
    if running {
      guard renderTimer == nil else { return }
      // Silky 60fps Google 7-color ring animation ONLY while circles are visible (0% CPU when hidden)
      let t = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
        Task { @MainActor in
          self?.tickAnimationFrame()
        }
      }
      RunLoop.main.add(t, forMode: .common)
      renderTimer = t
    } else {
      renderTimer?.invalidate()
      renderTimer = nil
    }
  }

  private func tickAnimationFrame() {
    pruneFinishedRemovalsAndExpirations(now: Date())
    guard let view = stripView, let panel = stripPanel, panel.isVisible else { return }
    view.needsDisplay = true
  }

  // MARK: - Polling & Smart Retention State Machine

  private func pollConversationsAndAdvanceLifecycle() {
    if isDemoRunning {
      pruneFinishedRemovalsAndExpirations(now: Date())
      syncPanelPosition()
      return
    }

    if let port = bridgePort, port > 0 {
      var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/state")!)
      req.timeoutInterval = 0.85
      if let token = bridgeToken, !token.isEmpty {
        req.setValue(token, forHTTPHeaderField: "X-Bridge-Token")
      }
      URLSession.shared.dataTask(with: req) { [weak self] data, resp, _ in
        if let data = data,
           let http = resp as? HTTPURLResponse,
           http.statusCode == 200,
           let payload = try? JSONDecoder().decode(BridgePayloadDTO.self, from: data) {
          Task { @MainActor in
            self?.ingestSnapshot(conversations: payload.conversations, activeConversationId: payload.activeConversationId)
          }
        } else {
          let fallback = ReadOnlySummariesReader.fetchRecentTopLevelConversations(limit: 35)
          Task { @MainActor in
            self?.ingestSnapshot(conversations: fallback, activeConversationId: nil)
          }
        }
      }.resume()
    } else {
      let fallback = ReadOnlySummariesReader.fetchRecentTopLevelConversations(limit: 35)
      ingestSnapshot(conversations: fallback, activeConversationId: nil)
    }
  }

  private func ingestSnapshot(conversations: [LiveConversationDTO], activeConversationId: String?) {
    let now = Date()
    if let activeId = activeConversationId, !activeId.isEmpty {
      lastKnownActiveConvId = activeId
    }

    let isFirstLoad = !hasPrimedInitialSnapshot
    hasPrimedInitialSnapshot = true

    var seenIds = Set<String>()

    for dto in conversations {
      seenIds.insert(dto.id)
      let isCurrent = isConversationCurrentlyViewed(dto: dto)

      if dto.runState == "RUN_STATE_RUNNING" {
        if var existing = trackedMap[dto.id] {
          existing.title = dto.title
          existing.projectName = dto.projectName
          existing.isCurrentConversation = isCurrent
          if existing.phase != .running {
            existing.phase = .running
            existing.startedAt = now
            existing.phaseChangedAt = now
            existing.isRemoving = false
            existing.removeStartedAt = nil
          }
          trackedMap[dto.id] = existing
        } else {
          let item = TrackedCircleItem(
            id: dto.id,
            title: dto.title,
            projectName: dto.projectName,
            projectId: dto.projectId,
            phase: .running,
            startedAt: now,
            phaseChangedAt: now,
            appearedAt: now,
            isCurrentConversation: isCurrent
          )
          trackedMap[dto.id] = item
          trackedOrder.append(dto.id)
        }
      } else if dto.runState == "RUN_STATE_CANCELLING" {
        if var existing = trackedMap[dto.id], existing.phase == .running {
          existing.title = dto.title
          existing.projectName = dto.projectName
          existing.phase = .cancelled
          existing.phaseChangedAt = now
          trackedMap[dto.id] = existing
        }
      } else {
        // RUN_STATE_IDLE
        if isFirstLoad {
          continue
        }
        if var existing = trackedMap[dto.id] {
          existing.title = dto.title
          existing.projectName = dto.projectName
          existing.isCurrentConversation = isCurrent
          if existing.phase == .running {
            existing.phase = .completed
            existing.phaseChangedAt = now
          }
          trackedMap[dto.id] = existing
        }
      }
    }

    for id in trackedOrder where !seenIds.contains(id) {
      if var item = trackedMap[id], !item.isDemo, item.phase == .running {
        item.phase = .completed
        item.phaseChangedAt = now
        trackedMap[id] = item
      }
    }

    pruneFinishedRemovalsAndExpirations(now: now)
    syncPanelPosition()
  }

  private func isConversationCurrentlyViewed(dto: LiveConversationDTO) -> Bool {
    if dto.isCurrentInSidecar == true { return true }
    if let activeId = lastKnownActiveConvId, !activeId.isEmpty, activeId == dto.id {
      return true
    }
    if !lastKnownWindowTitle.isEmpty && !dto.title.isEmpty {
      let shortTitle = String(dto.title.prefix(12))
      if lastKnownWindowTitle.localizedCaseInsensitiveContains(dto.title) ||
         (shortTitle.count >= 6 && lastKnownWindowTitle.localizedCaseInsensitiveContains(shortTitle)) {
        return true
      }
    }
    return false
  }

  private func pruneFinishedRemovalsAndExpirations(now: Date) {
    var changed = false
    var idsToRemove: [String] = []

    for id in trackedOrder {
      guard var item = trackedMap[id] else { continue }

      if item.isRemoving {
        if let remStart = item.removeStartedAt, now.timeIntervalSince(remStart) >= 0.25 {
          idsToRemove.append(id)
          changed = true
        }
        continue
      }

      switch item.phase {
      case .running:
        break
      case .completed:
        let holdSeconds: TimeInterval = item.isCurrentConversation ? 2.5 : 60.0
        if now.timeIntervalSince(item.phaseChangedAt) >= holdSeconds {
          item.isRemoving = true
          item.removeStartedAt = now
          trackedMap[id] = item
          changed = true
        }
      case .cancelled:
        if now.timeIntervalSince(item.phaseChangedAt) >= 2.0 {
          item.isRemoving = true
          item.removeStartedAt = now
          trackedMap[id] = item
          changed = true
        }
      }
    }

    if !idsToRemove.isEmpty {
      for id in idsToRemove {
        trackedMap.removeValue(forKey: id)
      }
      trackedOrder.removeAll { idsToRemove.contains($0) }
    }

    if changed {
      stripView?.updateItems(orderedActiveItems())
      if trackedOrder.isEmpty {
        hideStripPanel()
      } else {
        syncPanelPosition()
      }
    }
  }

  // MARK: - Demo Preview Choreography (3 Parallel Google Rainbow Circles -> Checkmark -> Vanish)

  func playDemoSequence() {
    cancelDemoTimers()
    isDemoRunning = true
    let now = Date()

    let samples: [(String, String, String, Bool)] = [
      ("demo-1", "排钻编辑器", "修复 TIF 导出边缘留白", true),
      ("demo-2", "阿里国际站", "品牌创意素材自动上传巡检", false),
      ("demo-3", "LIFE OS", "整理每日 Etsy DIY 趋势简报", false),
    ]

    trackedMap.removeAll()
    trackedOrder.removeAll()

    for (idx, s) in samples.enumerated() {
      let item = TrackedCircleItem(
        id: s.0,
        title: s.2,
        projectName: s.1,
        projectId: s.0,
        phase: .running,
        startedAt: now.addingTimeInterval(-Double((idx + 1) * 28)),
        phaseChangedAt: now,
        appearedAt: now,
        isCurrentConversation: s.3,
        isDemo: true
      )
      trackedMap[s.0] = item
      trackedOrder.append(s.0)
    }
    syncPanelPosition()

    scheduleDemoStep(after: 3.2) { [weak self] in
      self?.completeDemoItem("demo-1", markCurrent: true)
    }
    scheduleDemoStep(after: 4.8) { [weak self] in
      self?.completeDemoItem("demo-2", markCurrent: true)
    }
    scheduleDemoStep(after: 6.2) { [weak self] in
      self?.completeDemoItem("demo-3", markCurrent: true)
    }
    scheduleDemoStep(after: 9.2) { [weak self] in
      guard let self = self else { return }
      self.isDemoRunning = false
      self.trackedMap = self.trackedMap.filter { !$0.value.isDemo }
      self.trackedOrder.removeAll { $0.hasPrefix("demo-") }
      self.pollConversationsAndAdvanceLifecycle()
    }
  }

  private func completeDemoItem(_ id: String, markCurrent: Bool) {
    guard var item = trackedMap[id] else { return }
    item.phase = .completed
    item.isCurrentConversation = markCurrent
    item.phaseChangedAt = Date()
    trackedMap[id] = item
    stripView?.updateItems(orderedActiveItems())
  }

  private func scheduleDemoStep(after seconds: TimeInterval, block: @escaping () -> Void) {
    let work = DispatchWorkItem(block: block)
    demoTimers.append(work)
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
  }

  private func cancelDemoTimers() {
    demoTimers.forEach { $0.cancel() }
    demoTimers.removeAll()
    isDemoRunning = false
  }

  // MARK: - StatusMarkStripDelegate (Hover, Left-Click Switch, Right-Click Menu)

  func stripDidHoverItem(_ item: TrackedCircleItem?, overflowItems: [TrackedCircleItem], slotScreenRect: CGRect) {
    tooltipController.show(item: item, overflowItems: overflowItems, slotScreenRect: slotScreenRect)
  }

  func stripDidLeftClickItem(_ item: TrackedCircleItem) {
    tooltipController.hide()
    let clickTime = Date()

    // Instant tactile press ripple feedback on click
    if var stored = trackedMap[item.id] {
      stored.pressedAt = clickTime
      trackedMap[item.id] = stored
      stripView?.updateItems(orderedActiveItems())
    }

    if !item.isDemo {
      let targetId = item.id
      ConversationSwitcher.activateAndSwitch(
        conversationId: targetId,
        title: item.title,
        projectName: item.projectName,
        bridgePort: bridgePort,
        bridgeToken: bridgeToken
      ) { [weak self] ok, reason in
        Task { @MainActor in
          guard let self = self else { return }
          if ok {
            self.lastKnownActiveConvId = targetId
            if var stored = self.trackedMap[targetId] {
              stored.isCurrentConversation = true
              stored.switchFailedAt = nil
              if stored.phase == .completed {
                stored.isRemoving = true
                stored.removeStartedAt = Date()
              }
              self.trackedMap[targetId] = stored
              self.stripView?.updateItems(self.orderedActiveItems())
            }
          } else {
            HUDLogger.log("ui.switch_failed id=\(targetId) reason=\(reason)")
            if var stored = self.trackedMap[targetId] {
              stored.switchFailedAt = Date()
              self.trackedMap[targetId] = stored
              self.stripView?.updateItems(self.orderedActiveItems())
            }
          }
        }
      }
    } else if var stored = trackedMap[item.id] {
      stored.isCurrentConversation = true
      if stored.phase == .completed {
        stored.isRemoving = true
        stored.removeStartedAt = Date()
      }
      trackedMap[item.id] = stored
      stripView?.updateItems(orderedActiveItems())
    }
  }

  func stripDidLeftClickOverflow(_ allItems: [TrackedCircleItem], event: NSEvent, in view: NSView) {
    tooltipController.hide()
    let menu = NSMenu(title: "运行中与近期完成对话")
    for item in allItems {
      let stateTag = (item.phase == .completed) ? "✓ " : "● "
      let elapsed = DurationFormatter.formatElapsed(since: item.startedAt)
      let menuItem = NSMenuItem(
        title: "\(stateTag)\(item.projectName) · \(item.title) (\(elapsed))",
        action: #selector(handleJumpMenuItem(_:)),
        keyEquivalent: ""
      )
      menuItem.target = self
      menuItem.representedObject = item.id
      menu.addItem(menuItem)
    }
    NSMenu.popUpContextMenu(menu, with: event, for: view)
  }

  func stripDidRightClick(event: NSEvent, in view: NSView) {
    tooltipController.hide()
    let menu = NSMenu(title: "Status Mark 控制")

    if !AXIsProcessTrusted() {
      let axWarn = NSMenuItem(
        title: "⚠️ 辅助功能未授权（点击打开系统设置）",
        action: #selector(handleOpenAccessibilitySettings),
        keyEquivalent: ""
      )
      axWarn.target = self
      menu.addItem(axWarn)
      menu.addItem(.separator())
    }

    let activeItems = orderedActiveItems()
    if !activeItems.isEmpty {
      let header = NSMenuItem(title: "当前追踪任务 (\(activeItems.count))", action: nil, keyEquivalent: "")
      header.isEnabled = false
      menu.addItem(header)

      for item in activeItems {
        let prefix = (item.phase == .completed) ? "✓ " : "↻ "
        let mi = NSMenuItem(
          title: "\(prefix)\(item.projectName) · \(item.title)",
          action: #selector(handleJumpMenuItem(_:)),
          keyEquivalent: ""
        )
        mi.target = self
        mi.representedObject = item.id
        menu.addItem(mi)
      }
      menu.addItem(.separator())
    }

    let clearItem = NSMenuItem(title: "清除所有已完成绿钩", action: #selector(handleClearCompleted), keyEquivalent: "")
    clearItem.target = self
    menu.addItem(clearItem)

    let demoItem = NSMenuItem(title: "播放七彩 Status-Mark 动效预览", action: #selector(handlePlayDemo), keyEquivalent: "")
    demoItem.target = self
    menu.addItem(demoItem)

    let posSubmenu = NSMenu(title: "位置微调")
    let offsetInfo = NSMenuItem(
      title: "当前偏移: X \(Int(userOffsetX))pt, Y \(Int(userOffsetY))pt",
      action: nil,
      keyEquivalent: ""
    )
    offsetInfo.isEnabled = false
    posSubmenu.addItem(offsetInfo)
    posSubmenu.addItem(.separator())

    let nudges: [(String, Selector)] = [
      ("← 向左移 4pt", #selector(nudgeLeft)),
      ("→ 向右移 4pt", #selector(nudgeRight)),
      ("↑ 向上移 6pt", #selector(nudgeUp)),
      ("↓ 向下移 6pt", #selector(nudgeDown)),
      ("重置默认位置", #selector(resetNudge)),
    ]
    for (label, sel) in nudges {
      let item = NSMenuItem(title: label, action: sel, keyEquivalent: "")
      item.target = self
      posSubmenu.addItem(item)
    }

    let posRoot = NSMenuItem(title: "位置微调", action: nil, keyEquivalent: "")
    posRoot.submenu = posSubmenu
    menu.addItem(posRoot)

    NSMenu.popUpContextMenu(menu, with: event, for: view)
  }

  @objc private func handleOpenAccessibilitySettings() {
    ConversationSwitcher.openAccessibilitySettings()
  }

  @objc private func handleJumpMenuItem(_ sender: NSMenuItem) {
    guard let id = sender.representedObject as? String,
          let item = trackedMap[id] else { return }
    stripDidLeftClickItem(item)
  }

  @objc private func handleClearCompleted() {
    let now = Date()
    for id in trackedOrder {
      if var item = trackedMap[id], item.phase != .running {
        item.isRemoving = true
        item.removeStartedAt = now
        trackedMap[id] = item
      }
    }
    stripView?.updateItems(orderedActiveItems())
  }

  @objc private func handlePlayDemo() {
    playDemoSequence()
  }

  @objc private func nudgeLeft()  { userOffsetX -= 4 }
  @objc private func nudgeRight() { userOffsetX += 4 }
  @objc private func nudgeUp()    { userOffsetY -= 6 }
  @objc private func nudgeDown()  { userOffsetY += 6 }
  @objc private func resetNudge() {
    userOffsetX = 0
    userOffsetY = 0
  }
}
