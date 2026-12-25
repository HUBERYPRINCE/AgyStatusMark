import Cocoa
import QuartzCore

// MARK: - Vertical Outer-Left Google 7-Color Rainbow Status-Mark View (Pure Transparent Center)

@MainActor
protocol StatusMarkStripDelegate: AnyObject {
  func stripDidHoverItem(_ item: TrackedCircleItem?, overflowItems: [TrackedCircleItem], slotScreenRect: CGRect)
  func stripDidLeftClickItem(_ item: TrackedCircleItem)
  func stripDidLeftClickOverflow(_ allItems: [TrackedCircleItem], event: NSEvent, in view: NSView)
  func stripDidRightClick(event: NSEvent, in view: NSView)
}

@MainActor
final class StatusMarkStripView: NSView {
  static let maxVisibleCircles = 6
  static let slotSize: CGFloat = 32.0
  static let ringRadius: CGFloat = 10.0
  static let slotSpacing: CGFloat = 6.0
  static let padV: CGFloat = 6.0
  static let stripWidth: CGFloat = 44.0

  // High-resolution pre-baked conic rainbow & luminous bloom textures (zero banding, near-zero CPU)
  private static let conicImage: CGImage? = GoogleSpectrum.makeConicGradientImage(pixelSize: 128)
  private static let glowImage: CGImage? = GoogleSpectrum.makeGlowRingImage(
    pixelSize: 128,
    ringRadiusNorm: 0.625, // 10pt / 16pt half-slot
    bandSigmaNorm: 0.19
  )

  weak var delegate: StatusMarkStripDelegate?

  private(set) var items: [TrackedCircleItem] = []
  private var hoveredIndex: Int? = nil // 0..<visibleCount, or 999 for overflow pill
  private var trackingAreaRef: NSTrackingArea?

  override var isFlipped: Bool { true }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  func updateItems(_ newItems: [TrackedCircleItem]) {
    self.items = newItems
    if let idx = hoveredIndex {
      let visCount = min(newItems.count, Self.maxVisibleCircles)
      let hasOverflow = newItems.count > Self.maxVisibleCircles
      if idx == 999 && !hasOverflow {
        hoveredIndex = nil
        notifyHoverChanged()
      } else if idx != 999 && idx >= visCount {
        hoveredIndex = nil
        notifyHoverChanged()
      } else {
        notifyHoverChanged()
      }
    }
    needsDisplay = true
  }

  static func fittingSize(itemCount: Int) -> CGSize {
    guard itemCount > 0 else { return CGSize(width: stripWidth, height: 40) }
    let visCount = min(itemCount, maxVisibleCircles)
    let overflowCount = max(0, itemCount - maxVisibleCircles)
    var h = padV * 2 + CGFloat(visCount) * slotSize + CGFloat(max(0, visCount - 1)) * slotSpacing
    if overflowCount > 0 {
      h += slotSpacing + 22.0
    }
    return CGSize(width: stripWidth, height: ceil(h))
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let existing = trackingAreaRef {
      removeTrackingArea(existing)
    }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    trackingAreaRef = area
  }

  override func mouseMoved(with event: NSEvent) {
    let pt = convert(event.locationInWindow, from: nil)
    let hit = hitSlot(at: pt)
    if hit != hoveredIndex {
      hoveredIndex = hit
      needsDisplay = true
      notifyHoverChanged()
    }
  }

  override func mouseExited(with event: NSEvent) {
    if hoveredIndex != nil {
      hoveredIndex = nil
      needsDisplay = true
      delegate?.stripDidHoverItem(nil, overflowItems: [], slotScreenRect: .zero)
    }
  }

  override func mouseDown(with event: NSEvent) {
    if event.modifierFlags.contains(.control) {
      delegate?.stripDidRightClick(event: event, in: self)
      return
    }
    let pt = convert(event.locationInWindow, from: nil)
    guard let hit = hitSlot(at: pt) else { return }
    if hit == 999 {
      delegate?.stripDidLeftClickOverflow(items, event: event, in: self)
    } else if hit >= 0 && hit < items.count {
      delegate?.stripDidLeftClickItem(items[hit])
    }
  }

