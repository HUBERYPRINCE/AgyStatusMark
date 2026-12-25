import ApplicationServices
import Cocoa

/// Switches Antigravity to the target conversation using documented, compliant paths:
/// 1. Notifies the official Plugin Sidecar bridge (`/api/focus`) with TTL protection.
/// 2. Brings the Antigravity macOS window to front and uses public macOS Accessibility (`AXUIElement`):
///    - Primary: Exact `conversationId` match against `AXURL` (`.../c/<uuid>`) inside `AXGroup(desc: "Sidebar")`,
///      handling both scrolled-above (`relY < 0`) and scrolled-below (`height == 0`) virtualized links.
///    - Auto-expands collapsed sidebar via `AXButton(desc: "Toggle Sidebar")`.
///    - Wait-and-verify choreography: scrolls hidden/0px links into view, waits for Chromium layout flush,
///      executes `AXPress`, verifies `AXWindow` title updated, and retries once if unchanged.
///    - Fallback: If the target conversation is outside the rendered sidebar slice, safely opens
///      `AXButton(desc: "Search Conversations")`, verifies the search input role before typing, and selects the hit.
@MainActor
enum ConversationSwitcher {
  private static var lastSwitchTime: CFTimeInterval = 0
  private static var lastSwitchConvId: String = ""
  private static var activeSwitchGeneration: UInt64 = 0

