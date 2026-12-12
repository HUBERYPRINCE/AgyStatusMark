import Cocoa

// MARK: - Shared Models

enum TaskPhase: String, Codable {
  case running
  case completed
  case cancelled
}

struct LiveConversationDTO: Codable {
  let id: String
  let title: String
  let projectName: String
  let projectId: String
  let runState: String        // RUN_STATE_RUNNING | RUN_STATE_IDLE | RUN_STATE_CANCELLING
  let createTimeMs: Double
  let updateTimeMs: Double
  let isCurrentInSidecar: Bool?
}

struct BridgePayloadDTO: Codable {
  let generatedAtMs: Double
  let activeConversationId: String?
  let conversations: [LiveConversationDTO]
}

struct TrackedCircleItem {
  let id: String
  var title: String
  var projectName: String
  var projectId: String
  var phase: TaskPhase
  var startedAt: Date
  var phaseChangedAt: Date
  var appearedAt: Date
  var isCurrentConversation: Bool
  var isRemoving: Bool = false
  var removeStartedAt: Date? = nil
  var isDemo: Bool = false
}

// MARK: - Low-Saturation Project Accent Palette

struct ProjectAccent {
  let lightStroke: NSColor
  let darkStroke: NSColor
  let lightTrack: NSColor
  let darkTrack: NSColor

  func stroke(isDark: Bool) -> NSColor {
    isDark ? darkStroke : lightStroke
  }

  func track(isDark: Bool) -> NSColor {
    isDark ? darkTrack : lightTrack
  }

  private static let presets: [(UInt32, UInt32)] = [
    // (LightMode Hex, DarkMode Hex) — muted editorial hues
    (0x3B6FD8, 0x6EA2FF), // Slate Blue
    (0x2E856E, 0x5CC4A7), // Sage Teal
    (0xB8642A, 0xE8985E), // Terracotta
    (0x6D54B5, 0xA48DF0), // Muted Indigo
    (0x2B7A9B, 0x62B7DA), // fjord Cyan
    (0xA84B68, 0xE27D9B), // Dusty Rose
    (0x5E7D3A, 0x93B869), // Olive Moss
    (0x8C5E3C, 0xC6936D), // Warm Umber
  ]

  static func forProject(_ key: String) -> ProjectAccent {
    var hash: UInt64 = 1469598103934665603
    for b in key.utf8 {
      hash ^= UInt64(b)
      hash &*= 1099511628211
    }
    let pair = presets[Int(hash % UInt64(presets.count))]
    let light = NSColor.fromHex(pair.0)
    let dark = NSColor.fromHex(pair.1)
    return ProjectAccent(
      lightStroke: light,
      darkStroke: dark,
      lightTrack: light.withAlphaComponent(0.18),
      darkTrack: dark.withAlphaComponent(0.22)
    )
  }

  static let emeraldLight = NSColor.fromHex(0x109E6C)
  static let emeraldDark  = NSColor.fromHex(0x34D399)
  static let amberLight   = NSColor.fromHex(0xC97A16)
  static let amberDark    = NSColor.fromHex(0xFBBF24)
}

extension NSColor {
  static func fromHex(_ hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255.0
    let g = CGFloat((hex >> 8) & 0xFF) / 255.0
    let b = CGFloat(hex & 0xFF) / 255.0
    return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
  }
}

enum DurationFormatter {
  static func formatElapsed(since start: Date, now: Date = Date()) -> String {
    let secs = max(0, Int(now.timeIntervalSince(start)))
    if secs < 60 {
      return "\(secs)s"
    }
    let mins = secs / 60
    let rem = secs % 60
    if mins < 60 {
      return "\(mins)m \(String(format: "%02ds", rem))"
    }
    let hrs = mins / 60
    let remMins = mins % 60
    return "\(hrs)h \(remMins)m"
  }
}