  override func rightMouseDown(with event: NSEvent) {
    delegate?.stripDidRightClick(event: event, in: self)
  }

  private func notifyHoverChanged() {
    guard let win = self.window else { return }
    guard let idx = hoveredIndex else {
      delegate?.stripDidHoverItem(nil, overflowItems: [], slotScreenRect: .zero)
      return
    }
    let rect = slotRect(for: idx)
    let topLeftWin = convert(CGPoint(x: rect.minX, y: rect.minY), to: nil)
    let bottomRightWin = convert(CGPoint(x: rect.maxX, y: rect.maxY), to: nil)
    let p1 = win.convertPoint(toScreen: topLeftWin)
    let p2 = win.convertPoint(toScreen: bottomRightWin)
    let screenRect = CGRect(
      x: min(p1.x, p2.x),
      y: min(p1.y, p2.y),
      width: abs(p2.x - p1.x),
      height: abs(p2.y - p1.y)
    )

    if idx == 999 {
      let extras = Array(items.dropFirst(Self.maxVisibleCircles))
      delegate?.stripDidHoverItem(nil, overflowItems: extras, slotScreenRect: screenRect)
    } else if idx >= 0 && idx < items.count {
      delegate?.stripDidHoverItem(items[idx], overflowItems: [], slotScreenRect: screenRect)
    }
  }

  private func slotRect(for index: Int) -> CGRect {
    let visCount = min(items.count, Self.maxVisibleCircles)
    let x = (bounds.width - Self.slotSize) * 0.5
    if index == 999 {
      let y = Self.padV + CGFloat(visCount) * (Self.slotSize + Self.slotSpacing)
      return CGRect(x: x + 3.0, y: y, width: Self.slotSize - 6.0, height: 20.0)
    }
    let y = Self.padV + CGFloat(index) * (Self.slotSize + Self.slotSpacing)
    return CGRect(x: x, y: y, width: Self.slotSize, height: Self.slotSize)
  }

  private func hitSlot(at pt: CGPoint) -> Int? {
    guard !items.isEmpty else { return nil }
    let visCount = min(items.count, Self.maxVisibleCircles)
    for i in 0..<visCount {
      if slotRect(for: i).insetBy(dx: -4, dy: -2).contains(pt) {
        return i
      }
    }
    if items.count > Self.maxVisibleCircles {
      if slotRect(for: 999).insetBy(dx: -4, dy: -2).contains(pt) {
        return 999
      }
    }
    return nil
  }

  // MARK: - CoreGraphics Google 7-Color Rainbow Rendering (Reusable by Offscreen Snapshot Tests)

  override func draw(_ dirtyRect: NSRect) {
    guard let ctx = NSGraphicsContext.current?.cgContext, !items.isEmpty else { return }
    Self.renderStrip(
      in: ctx,
      bounds: bounds,
      items: items,
      hoveredIndex: hoveredIndex,
      now: Date(),
      mediaTime: CACurrentMediaTime()
    )
  }

  static func renderStrip(
    in ctx: CGContext,
    bounds: CGRect,
    items: [TrackedCircleItem],
    hoveredIndex: Int?,
    now: Date,
    mediaTime: CFTimeInterval
  ) {
    let visCount = min(items.count, maxVisibleCircles)
    for i in 0..<visCount {
      let item = items[i]
      let x = (bounds.width - slotSize) * 0.5
      let y = padV + CGFloat(i) * (slotSize + slotSpacing)
      let rect = CGRect(x: x, y: y, width: slotSize, height: slotSize)
      drawStatusMarkGlyph(
        ctx: ctx,
        item: item,
        slotRect: rect,
        isHovered: hoveredIndex == i,
        now: now,
        mediaTime: mediaTime
      )
    }

    if items.count > maxVisibleCircles {
      let overflowCount = items.count - maxVisibleCircles
      let x = (bounds.width - slotSize) * 0.5 + 3.0
      let y = padV + CGFloat(visCount) * (slotSize + slotSpacing)
      let pillRect = CGRect(x: x, y: y, width: slotSize - 6.0, height: 20.0)
      drawOverflowPill(
        ctx: ctx,
        count: overflowCount,
        rect: pillRect,
        isHovered: hoveredIndex == 999,
        mediaTime: mediaTime
      )
    }
  }

