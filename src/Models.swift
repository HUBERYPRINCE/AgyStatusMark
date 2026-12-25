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
  var pressedAt: Date? = nil
  var switchFailedAt: Date? = nil
}

// MARK: - Lightweight Rotating Diagnostic Logger

enum HUDLogger {
  private static let maxBytes: UInt64 = 256 * 1024
  private static let queue = DispatchQueue(label: "com.hubery.agy-status-mark.log")
  private static let dateFormatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
  }()

  static var logURL: URL {
    let home = FileManager.default.homeDirectoryForCurrentUser
    return home.appendingPathComponent(".gemini/antigravity/plugin_data/agy-status-mark/hud.log")
  }

  static func log(_ message: String) {
    let ts = dateFormatter.string(from: Date())
    let line = "[\(ts)] \(message)\n"
    queue.async {
      let url = logURL
      let dir = url.deletingLastPathComponent()
      try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
         let size = attrs[.size] as? UInt64,
         size > maxBytes {
        try? FileManager.default.removeItem(at: url)
      }
      guard let data = line.data(using: .utf8) else { return }
      if FileManager.default.fileExists(atPath: url.path),
         let handle = try? FileHandle(forWritingTo: url) {
        handle.seekToEndOfFile()
        handle.write(data)
        try? handle.close()
      } else {
        try? data.write(to: url, options: .atomic)
      }
    }
  }
}

// MARK: - Google 7-Color Spectrum & Project Accent Palette

enum GoogleSpectrum {
  /// 7 curated vibrant Google/Gemini spectrum stops (closed loop: last == first).
  static let stops: [(CGFloat, CGFloat, CGFloat)] = [
    (0.259, 0.522, 0.957), // Google Blue    #4285F4
    (0.141, 0.757, 0.878), // Luminous Cyan  #24C1E0
    (0.204, 0.659, 0.325), // Google Green   #34A853
    (0.984, 0.737, 0.020), // Google Yellow  #FBBC05
    (1.000, 0.478, 0.094), // Warm Orange    #FF7A18
    (0.918, 0.263, 0.208), // Google Red     #EA4335
    (0.631, 0.259, 0.957), // Gemini Violet  #A142F4
    (0.259, 0.522, 0.957), // Seamless wrap -> Google Blue
  ]

  /// Samples the seamless 7-color spectrum at normalized position t in [0, 1).
  static func sample(at t: CGFloat) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
    let wrapped = t - floor(t)
    let segments = CGFloat(stops.count - 1)
    let scaled = wrapped * segments
    let idx = min(stops.count - 2, max(0, Int(scaled)))
    let local = scaled - CGFloat(idx)
    // Smooth cosine interpolation for silky transitions with zero sharp seams
    let smooth = (1.0 - cos(local * .pi)) * 0.5
    let c0 = stops[idx]
    let c1 = stops[idx + 1]
    return (
      c0.0 + (c1.0 - c0.0) * smooth,
      c0.1 + (c1.1 - c0.1) * smooth,
      c0.2 + (c1.2 - c0.2) * smooth
    )
  }

  static func color(at t: CGFloat, alpha: CGFloat = 1.0) -> NSColor {
    let s = sample(at: t)
    return NSColor(srgbRed: s.r, green: s.g, blue: s.b, alpha: alpha)
  }

  /// Generates a high-resolution seamless conic gradient CGImage (zero banding).
  static func makeConicGradientImage(pixelSize: Int) -> CGImage? {
    let w = max(32, pixelSize)
    let h = w
    var pixels = [UInt8](repeating: 0, count: w * h * 4)
    let cx = Float(w) * 0.5
    let cy = Float(h) * 0.5
    let twoPi = Float.pi * 2.0

    for y in 0..<h {
      let dy = (Float(y) + 0.5) - cy
      for x in 0..<w {
        let dx = (Float(x) + 0.5) - cx
        var angle = atan2f(dy, dx)
        if angle < 0 { angle += twoPi }
        let t = CGFloat(angle / twoPi)
        let s = sample(at: t)
        let offset = (y * w + x) * 4
        pixels[offset + 0] = UInt8(max(0, min(255, Int(s.r * 255.0 + 0.5))))
        pixels[offset + 1] = UInt8(max(0, min(255, Int(s.g * 255.0 + 0.5))))
        pixels[offset + 2] = UInt8(max(0, min(255, Int(s.b * 255.0 + 0.5))))
        pixels[offset + 3] = 255
      }
    }

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
    return CGImage(
      width: w,
      height: h,
      bitsPerComponent: 8,
      bitsPerPixel: 32,
      bytesPerRow: w * 4,
      space: colorSpace,
      bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
      provider: provider,
      decode: nil,
      shouldInterpolate: true,
      intent: .defaultIntent
    )
  }

  /// Generates a soft radial-falloff blurred rainbow ring halo CGImage for zero-box luminous bloom.
  static func makeGlowRingImage(pixelSize: Int, ringRadiusNorm: CGFloat, bandSigmaNorm: CGFloat) -> CGImage? {
    let w = max(32, pixelSize)
    let h = w
    var pixels = [UInt8](repeating: 0, count: w * h * 4)
    let cx = Float(w) * 0.5
    let cy = Float(h) * 0.5
    let halfW = Float(w) * 0.5
    let twoPi = Float.pi * 2.0
    let targetR = Float(ringRadiusNorm)
    let sigma = Float(max(0.02, bandSigmaNorm))
    let inv2SigmaSq = 1.0 / (2.0 * sigma * sigma)

    for y in 0..<h {
      let dy = (Float(y) + 0.5) - cy
      for x in 0..<w {
        let dx = (Float(x) + 0.5) - cx
        let distNorm = sqrtf(dx * dx + dy * dy) / halfW
        let delta = distNorm - targetR
        let falloff = expf(-delta * delta * inv2SigmaSq)
        // Fade cleanly to 0 before reaching the square image border
        let edgeFade = max(0.0, min(1.0, (0.98 - distNorm) / 0.14))
        let alpha = falloff * edgeFade
        if alpha <= 0.004 { continue }

        var angle = atan2f(dy, dx)
        if angle < 0 { angle += twoPi }
        let t = CGFloat(angle / twoPi)
        let s = sample(at: t)
        let offset = (y * w + x) * 4
        // Premultiplied RGBA
        pixels[offset + 0] = UInt8(max(0, min(255, Int(s.r * CGFloat(alpha) * 255.0 + 0.5))))
        pixels[offset + 1] = UInt8(max(0, min(255, Int(s.g * CGFloat(alpha) * 255.0 + 0.5))))
        pixels[offset + 2] = UInt8(max(0, min(255, Int(s.b * CGFloat(alpha) * 255.0 + 0.5))))
        pixels[offset + 3] = UInt8(max(0, min(255, Int(CGFloat(alpha) * 255.0 + 0.5))))
      }
    }

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
    return CGImage(
      width: w,
      height: h,
      bitsPerComponent: 8,
      bitsPerPixel: 32,
      bytesPerRow: w * 4,
      space: colorSpace,
      bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
      provider: provider,
      decode: nil,
      shouldInterpolate: true,
      intent: .defaultIntent
    )
  }
}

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
    (0x3B6FD8, 0x6EA2FF), // Google Blue
    (0x1E9EB8, 0x38D1EB), // Cyan
    (0x2E8555, 0x4CD97B), // Google Green
    (0xC98A00, 0xFCC934), // Google Yellow
    (0xD66014, 0xFF9347), // Orange
    (0xC53929, 0xF26D5B), // Google Red
    (0x7B3FE4, 0xB388FF), // Gemini Violet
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
