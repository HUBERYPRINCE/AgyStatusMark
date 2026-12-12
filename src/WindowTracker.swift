import ApplicationServices
import Cocoa
import CoreGraphics

struct AntigravityWindowAnchor {
  let pid: pid_t
  let windowNumber: Int
  /// AppKit screen coordinates (origin bottom-left of primary display)
  let windowFrameAppKit: CGRect
  /// Title of the frontmost Antigravity window if readable
  let windowTitle: String
  /// Whether Antigravity is currently the active frontmost app
  let isFrontmostApp: Bool
}

@MainActor
final class WindowTracker {
  static let targetBundleID = "com.google.antigravity"

  private var observedPID: pid_t = 0
  private var axObserver: AXObserver?
  var onWindowGeometryChanged: (() -> Void)?

  /// Anchors the vertical Status-Mark strip just outside the top-left outer edge of the
  /// frontmost visible Antigravity window (aligned with the window's top-left corner, growing downward),
  /// and hides automatically if another app's higher-Z-order window occludes that strip.
  func resolveVisibleAnchor(
    hudSize: CGSize,
    userOffsetX: CGFloat,
    userOffsetY: CGFloat,
    ownPID: pid_t
  ) -> (anchorPointAppKit: CGPoint, info: AntigravityWindowAnchor)? {
    guard let primaryScreen = NSScreen.screens.first else { return nil }
    let primaryHeight = primaryScreen.frame.height

    let runningApps = NSWorkspace.shared.runningApplications.filter {
      $0.bundleIdentifier == Self.targetBundleID && !$0.isTerminated && !$0.isHidden
    }
    guard !runningApps.isEmpty else {
      teardownObserver()
      return nil
    }
    let agyPIDs = Set(runningApps.map(\.processIdentifier))
    let frontAppPID = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1

    guard let rawList = CGWindowListCopyWindowInfo(
      [.optionOnScreenOnly, .excludeDesktopElements],
      kCGNullWindowID
    ) as? [[String: Any]] else {
      return nil
    }

    var higherWindowsQuartz: [CGRect] = []

    for entry in rawList {
      guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
      guard let ownerPID = entry[kCGWindowOwnerPID as String] as? pid_t else { continue }
      if ownerPID == ownPID { continue }

      let alpha = (entry[kCGWindowAlpha as String] as? Double) ?? 1.0
      if alpha < 0.05 { continue }

      guard let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
            let quartzRect = CGRect(dictionaryRepresentation: boundsDict) else {
        continue
      }

      if agyPIDs.contains(ownerPID) {
        // Match main workspace windows (ignore tiny popovers/menus)
        if quartzRect.width < 380 || quartzRect.height < 260 {
          continue
        }

        ensureAXObserver(for: ownerPID)

        // Outer-left vertical rail:
        // X sits 8pt to the LEFT of Antigravity's left window border (clamped to screen left edge + 4pt if maximized)
        // Y starts 6pt below Antigravity's top window border and extends downward
        let screenMinQuartzX = screenQuartzMinX(containingQuartzPoint: quartzRect.origin, primaryHeight: primaryHeight)
        let desiredQuartzX = quartzRect.minX - hudSize.width - 8.0 + userOffsetX
        let hudQuartzX = max(screenMinQuartzX + 4.0, desiredQuartzX)
        let hudQuartzY = quartzRect.minY + 6.0 + userOffsetY

        let hudQuartzRect = CGRect(
          x: hudQuartzX,
          y: hudQuartzY,
          width: max(hudSize.width, 28),
          height: max(hudSize.height, 28)
        )

        // Also check occlusion on Antigravity's own top-left corner so if another app covers Antigravity's top-left, hide cleanly
        let cornerCheckQuartzRect = hudQuartzRect.union(
          CGRect(x: quartzRect.minX, y: quartzRect.minY, width: 48, height: min(hudSize.height, 120))
        )

        for occluder in higherWindowsQuartz {
          if occluder.intersects(cornerCheckQuartzRect.insetBy(dx: 2, dy: 2)) {
            return nil
          }
        }

        let winAppKitY = primaryHeight - quartzRect.maxY
        let winFrameAppKit = CGRect(
          x: quartzRect.minX,
          y: winAppKitY,
          width: quartzRect.width,
          height: quartzRect.height
        )
        let hudAppKitX = round(hudQuartzX)
        let hudAppKitY = round(primaryHeight - (hudQuartzY + hudSize.height))

        let winNum = (entry[kCGWindowNumber as String] as? Int) ?? 0
        let winTitle = (entry[kCGWindowName as String] as? String) ?? ""

        let anchor = AntigravityWindowAnchor(
          pid: ownerPID,
          windowNumber: winNum,
          windowFrameAppKit: winFrameAppKit,
          windowTitle: winTitle,
          isFrontmostApp: agyPIDs.contains(frontAppPID)
        )
        return (CGPoint(x: hudAppKitX, y: hudAppKitY), anchor)
      } else {
        if quartzRect.width > 40 && quartzRect.height > 40 {
          higherWindowsQuartz.append(quartzRect)
        }
      }
    }

    return nil
  }

  private func screenQuartzMinX(containingQuartzPoint pt: CGPoint, primaryHeight: CGFloat) -> CGFloat {
    let appKitPt = CGPoint(x: pt.x + 20, y: primaryHeight - (pt.y + 20))
    if let scr = NSScreen.screens.first(where: { $0.frame.contains(appKitPt) }) {
      return scr.frame.minX
    }
    return NSScreen.screens.first?.frame.minX ?? 0
  }

  private func ensureAXObserver(for pid: pid_t) {
    if observedPID == pid, axObserver != nil { return }
    teardownObserver()
    guard AXIsProcessTrusted() else { return }

    var observer: AXObserver?
    let callback: AXObserverCallback = { _, _, _, refcon in
      guard let refcon = refcon else { return }
      let tracker = Unmanaged<WindowTracker>.fromOpaque(refcon).takeUnretainedValue()
      Task { @MainActor in
        tracker.onWindowGeometryChanged?()
      }
    }

    guard AXObserverCreate(pid, callback, &observer) == .success,
          let obs = observer else {
      return
    }

    let appElem = AXUIElementCreateApplication(pid)
    let selfPtr = Unmanaged.passUnretained(self).toOpaque()
    let notifications: [String] = [
      kAXMovedNotification,
      kAXResizedNotification,
      kAXMainWindowChangedNotification,
      kAXFocusedWindowChangedNotification,
      kAXWindowMiniaturizedNotification,
      kAXWindowDeminiaturizedNotification,
      kAXApplicationHiddenNotification,
      kAXApplicationShownNotification,
    ]
    for notif in notifications {
      AXObserverAddNotification(obs, appElem, notif as CFString, selfPtr)
    }
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
    observedPID = pid
    axObserver = obs
  }

  func teardownObserver() {
    if let obs = axObserver {
      CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
    }
    axObserver = nil
    observedPID = 0
  }
}