  static func drawStatusMarkGlyph(
    ctx: CGContext,
    item: TrackedCircleItem,
    slotRect: CGRect,
    isHovered: Bool,
    now: Date,
    mediaTime: CFTimeInterval
  ) {
    ctx.saveGState()
    defer { ctx.restoreGState() }

    let center = CGPoint(x: slotRect.midX, y: slotRect.midY)

    // 1. Entry, Exit, Hover & Tactile Click Envelope
    let age = max(0, now.timeIntervalSince(item.appearedAt))
    var scale: CGFloat = 1.0
    var alpha: CGFloat = 1.0

    if age < 0.28 {
      let p = CGFloat(age / 0.28)
      scale = springOut(p, from: 0.36)
      alpha = min(1.0, p * 1.7)
    }

    if item.isRemoving, let remStart = item.removeStartedAt {
      let remElapsed = max(0, now.timeIntervalSince(remStart))
      let p = min(1.0, CGFloat(remElapsed / 0.24))
      let ease = p * p
      scale *= (1.0 - 0.70 * ease)
      alpha *= (1.0 - ease)
    }

    if let pressedAt = item.pressedAt {
      let pe = max(0, now.timeIntervalSince(pressedAt))
      if pe < 0.36 {
        // Tactile bounce: compress slightly -> pop -> settle
        let dip = sin(CGFloat(pe / 0.36) * .pi * 2.0) * exp(-CGFloat(pe) * 8.0)
        scale *= (1.0 - 0.14 * dip)
      }
    }

    if isHovered {
      scale *= 1.14
    }

    // Instant tactile click ripple wave rendered outside scale compression so it expands cleanly
    if let pressedAt = item.pressedAt {
      let pe = max(0, now.timeIntervalSince(pressedAt))
      if pe < 0.44 {
        let rp = CGFloat(pe / 0.44)
        let ease = easeOutCubic(rp)
        let rippleR = ringRadius + ease * 9.0
        let isFailed = item.switchFailedAt.map { abs($0.timeIntervalSince(pressedAt)) < 0.8 } ?? false
        let rippleColor = isFailed
          ? NSColor.fromHex(0xFBBF24, alpha: (1.0 - ease) * 0.90)
          : GoogleSpectrum.color(at: CGFloat(mediaTime * 0.6), alpha: (1.0 - ease) * 0.88)
        ctx.saveGState()
        ctx.setAlpha(alpha)
        ctx.setStrokeColor(rippleColor.cgColor)
        ctx.setLineWidth(max(0.7, 2.3 * (1.0 - ease)))
        ctx.addArc(center: center, radius: rippleR, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()
        ctx.restoreGState()
      }
    }

    ctx.translateBy(x: center.x, y: center.y)
    ctx.scaleBy(x: scale, y: scale)
    ctx.translateBy(x: -center.x, y: -center.y)
    ctx.setAlpha(alpha)

    // Subtle pure-white whisper halo ONLY on hover (NEVER a black background disc!)
    if isHovered {
      ctx.saveGState()
      ctx.setFillColor(NSColor.white.withAlphaComponent(0.09).cgColor)
      ctx.fillEllipse(in: slotRect.insetBy(dx: 2.5, dy: 2.5))
      ctx.restoreGState()
    }

    let r = ringRadius
    let seedFrac = Double(abs(item.id.hashValue % 1000)) / 1000.0
    let seedAngle = seedFrac * Double.pi * 2.0

    switch item.phase {
    case .running:
      // Show brief amber feedback if switch failed (e.g. missing Accessibility permission)
      let recentlyFailed = item.switchFailedAt.map { now.timeIntervalSince($0) < 1.2 } ?? false
      let gradAngle = CGFloat(mediaTime * 2.8 + seedAngle)
      let arcAngle = CGFloat(mediaTime * 4.5 + seedAngle * 1.3)
      // Dual-harmonic lively Google/Gemini sweep: mostly full vibrant spectrum (235° .. 335°)
      let sweepWave = CGFloat((sin(mediaTime * 2.7 + seedAngle) + 1.0) * 0.5)
      let sweepAngle = recentlyFailed ? (.pi * 2.0) : ((.pi * 1.38) + sweepWave * (.pi * 0.50))
      let glowBreath = CGFloat(0.38 + 0.14 * sin(mediaTime * 3.1 + seedAngle))

      // Layer 1: Luminous 7-color ambient outer bloom (softly floats on pure transparent background)
      if !recentlyFailed, let glow = glowImage {
        ctx.saveGState()
        ctx.setAlpha(alpha * (isHovered ? min(0.76, glowBreath + 0.24) : glowBreath))
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: gradAngle)
        let glowSize = slotSize * 1.08
        ctx.draw(glow, in: CGRect(x: -glowSize * 0.5, y: -glowSize * 0.5, width: glowSize, height: glowSize))
        ctx.restoreGState()
      }

      // Layer 2: Delicate React Bits Status-Mark 8-dash ghost track
      ctx.saveGState()
      let dashCircumference = 2.0 * CGFloat.pi * r
      let dashUnit = dashCircumference / 8.0
      ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.32).cgColor)
      ctx.setLineWidth(1.5)
      ctx.setLineCap(.round)
      ctx.setLineDash(phase: 0, lengths: [dashUnit * 0.44, dashUnit * 0.56])
      ctx.addArc(center: center, radius: r, startAngle: 0, endAngle: .pi * 2, clockwise: false)
      ctx.strokePath()
      ctx.restoreGState()