  static func activateAndSwitch(
    conversationId: String,
    title: String,
    projectName: String,
    bridgePort: Int?,
    bridgeToken: String?,
    onResult: ((Bool, String) -> Void)? = nil
  ) {
    let now = CACurrentMediaTime()
    // Debounce accidental double-fire on the same conversation within 250ms
    if conversationId == lastSwitchConvId && (now - lastSwitchTime) < 0.25 {
      return
    }
    lastSwitchTime = now
    lastSwitchConvId = conversationId
    activeSwitchGeneration &+= 1
    let myGen = activeSwitchGeneration

    HUDLogger.log("switch.start id=\(conversationId) title=[\(title)] proj=[\(projectName)]")

    // 1. Official Sidecar bridge event (with server-side TTL so stale clicks never hijack later)
    if let port = bridgePort, port > 0 {
      var comps = URLComponents(string: "http://127.0.0.1:\(port)/api/focus")
      comps?.queryItems = [URLQueryItem(name: "conversationId", value: conversationId)]
      if let url = comps?.url {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 1.0
        if let token = bridgeToken, !token.isEmpty {
          req.setValue(token, forHTTPHeaderField: "X-Bridge-Token")
        }
        URLSession.shared.dataTask(with: req).resume()
      }
    }

    // 2. Activate Antigravity window
    let apps = NSWorkspace.shared.runningApplications.filter {
      $0.bundleIdentifier == WindowTracker.targetBundleID && !$0.isTerminated
    }
    guard let app = apps.first else {
      HUDLogger.log("switch.fail reason=antigravity_not_running")
      onResult?(false, "antigravity_not_running")
      return
    }
    app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])

    // 3. Public macOS Accessibility tree navigation
    guard AXIsProcessTrusted() else {
      HUDLogger.log("switch.fail reason=accessibility_not_trusted")
      let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
      _ = AXIsProcessTrustedWithOptions(opts)
      onResult?(false, "accessibility_not_trusted")
      return
    }

    let pid = app.processIdentifier
    let appElem = AXUIElementCreateApplication(pid)
    _ = AXUIElementSetAttributeValue(appElem, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    _ = AXUIElementSetAttributeValue(appElem, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)

    let initialWindowTitle = detectActiveConversationTitle(pid: pid) ?? ""

    attemptDirectSidebarSwitch(
      appElem: appElem,
      pid: pid,
      conversationId: conversationId,
      title: title,
      initialWindowTitle: initialWindowTitle,
      gen: myGen,
      allowExpandSidebar: true,
      allowSearchFallback: true,
      onResult: onResult
    )
  }

  /// Opens macOS System Settings straight to Privacy & Security -> Accessibility.
  static func openAccessibilitySettings() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
      NSWorkspace.shared.open(url)
    }
  }

  /// Reads the currently active conversation title from Antigravity's main/focused window title.
  static func detectActiveConversationTitle(pid: pid_t) -> String? {
    guard AXIsProcessTrusted() else { return nil }
    let appElem = AXUIElementCreateApplication(pid)
    var winRef: CFTypeRef?
    guard AXUIElementCopyAttributeValue(appElem, kAXMainWindowAttribute as CFString, &winRef) == .success ||
          AXUIElementCopyAttributeValue(appElem, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
          let winObj = winRef else {
      return nil
    }
    let winElem = winObj as! AXUIElement
    if let winTitle = axString(winElem, kAXTitleAttribute as CFString),
       !winTitle.isEmpty,
       winTitle != "Antigravity" {
      return winTitle
    }
    return nil
  }

  // MARK: - Core Switch State Machine

  private static func attemptDirectSidebarSwitch(
    appElem: AXUIElement,
    pid: pid_t,
    conversationId: String,
    title: String,
    initialWindowTitle: String,
    gen: UInt64,
    allowExpandSidebar: Bool,
    allowSearchFallback: Bool,
    onResult: ((Bool, String) -> Void)?
  ) {
    guard gen == activeSwitchGeneration else { return }

    var windowsRef: CFTypeRef?
    guard AXUIElementCopyAttributeValue(appElem, kAXWindowsAttribute as CFString, &windowsRef) == .success,
          let windows = windowsRef as? [AXUIElement],
          !windows.isEmpty else {
      HUDLogger.log("switch.retry reason=no_ax_windows")
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
        guard gen == activeSwitchGeneration else { return }
        var retryWinsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElem, kAXWindowsAttribute as CFString, &retryWinsRef) == .success,
              let retryWins = retryWinsRef as? [AXUIElement],
              !retryWins.isEmpty else {
          HUDLogger.log("switch.fail reason=no_ax_windows_after_retry")
          onResult?(false, "no_ax_windows")
          return
        }
        attemptDirectSidebarSwitch(
          appElem: appElem,
          pid: pid,
          conversationId: conversationId,
          title: title,
          initialWindowTitle: initialWindowTitle,
          gen: gen,
          allowExpandSidebar: allowExpandSidebar,
          allowSearchFallback: allowSearchFallback,
          onResult: onResult
        )
      }
      return
    }

    var sawAnySidebar = false
    var firstWin: AXUIElement? = nil

    for win in windows {
      if firstWin == nil { firstWin = win }
      guard let winFrame = axFrame(of: win) else { continue }
      guard let sidebar = findSidebarGroup(in: win, winOrigin: winFrame.origin) else { continue }
      sawAnySidebar = true

      if let match = findConversationLink(in: sidebar, conversationId: conversationId, title: title) {
        HUDLogger.log("switch.hit method=\(match.matchKind) url=[\(match.url)]")
        _ = AXUIElementPerformAction(win, kAXRaiseAction as CFString)
        pressLinkWithScrollAndVerify(
          link: match.element,
          win: win,
          winFrame: winFrame,
          pid: pid,
          sidebar: sidebar,
          conversationId: conversationId,
          title: title,
          initialWindowTitle: initialWindowTitle,
          gen: gen,
          allowRetry: true,
          onResult: onResult
        )
        return
      }
    }

    // Sidebar was collapsed — expand it via exact "Toggle Sidebar" button and re-search
    if !sawAnySidebar && allowExpandSidebar, let win = firstWin, let winFrame = axFrame(of: win) {
      if let toggleBtn = findTitlebarButton(in: win, winOrigin: winFrame.origin, matchingDesc: "Toggle Sidebar") {
        HUDLogger.log("switch.expand_sidebar")
        _ = AXUIElementPerformAction(toggleBtn, kAXPressAction as CFString)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) {
          attemptDirectSidebarSwitch(
            appElem: appElem,
            pid: pid,
            conversationId: conversationId,
            title: title,
            initialWindowTitle: initialWindowTitle,
            gen: gen,
            allowExpandSidebar: false,
            allowSearchFallback: allowSearchFallback,
            onResult: onResult
          )
        }
        return
      }
    }

    // Sidebar is open, but target conversation isn't in the rendered sidebar slice -> try Search Conversations modal
    if allowSearchFallback, let win = firstWin, let winFrame = axFrame(of: win) {
      HUDLogger.log("switch.sidebar_miss id=\(conversationId) trying_search_modal")
      trySearchConversationsFallback(
        win: win,
        winFrame: winFrame,
        pid: pid,
        conversationId: conversationId,
        title: title,
        gen: gen,
        onResult: onResult
      )
      return
    }

    HUDLogger.log("switch.fail reason=not_found id=\(conversationId)")
    onResult?(false, "not_found")
  }

  private static func pressLinkWithScrollAndVerify(
    link: AXUIElement,
    win: AXUIElement,
    winFrame: CGRect,
    pid: pid_t,
    sidebar: AXUIElement,
    conversationId: String,
    title: String,
    initialWindowTitle: String,
    gen: UInt64,
    allowRetry: Bool,
    onResult: ((Bool, String) -> Void)?
  ) {
    let linkFrame = axFrame(of: link)
    let isOffscreenOrCollapsed: Bool
    if let lf = linkFrame {
      isOffscreenOrCollapsed = lf.height < 4 || lf.minY < winFrame.minY + 34 || lf.maxY > winFrame.maxY - 10
    } else {
      isOffscreenOrCollapsed = true
    }

    let executePress: () -> Void = {
      guard gen == activeSwitchGeneration else { return }
      let err = AXUIElementPerformAction(link, kAXPressAction as CFString)
      if err != .success {
        if let p = axParent(of: link) {
          _ = AXUIElementPerformAction(p, kAXPressAction as CFString)
        }
      }
      HUDLogger.log("switch.press err=\(err.rawValue) offscreen=\(isOffscreenOrCollapsed)")

      // Verify after short layout settle; if window title didn't update (and target isn't already active), retry once
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.20) {
        guard gen == activeSwitchGeneration else { return }
        let afterTitle = detectActiveConversationTitle(pid: pid) ?? ""
        let targetAlreadyMatchesTitle = !title.isEmpty && afterTitle.localizedCaseInsensitiveContains(String(title.prefix(12)))
        let windowChanged = !afterTitle.isEmpty && afterTitle != initialWindowTitle

        if windowChanged || targetAlreadyMatchesTitle || !allowRetry {
          HUDLogger.log("switch.done changed=\(windowChanged) matched=\(targetAlreadyMatchesTitle) after=[\(afterTitle)]")
          onResult?(true, windowChanged ? "switched" : "pressed")
          return
        }

        // Retry once by re-finding fresh AXLink reference (Chromium may have replaced node during scroll)
        HUDLogger.log("switch.verify_retry id=\(conversationId)")
        if let freshWinFrame = axFrame(of: win),
           let freshSidebar = findSidebarGroup(in: win, winOrigin: freshWinFrame.origin),
           let freshMatch = findConversationLink(in: freshSidebar, conversationId: conversationId, title: title) {
          _ = AXUIElementPerformAction(freshMatch.element, "AXScrollToVisible" as CFString)
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            guard gen == activeSwitchGeneration else { return }
            let retryErr = AXUIElementPerformAction(freshMatch.element, kAXPressAction as CFString)
            HUDLogger.log("switch.retry_press err=\(retryErr.rawValue)")
            onResult?(retryErr == .success, retryErr == .success ? "retried" : "retry_failed")
          }
        } else {
          trySearchConversationsFallback(
            win: win,
            winFrame: winFrame,
            pid: pid,
            conversationId: conversationId,
            title: title,
            gen: gen,
            onResult: onResult
          )
        }
      }
    }

    if isOffscreenOrCollapsed {
      // CRITICAL FIX: Wait for Chromium layout flush after AXScrollToVisible before firing AXPress
      // on height==0 / scrolled-out virtualized links!
      _ = AXUIElementPerformAction(link, "AXScrollToVisible" as CFString)
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.085) {
        Task { @MainActor in
          executePress()
        }
      }
    } else {
      executePress()
    }
  }

  // MARK: - Search Conversations Modal Fallback (Only When Target Missing From Sidebar)

  private static func trySearchConversationsFallback(
    win: AXUIElement,
    winFrame: CGRect,
    pid: pid_t,
    conversationId: String,
    title: String,
    gen: UInt64,
    onResult: ((Bool, String) -> Void)?
  ) {
    guard gen == activeSwitchGeneration else { return }
    let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanTitle.isEmpty,
          let searchBtn = findTitlebarButton(in: win, winOrigin: winFrame.origin, matchingDesc: "Search Conversations") else {
      HUDLogger.log("switch.search_unavailable id=\(conversationId)")
      onResult?(false, "search_unavailable")
      return
    }

    _ = AXUIElementPerformAction(win, kAXRaiseAction as CFString)
    let pressErr = AXUIElementPerformAction(searchBtn, kAXPressAction as CFString)
    if pressErr != .success {
      HUDLogger.log("switch.search_btn_failed err=\(pressErr.rawValue)")
      onResult?(false, "search_btn_failed")
      return
    }

    DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
      guard gen == activeSwitchGeneration else { return }
      // SAFETY FENCE: Only populate value if we verify a genuine Search AXTextField opened (never touch chat composer!)
      guard let searchField = findSearchTextField(in: win) else {
        HUDLogger.log("switch.search_field_not_found")
        onResult?(false, "search_field_not_found")
        return
      }

      let query = String(cleanTitle.prefix(24))
      _ = AXUIElementSetAttributeValue(searchField, kAXValueAttribute as CFString, query as CFTypeRef)

      DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
        guard gen == activeSwitchGeneration else { return }
        if let hit = findSearchModalMatch(in: win, conversationId: conversationId, title: cleanTitle) {
          HUDLogger.log("switch.search_hit id=\(conversationId)")
          _ = AXUIElementPerformAction(hit, kAXPressAction as CFString)
          onResult?(true, "search_switched")
        } else {
          HUDLogger.log("switch.search_no_match id=\(conversationId) query=[\(query)]")
          onResult?(false, "search_no_match")
        }
      }
    }
  }

  private static func findSearchTextField(in win: AXUIElement) -> AXUIElement? {
    var stack: [(AXUIElement, Int)] = [(win, 0)]
    var visited = 0
    while !stack.isEmpty && visited < 2200 {
      let (elem, depth) = stack.removeLast()
      visited += 1
      if depth > 35 { continue }

      let role = axString(elem, kAXRoleAttribute as CFString) ?? ""
      if role == kAXTextFieldRole as String {
        let desc = (axString(elem, kAXDescriptionAttribute as CFString) ?? "").lowercased()
        let placeholder = (axString(elem, "AXPlaceholderValue" as CFString) ?? "").lowercased()
        let title = (axString(elem, kAXTitleAttribute as CFString) ?? "").lowercased()
        if desc.contains("search") || placeholder.contains("search") || title.contains("search") {
          return elem
        }
      }

      if let children = axChildren(of: elem) {
        for c in children.reversed() {
          stack.append((c, depth + 1))
        }
      }
    }
    return nil
  }

  private static func findSearchModalMatch(
    in win: AXUIElement,
    conversationId: String,
    title: String
  ) -> AXUIElement? {
    let lowerId = conversationId.lowercased()
    let lowerTitle = title.lowercased()
    let shortPrefix = String(lowerTitle.prefix(16))

    var stack: [(AXUIElement, Int)] = [(win, 0)]
    var visited = 0
    var titleFallback: AXUIElement? = nil

    while !stack.isEmpty && visited < 2600 {
      let (elem, depth) = stack.removeLast()
      visited += 1
      if depth > 38 { continue }

      let role = axString(elem, kAXRoleAttribute as CFString) ?? ""
      if role == "AXLink" || role == kAXButtonRole as String || role == "AXMenuItem" {
        if let url = axURLString(of: elem),
           let extracted = extractConversationId(from: url),
           extracted.lowercased() == lowerId {
          return elem
        }
        let desc = (axString(elem, kAXDescriptionAttribute as CFString) ?? "").lowercased()
        let ttl = (axString(elem, kAXTitleAttribute as CFString) ?? "").lowercased()
        if titleFallback == nil && (!desc.isEmpty || !ttl.isEmpty) {
          let isConversationRow = (role == "AXLink") || desc.contains(lowerTitle) || ttl.contains(lowerTitle)
          if isConversationRow &&
              !desc.contains("archive") &&
              !desc.contains("search conversations") &&
              (desc.contains(lowerTitle) || ttl.contains(lowerTitle) ||
               (shortPrefix.count >= 8 && (desc.contains(shortPrefix) || ttl.contains(shortPrefix)))) {
            titleFallback = elem
          }
        }
      }

      if let children = axChildren(of: elem) {
        for c in children.reversed() {
          stack.append((c, depth + 1))
        }
      }
    }
    return titleFallback
  }

  // MARK: - Scoped Sidebar Queries

  private struct LinkMatch {
    let element: AXUIElement
    let url: String
    let matchKind: String // "url_id" | "title_exact" | "title_prefix"
  }

  private static func findSidebarGroup(in win: AXUIElement, winOrigin: CGPoint) -> AXUIElement? {
    var stack: [(AXUIElement, Int)] = [(win, 0)]
    var visited = 0

    while !stack.isEmpty && visited < 1200 {
      let (elem, depth) = stack.removeLast()
      visited += 1
      if depth > 24 { continue }

      if let frame = axFrame(of: elem), frame.minX > winOrigin.x + 420 {
        continue
      }

      let role = axString(elem, kAXRoleAttribute as CFString) ?? ""
      if role == kAXGroupRole as String {
        let desc = axString(elem, kAXDescriptionAttribute as CFString) ?? ""
        if desc == "Sidebar" {
          return elem
        }
      }

      if let children = axChildren(of: elem) {
        for c in children.reversed() {
          stack.append((c, depth + 1))
        }
      }
    }
    return nil
  }

  /// Scans ALL `AXLink` nodes inside `Sidebar` regardless of vertical scroll position or 0px clipped height.
  private static func findConversationLink(
    in sidebar: AXUIElement,
    conversationId: String,
    title: String
  ) -> LinkMatch? {
    let targetId = conversationId.lowercased()
    let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let prefix = String(cleanTitle.prefix(18))

    var stack: [(AXUIElement, Int)] = [(sidebar, 0)]
    var visited = 0
    var exactTitleHit: LinkMatch? = nil
    var prefixTitleHit: LinkMatch? = nil

    while !stack.isEmpty && visited < 4000 {
      let (elem, depth) = stack.removeLast()
      visited += 1
      if depth > 26 { continue }

      let role = axString(elem, kAXRoleAttribute as CFString) ?? ""
      if role == "AXLink" {
        let urlStr = axURLString(of: elem) ?? ""
        // 1. Primary: Exact conversationId match from kAXURLAttribute (`.../c/<uuid>`)
        if let extractedId = extractConversationId(from: urlStr), extractedId.lowercased() == targetId {
          return LinkMatch(element: elem, url: urlStr, matchKind: "url_id")
        }

        // 2. Fallback: Title match ONLY on genuine conversation links (`/c/...`), never nav links
        if !cleanTitle.isEmpty && urlStr.contains("/c/") {
          let desc = (axString(elem, kAXDescriptionAttribute as CFString) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
          let ttl = (axString(elem, kAXTitleAttribute as CFString) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
          let label = !desc.isEmpty ? desc : ttl
          if !label.isEmpty {
            if label == cleanTitle && exactTitleHit == nil {
              exactTitleHit = LinkMatch(element: elem, url: urlStr, matchKind: "title_exact")
            } else if prefixTitleHit == nil && (
              label.contains(cleanTitle) ||
              (cleanTitle.contains(label) && label.count >= 10) ||
              (prefix.count >= 8 && label.contains(prefix))
            ) {
              prefixTitleHit = LinkMatch(element: elem, url: urlStr, matchKind: "title_prefix")
            }
          }
        }
        // Do not descend into AXLink children (keeps scan super fast & avoids Archive buttons)
        continue
      }

      if let children = axChildren(of: elem) {
        for c in children.reversed() {
          stack.append((c, depth + 1))
        }
      }
    }

    return exactTitleHit ?? prefixTitleHit
  }

  private static func findTitlebarButton(
    in win: AXUIElement,
    winOrigin: CGPoint,
    matchingDesc targetDesc: String
  ) -> AXUIElement? {
    var stack: [(AXUIElement, Int)] = [(win, 0)]
    var visited = 0
    while !stack.isEmpty && visited < 700 {
      let (elem, depth) = stack.removeLast()
      visited += 1
      if depth > 22 { continue }

      if let frame = axFrame(of: elem) {
        if frame.minY - winOrigin.y > 55 || frame.minX - winOrigin.x > 290 { continue }
      }

      if (axString(elem, kAXRoleAttribute as CFString) ?? "") == kAXButtonRole as String {
        let desc = axString(elem, kAXDescriptionAttribute as CFString) ?? ""
        if desc == targetDesc {
          return elem
        }
      }

      if let children = axChildren(of: elem) {
        for c in children.reversed() {
          stack.append((c, depth + 1))
        }
      }
    }
    return nil
  }

  private static func extractConversationId(from urlString: String) -> String? {
    guard let markerRange = urlString.range(of: "/c/") else { return nil }
    let tail = urlString[markerRange.upperBound...]
    let stopChars = CharacterSet(charactersIn: "/?#&")
    let idPart = tail.prefix { ch in
      !String(ch).unicodeScalars.contains { stopChars.contains($0) }
    }
    return idPart.isEmpty ? nil : String(idPart)
  }

  // MARK: - AX Helpers

  private static func axString(_ elem: AXUIElement, _ attr: CFString) -> String? {
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(elem, attr, &ref) == .success else { return nil }
    return ref as? String
  }

  private static func axURLString(of elem: AXUIElement) -> String? {
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(elem, kAXURLAttribute as CFString, &ref) == .success else { return nil }
    if let url = ref as? URL { return url.absoluteString }
    if let str = ref as? String { return str }
    return nil
  }

  private static func axChildren(of elem: AXUIElement) -> [AXUIElement]? {
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(elem, kAXChildrenAttribute as CFString, &ref) == .success else { return nil }
    return ref as? [AXUIElement]
  }

  private static func axParent(of elem: AXUIElement) -> AXUIElement? {
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(elem, kAXParentAttribute as CFString, &ref) == .success,
          let obj = ref else { return nil }
    return (obj as! AXUIElement)
  }

  private static func axFrame(of element: AXUIElement) -> CGRect? {
    var posRef: CFTypeRef?
    var sizeRef: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
          AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
          let posVal = posRef,
          let sizeVal = sizeRef else {
      return nil
    }
    var pt = CGPoint.zero
    var sz = CGSize.zero
    guard AXValueGetValue(posVal as! AXValue, .cgPoint, &pt),
          AXValueGetValue(sizeVal as! AXValue, .cgSize, &sz) else {
      return nil
    }
    return CGRect(origin: pt, size: sz)
  }
}
