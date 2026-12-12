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
  private var dismissedCompletedTimestamps: [String: Double] = [:] // convId -> updateTimeMs when dismissed
  private var hasPrimedInitialSnapshot: Bool = false
  private var lastKnownActiveConvId: String? = nil
  private var lastKnownWindowTitle: String = ""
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
      // Terminate previous HUD binary gracefully so no two HUD strips ever stack
      if kill(oldPID, 0) == 0 {
        kill(oldPID, SIGTERM)
      }
    }
    try? "\(myPID)\n".write(toFile: pidFile, atomically: true, encoding: .utf8)
  }

  // MARK: - Strip Panel Management

  private func ensureStripPanel() {
    guard stripPanel == nil else { return }
    let view = StatusMarkStripView(frame: NSRect(x: 0, y: 0, width: StatusMarkStripView.stripWidth, height: 36))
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

    if !resolved.info.windowTitle.isEmpty {
      lastKnownWindowTitle = resolved.info.windowTitle
    }

    let targetFrame = NSRect(origin: resolved.anchorPointAppKit, size: size)
    view.frame = NSRect(origin: .zero, size: size)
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
      // 30fps smooth CoreGraphics redraw only when circles are actually on screen
      let t = Timer.scheduledTimer(withTimeInterval: 1.0 / 32.0, repeats: true) { [weak self] _ in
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
      URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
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
        // Clear any prior dismissal once a conversation starts a new run
        dismissedCompletedTimestamps.removeValue(forKey: dto.id)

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
          // Estimate start time: if first load, use recent updateTime or now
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
          // On cold startup, don't show old historical idle conversations as newly completed checkmarks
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

    // Any previously running item missing from snapshot -> mark completed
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
      if lastKnownWindowTitle.localizedCaseInsensitiveContains(dto.title) {
        return true
      }
    }
    return false
  }

  /// Enforces Smart Retention (智能停留):
  /// - Currently viewed conversation in `.completed` -> holds emerald ✓ for 2.5s, then shrinks & disappears.
  /// - Background conversation in `.completed` -> holds emerald ✓ up to 60s (or until user clicks to switch / clears).
  /// - `.cancelled` -> holds amber — for 2.0s, then shrinks & disappears.
  private func pruneFinishedRemovalsAndExpirations(now: Date) {
    var changed = false
    var idsToRemove: [String] = []

    for id in trackedOrder {
      guard var item = trackedMap[id] else { continue }

      if item.isRemoving {
        if let remStart = item.removeStartedAt, now.timeIntervalSince(remStart) >= 0.23 {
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

  // MARK: - Demo Preview Choreography (3 Parallel Circles -> Checkmark -> Vanish)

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

    // Stagger completions so the user sees spinning arcs morphing into emerald ✓ and sliding out
    scheduleDemoStep(after: 2.4) { [weak self] in
      self?.completeDemoItem("demo-1", markCurrent: true)
    }
    scheduleDemoStep(after: 4.0) { [weak self] in
      self?.completeDemoItem("demo-2", markCurrent: true)
    }
    scheduleDemoStep(after: 5.5) { [weak self] in
      self?.completeDemoItem("demo-3", markCurrent: true)
    }
    scheduleDemoStep(after: 8.6) { [weak self] in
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
    if !item.isDemo {
      ConversationSwitcher.activateAndSwitch(
        conversationId: item.id,
        title: item.title,
        projectName: item.projectName,
        bridgePort: bridgePort,
        bridgeToken: bridgeToken
      )
      lastKnownActiveConvId = item.id
    }

    // If this was a background completed checkmark waiting for inspection, dismiss smoothly upon click
    if var stored = trackedMap[item.id] {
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

    let demoItem = NSMenuItem(title: "播放 Status-Mark 动效预览", action: #selector(handlePlayDemo), keyEquivalent: "")
    demoItem.target = self
    menu.addItem(demoItem)

    // Position Fine-Tuning Submenu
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
      ("← 向左移 8pt", #selector(nudgeLeft)),
      ("→ 向右移 8pt", #selector(nudgeRight)),
      ("↑ 向上移 2pt", #selector(nudgeUp)),
      ("↓ 向下移 2pt", #selector(nudgeDown)),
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