      // Layer 3: Flowing 7-color Google conic gradient primary ring arc
      let primaryLineW: CGFloat = isHovered ? 3.05 : 2.75
      if recentlyFailed {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 3.5, color: NSColor.black.withAlphaComponent(0.30).cgColor)
        ctx.setStrokeColor(NSColor.fromHex(0xFBBF24).cgColor)
        ctx.setLineWidth(primaryLineW)
        ctx.addArc(center: center, radius: r, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()
        ctx.restoreGState()
      } else if let conic = conicImage {
        let ringPath = CGMutablePath()
        ringPath.addArc(
          center: center,
          radius: r,
          startAngle: arcAngle,
          endAngle: arcAngle + sweepAngle,
          clockwise: false
        )
        let strokedRing = ringPath.copy(
          strokingWithWidth: primaryLineW,
          lineCap: .round,
          lineJoin: .round,
          miterLimit: 1.0
        )

        // Subtle crisp drop shadow underneath the rainbow stroke for light-wallpaper legibility
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 0.8), blur: 2.8, color: NSColor.black.withAlphaComponent(0.28).cgColor)
        ctx.addPath(strokedRing)
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.18).cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        // Mask the rotating seamless 7-color conic image through the stroked ring arc
        ctx.saveGState()
        ctx.addPath(strokedRing)
        ctx.clip()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: gradAngle)
        let imgSpan = (r + primaryLineW) * 2.3
        ctx.draw(conic, in: CGRect(x: -imgSpan * 0.5, y: -imgSpan * 0.5, width: imgSpan, height: imgSpan))
        ctx.restoreGState()
      }

      // Layer 4: Luminous white comet specular highlight at the leading tip of the rainbow arc
      if !recentlyFailed {
        let tipAngle = arcAngle + sweepAngle
        let tipPt = CGPoint(x: center.x + cos(tipAngle) * r, y: center.y + sin(tipAngle) * r)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 3.0, color: NSColor.white.withAlphaComponent(0.85).cgColor)
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.95).cgColor)
        let tipR: CGFloat = isHovered ? 1.7 : 1.45
        ctx.fillEllipse(in: CGRect(x: tipPt.x - tipR, y: tipPt.y - tipR, width: tipR * 2, height: tipR * 2))
        ctx.restoreGState()
      }

      // Layer 5: Active conversation breathing iridescent center dot
      if item.isCurrentConversation {
        let pulse = CGFloat(0.72 + 0.28 * sin(mediaTime * 3.8))
        let dotR: CGFloat = 2.4 * (0.92 + 0.14 * pulse)
        let dotColor = recentlyFailed
          ? NSColor.fromHex(0xFBBF24)
          : GoogleSpectrum.color(at: CGFloat((mediaTime * 0.42 + seedFrac).truncatingRemainder(dividingBy: 1.0)), alpha: 1.0)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 2.5, color: dotColor.withAlphaComponent(0.75).cgColor)
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.95).cgColor)
        ctx.fillEllipse(in: CGRect(x: center.x - dotR, y: center.y - dotR, width: dotR * 2, height: dotR * 2))
        ctx.setFillColor(dotColor.withAlphaComponent(0.55 * pulse).cgColor)
        let innerR = dotR * 0.65
        ctx.fillEllipse(in: CGRect(x: center.x - innerR, y: center.y - innerR, width: innerR * 2, height: innerR * 2))
        ctx.restoreGState()
      }

    case .completed:
      let emerald = NSColor.fromHex(0x34D399)
      let googleGreen = NSColor.fromHex(0x34A853)
      let elapsed = max(0, now.timeIntervalSince(item.phaseChangedAt))
      let morphProgress = min(1.0, CGFloat(elapsed / 0.36))
      let ringSweep = easeOutCubic(morphProgress) * (.pi * 2.0)

      // Celebratory expanding rainbow->emerald ripple on completion
      if elapsed < 0.55 {
        let rp = CGFloat(elapsed / 0.55)
        let ease = easeOutCubic(rp)
        let rippleR = r + ease * 8.0
        let rippleColor = (rp < 0.4)
          ? GoogleSpectrum.color(at: CGFloat(mediaTime * 0.5), alpha: (1.0 - ease) * 0.68)
          : emerald.withAlphaComponent((1.0 - ease) * 0.72)
        ctx.saveGState()
        ctx.setStrokeColor(rippleColor.cgColor)
        ctx.setLineWidth(max(0.5, 2.0 * (1.0 - ease)))
        ctx.addArc(center: center, radius: rippleR, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()
        ctx.restoreGState()
      }

      // Fade out residual rainbow bloom while Google Green ring closes
      if elapsed < 0.65, let glow = glowImage {
        let fadeOut = max(0, 1.0 - CGFloat(elapsed / 0.65))
        ctx.saveGState()
        ctx.setAlpha(alpha * 0.38 * fadeOut)
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: CGFloat(mediaTime * 2.4))
        let glowSize = slotSize * 1.05
        ctx.draw(glow, in: CGRect(x: -glowSize * 0.5, y: -glowSize * 0.5, width: glowSize, height: glowSize))
        ctx.restoreGState()
      }

      let popScale: CGFloat = (elapsed < 0.30)
        ? (1.0 + 0.16 * sin(CGFloat(elapsed / 0.30) * .pi))
        : 1.0

      ctx.saveGState()
      ctx.translateBy(x: center.x, y: center.y)
      ctx.scaleBy(x: popScale, y: popScale)
      ctx.translateBy(x: -center.x, y: -center.y)

      // Pure transparent center + glowing emerald closing ring
      ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 4.5, color: googleGreen.withAlphaComponent(0.58).cgColor)
      ctx.setStrokeColor(emerald.cgColor)
      ctx.setLineWidth(2.55)
      ctx.setLineCap(.round)
      ctx.addArc(
        center: center,
        radius: r,
        startAngle: -.pi * 0.5,
        endAngle: -.pi * 0.5 + ringSweep,
        clockwise: false
      )
      ctx.strokePath()

      // Animated Checkmark (✓) in crisp white with high-contrast shadow for light & dark wallpapers
      let checkRaw = max(0, min(1.0, CGFloat((elapsed - 0.08) / 0.24)))
      if checkRaw > 0.01 {
        let checkP = easeOutCubic(checkRaw)
        let p1 = CGPoint(x: center.x - 4.3, y: center.y + 0.3)
        let p2 = CGPoint(x: center.x - 1.0, y: center.y + 3.6)
        let p3 = CGPoint(x: center.x + 4.7, y: center.y - 3.0)

        let seg1Len = hypot(p2.x - p1.x, p2.y - p1.y)
        let seg2Len = hypot(p3.x - p2.x, p3.y - p2.y)
        let totalLen = seg1Len + seg2Len
        let drawLen = totalLen * checkP

        ctx.setShadow(offset: CGSize(width: 0, height: 0.9), blur: 3.0, color: NSColor.fromHex(0x064E3B, alpha: 0.58).cgColor)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.98).cgColor)
        ctx.setLineWidth(2.3)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.beginPath()
        ctx.move(to: p1)
        if drawLen <= seg1Len {
          let f = drawLen / seg1Len
          ctx.addLine(to: CGPoint(x: p1.x + (p2.x - p1.x) * f, y: p1.y + (p2.y - p1.y) * f))
        } else {
          ctx.addLine(to: p2)
          let f = min(1.0, (drawLen - seg1Len) / seg2Len)
          ctx.addLine(to: CGPoint(x: p2.x + (p3.x - p2.x) * f, y: p2.y + (p3.y - p2.y) * f))
        }
        ctx.strokePath()
      }
      ctx.restoreGState()

    case .cancelled:
      let amber = NSColor.fromHex(0xFBBF24)
      ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 3.5, color: NSColor.black.withAlphaComponent(0.30).cgColor)
      ctx.setStrokeColor(amber.cgColor)
      ctx.setLineWidth(2.2)
      ctx.setLineCap(.round)
      ctx.addArc(center: center, radius: r, startAngle: 0, endAngle: .pi * 2, clockwise: false)
      ctx.strokePath()

      ctx.beginPath()
      ctx.move(to: CGPoint(x: center.x - 3.8, y: center.y))
      ctx.addLine(to: CGPoint(x: center.x + 3.8, y: center.y))
      ctx.strokePath()
    }
  }

  static func drawOverflowPill(
    ctx: CGContext,
    count: Int,
    rect: CGRect,
    isHovered: Bool,
    mediaTime: CFTimeInterval
  ) {
    ctx.saveGState()
    defer { ctx.restoreGState() }

    let path = CGPath(roundedRect: rect, cornerWidth: rect.height * 0.5, cornerHeight: rect.height * 0.5, transform: nil)
    if isHovered {
      ctx.addPath(path)
      ctx.setFillColor(NSColor.white.withAlphaComponent(0.18).cgColor)
      ctx.fillPath()
    }

    // Animated rainbow stroke border around transparent +N pill
    if let conic = conicImage {
      let stroked = path.copy(strokingWithWidth: isHovered ? 1.8 : 1.4, lineCap: .round, lineJoin: .round, miterLimit: 1.0)
      ctx.saveGState()
      ctx.addPath(stroked)
      ctx.clip()
      ctx.translateBy(x: rect.midX, y: rect.midY)
      ctx.rotate(by: CGFloat(mediaTime * 2.2))
      let span = max(rect.width, rect.height) * 1.5
      ctx.draw(conic, in: CGRect(x: -span * 0.5, y: -span * 0.5, width: span, height: span))
      ctx.restoreGState()
    } else {
      ctx.addPath(path)
      ctx.setStrokeColor(NSColor.white.withAlphaComponent(isHovered ? 0.90 : 0.65).cgColor)
      ctx.setLineWidth(1.2)
      ctx.strokePath()
    }

    ctx.setShadow(offset: CGSize(width: 0, height: 0.9), blur: 2.8, color: NSColor.black.withAlphaComponent(0.58).cgColor)
    let label = "+\(count)" as NSString
    let attrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedDigitSystemFont(ofSize: 10.0, weight: .bold),
      .foregroundColor: NSColor.white.withAlphaComponent(0.98),
    ]
    let sz = label.size(withAttributes: attrs)
    let textPt = CGPoint(
      x: rect.midX - sz.width * 0.5,
      y: rect.midY - sz.height * 0.5
    )
    label.draw(at: textPt, withAttributes: attrs)
  }

  private static func easeOutCubic(_ x: CGFloat) -> CGFloat {
    let t = max(0, min(1, x))
    return 1 - pow(1 - t, 3)
  }

  private static func springOut(_ x: CGFloat, from start: CGFloat) -> CGFloat {
    let t = max(0, min(1, x))
    let c1: CGFloat = 1.70158
    let c3 = c1 + 1.0
    let eased = 1.0 + c3 * pow(t - 1.0, 3) + c1 * pow(t - 1.0, 2)
    return start + (1.0 - start) * eased
  }
}

