import Cocoa
import QuartzCore

// MARK: - Vertical Outer-Left Status-Mark Strip View (Pure Transparent + Floating White Ring UI)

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
  static let slotSize: CGFloat = 28.0
  static let ringRadius: CGFloat = 9.2
  static let slotSpacing: CGFloat = 8.0
  static let padV: CGFloat = 5.0
  static let stripWidth: CGFloat = 36.0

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
    guard itemCount > 0 else { return CGSize(width: stripWidth, height: 32) }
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
      return CGRect(x: x, y: y, width: Self.slotSize, height: 22.0)
    }
    let y = Self.padV + CGFloat(index) * (Self.slotSize + Self.slotSpacing)
    return CGRect(x: x, y: y, width: Self.slotSize, height: Self.slotSize)
  }

  private func hitSlot(at pt: CGPoint) -> Int? {
    guard !items.isEmpty else { return nil }
    let visCount = min(items.count, Self.maxVisibleCircles)
    for i in 0..<visCount {
      if slotRect(for: i).insetBy(dx: -3, dy: -2).contains(pt) {
        return i
      }
    }
    if items.count > Self.maxVisibleCircles {
      if slotRect(for: 999).insetBy(dx: -3, dy: -2).contains(pt) {
        return 999
      }
    }
    return nil
  }

  // MARK: - Pure Transparent Background + Floating White React Bits Status-Mark

  override func draw(_ dirtyRect: NSRect) {
    guard let ctx = NSGraphicsContext.current?.cgContext, !items.isEmpty else { return }
    let now = Date()
    let t = CACurrentMediaTime()

    let visCount = min(items.count, Self.maxVisibleCircles)
    for i in 0..<visCount {
      let item = items[i]
      let rect = slotRect(for: i)
      let isHovered = (hoveredIndex == i)
      drawStatusMarkGlyph(ctx: ctx, item: item, slotRect: rect, isHovered: isHovered, now: now, mediaTime: t)
    }

    if items.count > Self.maxVisibleCircles {
      let overflowCount = items.count - Self.maxVisibleCircles
      let pillRect = slotRect(for: 999)
      drawOverflowPill(ctx: ctx, count: overflowCount, rect: pillRect, isHovered: hoveredIndex == 999)
    }
  }

  private func drawStatusMarkGlyph(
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

    // 1. Entry & Exit Scale / Alpha Envelope
    let age = max(0, now.timeIntervalSince(item.appearedAt))
    var scale: CGFloat = 1.0
    var alpha: CGFloat = 1.0

    if age < 0.25 {
      let p = CGFloat(age / 0.25)
      scale = springOut(p, from: 0.38)
      alpha = min(1.0, p * 1.65)
    }

    if item.isRemoving, let remStart = item.removeStartedAt {
      let remElapsed = max(0, now.timeIntervalSince(remStart))
      let p = min(1.0, CGFloat(remElapsed / 0.22))
      let ease = p * p
      scale *= (1.0 - 0.68 * ease)
      alpha *= (1.0 - ease)
    }

    if isHovered {
      scale *= 1.12
    }

    ctx.translateBy(x: center.x, y: center.y)
    ctx.scaleBy(x: scale, y: scale)
    ctx.translateBy(x: -center.x, y: -center.y)
    ctx.setAlpha(alpha)

    // Soft ambient shadow directly on strokes (NO dark filled background circle!)
    ctx.setShadow(
      offset: CGSize(width: 0, height: 1),
      blur: isHovered ? 5.5 : 3.5,
      color: NSColor.black.withAlphaComponent(isHovered ? 0.45 : 0.35).cgColor
    )

    // Subtle pure-white translucent hover halo only when cursor is on the circle
    if isHovered {
      ctx.saveGState()
      ctx.setShadow(offset: .zero, blur: 0, color: nil)
      ctx.setFillColor(NSColor.white.withAlphaComponent(0.16).cgColor)
      ctx.fillEllipse(in: slotRect.insetBy(dx: 1.0, dy: 1.0))
      ctx.restoreGState()
    }

    let r = Self.ringRadius
    let lineWidth: CGFloat = 2.15

    switch item.phase {
    case .running:
      // Pure floating white dashed track ring (React Bits Status-Mark geometry)
      let dashCircumference = 2.0 * CGFloat.pi * r
      let dashUnit = dashCircumference / 8.0
      ctx.saveGState()
      ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.36).cgColor)
      ctx.setLineWidth(1.65)
      ctx.setLineCap(.round)
      let dashes: [CGFloat] = [dashUnit * 0.46, dashUnit * 0.54]
      ctx.setLineDash(phase: 0, lengths: dashes)
      ctx.addArc(center: center, radius: r, startAngle: 0, endAngle: .pi * 2, clockwise: false)
      ctx.strokePath()
      ctx.restoreGState()

      // Luminous pure-white spinning progress arc with breathing sweep
      let seedOffset = Double(abs(item.id.hashValue % 360)) * (.pi / 180.0)
      let rotSpeed = 5.3
      let baseAngle = CGFloat(mediaTime * rotSpeed + seedOffset)
      let sweepWave = CGFloat((sin(mediaTime * 3.1 + seedOffset) + 1.0) * 0.5)
      let sweepAngle = (.pi * 0.44) + sweepWave * (.pi * 0.72)

      ctx.saveGState()
      ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.98).cgColor)
      ctx.setLineWidth(lineWidth)
      ctx.setLineCap(.round)
      ctx.addArc(
        center: center,
        radius: r,
        startAngle: baseAngle,
        endAngle: baseAngle + sweepAngle,
        clockwise: false
      )
      ctx.strokePath()
      ctx.restoreGState()

      // Subtle floating white center dot for the currently viewed conversation
      if item.isCurrentConversation {
        let pulse = CGFloat(0.65 + 0.35 * sin(mediaTime * 3.6))
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.92 * pulse).cgColor)
        let dotR: CGFloat = 2.2
        ctx.fillEllipse(in: CGRect(x: center.x - dotR, y: center.y - dotR, width: dotR * 2, height: dotR * 2))
      }

    case .completed:
      // Pure transparent-center emerald-white checkmark morph
      let emerald = NSColor.fromHex(0x34D399)
      let elapsed = max(0, now.timeIntervalSince(item.phaseChangedAt))
      let morphProgress = min(1.0, CGFloat(elapsed / 0.34))
      let ringSweep = easeOutCubic(morphProgress) * (.pi * 2.0)

      let popScale: CGFloat = (elapsed < 0.28)
        ? (1.0 + 0.14 * sin(CGFloat(elapsed / 0.28) * .pi))
        : 1.0

      ctx.saveGState()
      ctx.translateBy(x: center.x, y: center.y)
      ctx.scaleBy(x: popScale, y: popScale)
      ctx.translateBy(x: -center.x, y: -center.y)

      ctx.setStrokeColor(emerald.cgColor)
      ctx.setLineWidth(2.1)
      ctx.setLineCap(.round)
      ctx.addArc(
        center: center,
        radius: r,
        startAngle: -.pi * 0.5,
        endAngle: -.pi * 0.5 + ringSweep,
        clockwise: false
      )
      ctx.strokePath()

      // Animated Checkmark (✓) in crisp white-mint stroke
      let checkRaw = max(0, min(1.0, CGFloat((elapsed - 0.07) / 0.24)))
      if checkRaw > 0.01 {
        let checkP = easeOutCubic(checkRaw)
        let p1 = CGPoint(x: center.x - 4.0, y: center.y + 0.3)
        let p2 = CGPoint(x: center.x - 0.9, y: center.y + 3.3)
        let p3 = CGPoint(x: center.x + 4.4, y: center.y - 2.8)

        let seg1Len = hypot(p2.x - p1.x, p2.y - p1.y)
        let seg2Len = hypot(p3.x - p2.x, p3.y - p2.y)
        let totalLen = seg1Len + seg2Len
        let drawLen = totalLen * checkP

        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.98).cgColor)
        ctx.setLineWidth(2.15)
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
      ctx.setStrokeColor(amber.cgColor)
      ctx.setLineWidth(2.0)
      ctx.setLineCap(.round)
      ctx.addArc(center: center, radius: r, startAngle: 0, endAngle: .pi * 2, clockwise: false)
      ctx.strokePath()

      ctx.beginPath()
      ctx.move(to: CGPoint(x: center.x - 3.6, y: center.y))
      ctx.addLine(to: CGPoint(x: center.x + 3.6, y: center.y))
      ctx.strokePath()
    }
  }

  private func drawOverflowPill(
    ctx: CGContext,
    count: Int,
    rect: CGRect,
    isHovered: Bool
  ) {
    ctx.saveGState()
    defer { ctx.restoreGState() }

    ctx.setShadow(
      offset: CGSize(width: 0, height: 1),
      blur: 3.0,
      color: NSColor.black.withAlphaComponent(0.32).cgColor
    )

    let path = CGPath(roundedRect: rect, cornerWidth: rect.height * 0.5, cornerHeight: rect.height * 0.5, transform: nil)
    if isHovered {
      ctx.addPath(path)
      ctx.setFillColor(NSColor.white.withAlphaComponent(0.18).cgColor)
      ctx.fillPath()
    }

    ctx.addPath(path)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(isHovered ? 0.85 : 0.55).cgColor)
    ctx.setLineWidth(1.1)
    ctx.strokePath()

    let label = "+\(count)" as NSString
    let attrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold),
      .foregroundColor: NSColor.white.withAlphaComponent(0.96),
    ]
    let sz = label.size(withAttributes: attrs)
    let textPt = CGPoint(
      x: rect.midX - sz.width * 0.5,
      y: rect.midY - sz.height * 0.5
    )
    label.draw(at: textPt, withAttributes: attrs)
  }

  private func easeOutCubic(_ x: CGFloat) -> CGFloat {
    let t = max(0, min(1, x))
    return 1 - pow(1 - t, 3)
  }

  private func springOut(_ x: CGFloat, from start: CGFloat) -> CGFloat {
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
    let bg = NSColor.white.withAlphaComponent(0.92)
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

    for (idx, item) in rows.enumerated() {
      let rowY: CGFloat = (rows.count == 1)
        ? (bounds.height - 16.0) * 0.5
        : (6.0 + CGFloat(idx) * 23.0 + 3.0)

      let dotColor: NSColor
      switch item.phase {
      case .running:
        dotColor = ProjectAccent.forProject(item.projectName.isEmpty ? item.projectId : item.projectName).stroke(isDark: false)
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
