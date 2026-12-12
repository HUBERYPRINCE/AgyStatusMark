import ApplicationServices
import Cocoa

/// Switches Antigravity to the target conversation using documented, compliant paths:
/// 1. Notifies the official Plugin Sidecar bridge (`/api/focus`) so if the Sidecar Aux Pane is mounted,
///    `window.sidecar.ui.toggleConversation(convId)` switches instantaneously.
/// 2. Brings the Antigravity macOS window to front and uses public macOS Accessibility (`AXUIElement`)
///    with sidebar-region DFS pruning (reaching Electron's depth ~26 `AXLink` rows in <20ms) to
///    scroll into view and press the matching conversation row.
@MainActor
enum ConversationSwitcher {
  static func activateAndSwitch(
    conversationId: String,
    title: String,
    projectName: String,
    bridgePort: Int?,
    bridgeToken: String?
  ) {
    // 1. Official Sidecar bridge notification
    if let port = bridgePort, port > 0 {
      var comps = URLComponents(string: "http://127.0.0.1:\(port)/api/focus")
      comps?.queryItems = [URLQueryItem(name: "conversationId", value: conversationId)]
      if let url = comps?.url {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 1.2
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
    guard let app = apps.first else { return }
    app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])

    // 3. Public macOS Accessibility tree navigation
    guard AXIsProcessTrusted() else {
      let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
      _ = AXIsProcessTrustedWithOptions(opts)
      return
    }

    let pid = app.processIdentifier
    let appElem = AXUIElementCreateApplication(pid)
    _ = AXUIElementSetAttributeValue(appElem, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    _ = AXUIElementSetAttributeValue(appElem, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)

    if trySelectConversationInAX(appElem: appElem, title: title, projectName: projectName) {
      return
    }
    // Fast retry in case Electron lazily hydrated its AXWebArea tree
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
      _ = trySelectConversationInAX(appElem: appElem, title: title, projectName: projectName)
    }
  }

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
    var titleRef: CFTypeRef?
    if AXUIElementCopyAttributeValue(winElem, kAXTitleAttribute as CFString, &titleRef) == .success,
       let winTitle = titleRef as? String,
       !winTitle.isEmpty,
       winTitle != "Antigravity" {
      return winTitle
    }
    return nil
  }

  @discardableResult
  private static func trySelectConversationInAX(
    appElem: AXUIElement,
    title: String,
    projectName: String
  ) -> Bool {
    let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanTitle.isEmpty else { return false }

    var windowsRef: CFTypeRef?
    guard AXUIElementCopyAttributeValue(appElem, kAXWindowsAttribute as CFString, &windowsRef) == .success,
          let windows = windowsRef as? [AXUIElement],
          !windows.isEmpty else {
      return false
    }

    // 1. Direct sidebar AXLink / item search across open Antigravity windows
    for win in windows {
      guard let winFrame = axFrame(of: win) else { continue }
      if let hit = findSidebarElementDFS(in: win, winOrigin: winFrame.origin, matching: cleanTitle, preferLink: true) ??
                   findSidebarElementDFS(in: win, winOrigin: winFrame.origin, matching: cleanTitle, preferLink: false) {
        _ = AXUIElementPerformAction(win, kAXRaiseAction as CFString)
        return scrollAndPress(on: hit)
      }
    }

    // 2. If sidebar is collapsed (no "New Conversation" in left 360pt), expand sidebar first
    if let firstWin = windows.first, let winFrame = axFrame(of: firstWin) {
      let hasSidebarOpen = findSidebarElementDFS(
        in: firstWin,
        winOrigin: winFrame.origin,
        matching: "New Conversation",
        preferLink: false
      ) != nil

      if !hasSidebarOpen {
        if let sidebarToggle = findTopLeftSidebarButton(in: firstWin, winOrigin: winFrame.origin) {
          _ = scrollAndPress(on: sidebarToggle)
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.20) {
            expandProjectAndClickConversation(in: firstWin, winOrigin: winFrame.origin, title: cleanTitle, projectName: projectName)
          }
          return true
        }
      } else {
        expandProjectAndClickConversation(in: firstWin, winOrigin: winFrame.origin, title: cleanTitle, projectName: projectName)
        return true
      }
    }

    return false
  }

  private static func expandProjectAndClickConversation(
    in win: AXUIElement,
    winOrigin: CGPoint,
    title: String,
    projectName: String
  ) {
    if let direct = findSidebarElementDFS(in: win, winOrigin: winOrigin, matching: title, preferLink: true) ??
                    findSidebarElementDFS(in: win, winOrigin: winOrigin, matching: title, preferLink: false) {
      _ = scrollAndPress(on: direct)
      return
    }
    let cleanProj = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
    if !cleanProj.isEmpty,
       let projElem = findSidebarElementDFS(in: win, winOrigin: winOrigin, matching: cleanProj, preferLink: false) {
      _ = scrollAndPress(on: projElem)
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
        if let target = findSidebarElementDFS(in: win, winOrigin: winOrigin, matching: title, preferLink: true) ??
                        findSidebarElementDFS(in: win, winOrigin: winOrigin, matching: title, preferLink: false) {
          _ = scrollAndPress(on: target)
        }
      }
    }
  }

  /// Fast sidebar-pruned DFS that reaches Electron's depth ~26-30 `AXLink` conversation items in <20ms.
  private static func findSidebarElementDFS(
    in root: AXUIElement,
    winOrigin: CGPoint,
    matching needle: String,
    preferLink: Bool
  ) -> AXUIElement? {
    var stack: [(AXUIElement, Int)] = [(root, 0)]
    var visited = 0
    let lowerNeedle = needle.lowercased()
    let shortPrefix = String(lowerNeedle.prefix(18))

    while !stack.isEmpty && visited < 4500 {
      let (elem, depth) = stack.removeLast()
      visited += 1
      if depth > 38 { continue }

      if let frame = axFrame(of: elem) {
        // Prune main chat canvas & right auxiliary pane (sidebar lives within left 380pt)
        if frame.minX > winOrigin.x + 380 { continue }

        let relY = frame.minY - winOrigin.y
        if relY > 32 {
          let role = axRole(of: elem)
          let isLink = (role == "AXLink") || (role == kAXButtonRole as String)
          if !preferLink || isLink {
            for label in candidateStrings(of: elem) {
              let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
              if trimmed.isEmpty { continue }
              let lower = trimmed.lowercased()
              let matched =
                lower == lowerNeedle ||
                lower.contains(lowerNeedle) ||
                lowerNeedle.contains(lower) && lower.count >= 10 ||
                (shortPrefix.count >= 8 && lower.contains(shortPrefix))
              if matched {
                return isLink ? elem : clickableAncestorOrSelf(elem)
              }
            }
          }
        }
      }

      var childrenRef: CFTypeRef?
      if AXUIElementCopyAttributeValue(elem, kAXChildrenAttribute as CFString, &childrenRef) == .success,
         let children = childrenRef as? [AXUIElement] {
        for c in children.reversed() {
          stack.append((c, depth + 1))
        }
      }
    }
    return nil
  }

  private static func findTopLeftSidebarButton(in win: AXUIElement, winOrigin: CGPoint) -> AXUIElement? {
    var stack: [(AXUIElement, Int)] = [(win, 0)]
    var visited = 0
    var best: (AXUIElement, CGFloat)? = nil

    while !stack.isEmpty && visited < 600 {
      let (elem, depth) = stack.removeLast()
      visited += 1
      if depth > 22 { continue }

      if let frame = axFrame(of: elem) {
        if frame.minY - winOrigin.y > 55 || frame.minX - winOrigin.x > 200 { continue }
        if axRole(of: elem) == kAXButtonRole as String {
          let relX = frame.midX - winOrigin.x
          let relY = frame.midY - winOrigin.y
          if relY >= 6 && relY <= 36 && relX >= 72 && relX <= 125 {
            if best == nil || relX < best!.1 {
              best = (elem, relX)
            }
          }
        }
      }

      var childrenRef: CFTypeRef?
      if AXUIElementCopyAttributeValue(elem, kAXChildrenAttribute as CFString, &childrenRef) == .success,
         let children = childrenRef as? [AXUIElement] {
        for c in children.reversed() {
          stack.append((c, depth + 1))
        }
      }
    }
    return best?.0
  }

  private static func clickableAncestorOrSelf(_ elem: AXUIElement) -> AXUIElement {
    var curr: AXUIElement = elem
    for _ in 0..<6 {
      var actionsRef: CFArray?
      if AXUIElementCopyActionNames(curr, &actionsRef) == .success,
         let actions = actionsRef as? [String],
         actions.contains(kAXPressAction as String) {
        let role = axRole(of: curr)
        if role != kAXStaticTextRole as String {
          return curr
        }
      }
      var parentRef: CFTypeRef?
      if AXUIElementCopyAttributeValue(curr, kAXParentAttribute as CFString, &parentRef) == .success,
         let p = parentRef {
        curr = (p as! AXUIElement)
      } else {
        break
      }
    }
    return elem
  }

  private static func scrollAndPress(on elem: AXUIElement) -> Bool {
    _ = AXUIElementPerformAction(elem, "AXScrollToVisible" as CFString)
    if AXUIElementPerformAction(elem, kAXPressAction as CFString) == .success {
      return true
    }
    var parentRef: CFTypeRef?
    if AXUIElementCopyAttributeValue(elem, kAXParentAttribute as CFString, &parentRef) == .success,
       let p = parentRef {
      let parent = p as! AXUIElement
      _ = AXUIElementPerformAction(parent, "AXScrollToVisible" as CFString)
      return AXUIElementPerformAction(parent, kAXPressAction as CFString) == .success
    }
    return false
  }

  private static func axRole(of elem: AXUIElement) -> String {
    var ref: CFTypeRef?
    return (AXUIElementCopyAttributeValue(elem, kAXRoleAttribute as CFString, &ref) == .success)
      ? (ref as? String ?? "")
      : ""
  }

  private static func candidateStrings(of elem: AXUIElement) -> [String] {
    let attrs: [CFString] = [
      kAXDescriptionAttribute as CFString,
      kAXTitleAttribute as CFString,
      kAXValueAttribute as CFString,
    ]
    var out: [String] = []
    for a in attrs {
      var ref: CFTypeRef?
      if AXUIElementCopyAttributeValue(elem, a, &ref) == .success,
         let s = ref as? String, !s.isEmpty {
        out.append(s)
      }
    }
    return out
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