// MARK: - Translucent Frosted White Floating Hover Tooltip Panel

@MainActor
final class HoverTooltipController {
  private var panel: NSPanel?
  private var cardView: HoverTooltipCardView?

  func show(item: TrackedCircleItem?, overflowItems: [TrackedCircleItem], slotScreenRect: CGRect) {
    if item == nil && overflowItems.isEmpty {
      hide()
      return
    }

    let (p, view) = ensurePanel()
    let size = view.configure(item: item, overflowItems: overflowItems)

    // Float 8pt to the RIGHT of the hovered circle, vertically centered with it
    var x = round(slotScreenRect.maxX + 8.0)
    var y = round(slotScreenRect.midY - size.height * 0.5)

    if let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: slotScreenRect.midX, y: slotScreenRect.midY)) }) ?? NSScreen.main {
      if x + size.width > screen.frame.maxX - 8 {
        x = round(slotScreenRect.minX - size.width - 8.0)
      }
      x = min(max(x, screen.frame.minX + 6), screen.frame.maxX - size.width - 6)
      y = min(max(y, screen.frame.minY + 6), screen.frame.maxY - size.height - 6)
    }

    p.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
    if !p.isVisible {
      p.alphaValue = 0.0
      p.orderFrontRegardless()
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = 0.12
        p.animator().alphaValue = 1.0
      }
    }
  }

  func hide() {
    guard let p = panel, p.isVisible else { return }
    p.orderOut(nil)
  }

  private func ensurePanel() -> (NSPanel, HoverTooltipCardView) {
    if let p = panel, let v = cardView {
      return (p, v)
    }
    let v = HoverTooltipCardView(frame: NSRect(x: 0, y: 0, width: 240, height: 32))
    let p = NSPanel(
      contentRect: v.frame,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = true
    p.ignoresMouseEvents = true
    p.level = .floating
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    p.hidesOnDeactivate = false
    p.isReleasedWhenClosed = false
    p.contentView = v
    self.panel = p
    self.cardView = v
    return (p, v)
  }
}

@MainActor
final class HoverTooltipCardView: NSView {
  private var singleItem: TrackedCircleItem?
  private var overflowItems: [TrackedCircleItem] = []

  override var isFlipped: Bool { true }

  func configure(item: TrackedCircleItem?, overflowItems: [TrackedCircleItem]) -> CGSize {
    self.singleItem = item
    self.overflowItems = overflowItems
    needsDisplay = true

    let font = NSFont.systemFont(ofSize: 12.0, weight: .medium)
    let monoFont = NSFont.monospacedDigitSystemFont(ofSize: 11.0, weight: .regular)

    if let item = item {
      let line = formattedLine(for: item)
      let textW = (line.mainText as NSString).size(withAttributes: [.font: font]).width
      let timeW = (line.timeText as NSString).size(withAttributes: [.font: monoFont]).width
      let totalW = ceil(12 + 8 + 7 + textW + 12 + timeW + 14)
      return CGSize(width: min(max(totalW, 136), 440), height: 32)
    } else {
      let rows = Array(overflowItems.prefix(6))
      var maxW: CGFloat = 156
      for r in rows {
        let line = formattedLine(for: r)
        let w = (line.mainText as NSString).size(withAttributes: [.font: font]).width
          + (line.timeText as NSString).size(withAttributes: [.font: monoFont]).width + 56
        if w > maxW { maxW = w }
      }
      let h = CGFloat(rows.count) * 23.0 + 12.0
      return CGSize(width: min(ceil(maxW), 440), height: ceil(h))
    }
  }

  private func formattedLine(for item: TrackedCircleItem) -> (mainText: String, timeText: String) {
    let proj = truncate(item.projectName.isEmpty ? "Workspace" : item.projectName, maxChars: 16)
    let conv = truncate(item.title.isEmpty ? "新对话" : item.title, maxChars: 28)
    let elapsed = DurationFormatter.formatElapsed(since: item.startedAt)
    let suffix: String
    switch item.phase {
    case .running:
      suffix = elapsed
    case .completed:
      suffix = "✓ 完成"
    case .cancelled:
      suffix = "已取消"
    }
    return ("\(proj) · \(conv)", suffix)
  }

  private func truncate(_ s: String, maxChars: Int) -> String {
    let clean = s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    guard clean.count > maxChars else { return clean }
    return String(clean.prefix(maxChars - 1)) + "…"
  }

  override func draw(_ dirtyRect: NSRect) {
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }

    let cardRect = bounds.insetBy(dx: 1.0, dy: 1.0)
    let radius: CGFloat = 9.0
    let path = CGPath(roundedRect: cardRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // Clean translucent white frosted pill (NO black backdrop)
    let bg = NSColor.white.withAlphaComponent(0.94)
    let border = NSColor.black.withAlphaComponent(0.08)

    ctx.addPath(path)
    ctx.setFillColor(bg.cgColor)
    ctx.fillPath()

    ctx.addPath(path)
    ctx.setStrokeColor(border.cgColor)
    ctx.setLineWidth(0.9)
    ctx.strokePath()

    let rows: [TrackedCircleItem]
    if let item = singleItem {
      rows = [item]
    } else {
      rows = Array(overflowItems.prefix(6))
    }

    let primaryText = NSColor.fromHex(0x18181B, alpha: 0.94)
    let secondaryText = NSColor.fromHex(0x52525B, alpha: 0.85)
    let emerald = ProjectAccent.emeraldLight

    let mainAttrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 12.0, weight: .medium),
      .foregroundColor: primaryText,
    ]

    let mediaTime = CACurrentMediaTime()
    for (idx, item) in rows.enumerated() {
      let rowY: CGFloat = (rows.count == 1)
        ? (bounds.height - 16.0) * 0.5
        : (6.0 + CGFloat(idx) * 23.0 + 3.0)

      let dotColor: NSColor
      switch item.phase {
      case .running:
        let frac = (mediaTime * 0.25 + Double(idx) * 0.14).truncatingRemainder(dividingBy: 1.0)
        dotColor = GoogleSpectrum.color(at: CGFloat(frac))
      case .completed:
        dotColor = emerald
      case .cancelled:
        dotColor = ProjectAccent.amberLight
      }
      ctx.setFillColor(dotColor.cgColor)
      ctx.fillEllipse(in: CGRect(x: 11.5, y: rowY + 4.5, width: 6.5, height: 6.5))

      let line = formattedLine(for: item)
      let timeColor = (item.phase == .completed) ? emerald : secondaryText
      let timeAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 11.0, weight: item.phase == .completed ? .semibold : .regular),
        .foregroundColor: timeColor,
      ]

      let timeStr = line.timeText as NSString
      let timeSz = timeStr.size(withAttributes: timeAttrs)
      let timeX = bounds.maxX - 11.5 - timeSz.width
      timeStr.draw(at: CGPoint(x: timeX, y: rowY), withAttributes: timeAttrs)

      let mainStr = line.mainText as NSString
      let maxMainW = max(40, timeX - 24.5 - 8.0)
      mainStr.draw(
        with: CGRect(x: 24.5, y: rowY, width: maxMainW, height: 18.0),
        options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
        attributes: mainAttrs
      )
    }
  }
}
