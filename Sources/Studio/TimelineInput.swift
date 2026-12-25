import SwiftUI

enum TimelineEvent: Equatable {
  case press
  case beginInspection
  case hover(CGPoint)
  case leave
  case stage(CGPoint)
  case unstage
  case commit(CGPoint)
  case pan(CGFloat)
  case coast(CGFloat)
  case zoom(CGFloat, CGFloat)
  case rangeStart(CGPoint)
  case resizeStart(RangeEdge, CGPoint)
  case rangeDrag(CGPoint)
  case rangeEnd(CGPoint?)
  case reorderStart(CGPoint)
  case reorderDrag(CGPoint)
  case reorderEnd(CGPoint?)
}

struct TimelineInput {
  let moveTool: Bool
  let isHandle: (CGPoint) -> Bool
  var rangeHandle: (CGPoint, Bool) -> RangeEdge? = { _, _ in nil }
  var canSelect: (CGPoint) -> Bool = { _ in false }
  var canMove: (CGPoint) -> Bool = { _ in true }
  let event: (TimelineEvent) -> Void
}

/// One arbitration path for fingers, stylus and mouse. Only a completed seek
/// sends .commit. A pan, range selection, clip move or pinch never seeks.
@MainActor
final class TimelineGestureDriver {
  private enum Mode { case idle, pressed, inspecting, panning, selecting, moving }
  private var mode = Mode.idle
  var input: TimelineInput?
  var size = CGSize.zero
  var idle: Bool { mode == .idle }
  private var origin = CGPoint.zero
  private var last = CGPoint.zero
  private var sampledAt: TimeInterval = 0
  private var velocity: CGFloat = 0
  private var threshold: CGFloat = 0
  private var grabbed = false
  private var handle = false
  private var selectable = false
  private var moved = false
  private var hold: Task<Void, Never>?
  private var singleTap: Task<Void, Never>?
  private var tapPoint: CGPoint?
  private var newerHover = false
  private var doubleTapDelay: Duration = .milliseconds(350)

  private func inside(_ point: CGPoint) -> Bool {
    CGRect(origin: .zero, size: size).contains(point)
  }

  private func send(_ event: TimelineEvent) {
    input?.event(event)
  }

  func hover(_ point: CGPoint?) {
    guard idle else { return }
    if tapPoint != nil { newerHover = true }
    if let point, inside(point) { send(.hover(point)) } else { send(.leave) }
  }

  func down(_ p: CGPoint, time: TimeInterval, mouse: Bool, double: Bool, panOnly: Bool = false) {
    guard idle, inside(p), let input else { return }
    // A second tap close to the first belongs to the move gesture even
    // when the platform does not supply a tap count for pointer events.
    let repeated = tapPoint.map { hypot(p.x - $0.x, p.y - $0.y) < 20 } ?? false
    cancelTap()
    send(.press)
    mode = .pressed
    origin = p
    last = p
    sampledAt = time
    velocity = 0
    moved = false
    threshold = mouse ? 3 : 7
    #if os(macOS)
      doubleTapDelay = mouse ? .seconds(NSEvent.doubleClickInterval) : .milliseconds(350)
    #endif
    // Resolve the intent once, before the pointer can cross another row or
    // hover magnification changes the geometry beneath a stationary press.
    if !panOnly, let edge = input.rangeHandle(p, mouse) {
      // Capture even a sub-threshold drag. A single frame may be only one
      // point wide, and a long hold on a grip must never move the clip.
      mode = .selecting
      send(.resizeStart(edge, p))
      return
    }
    let movable = !panOnly && input.canMove(p)
    handle = movable && input.isHandle(p)
    grabbed = movable && (input.moveTool || double || repeated || (mouse && handle))
    selectable = !panOnly && !handle && !grabbed && input.canSelect(p)
    if input.moveTool && movable {
      beginMove()
      return
    }
    guard !mouse || handle else { return }
    hold = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(320)) } catch { return }
      guard let self, self.mode == .pressed, self.inside(self.last) else { return }
      if self.handle || self.grabbed {
        self.beginMove()
      } else {
        self.mode = .inspecting
        self.send(.beginInspection)
        self.send(.hover(self.last))
      }
    }
  }

  private func beginMove() {
    mode = .moving
    // Resolve the dragged clip in the current, possibly magnified geometry.
    send(.reorderStart(origin))
    send(.leave)
  }

  // A range stays on its original clip when crossing rows or leaving the
  // viewport. Keep the final x inside the timeline's half-open bounds.
  private func rangePoint(_ p: CGPoint) -> CGPoint {
    CGPoint(x: max(0, min(size.width.nextDown, p.x)), y: p.y)
  }

  func drag(_ p: CGPoint, time: TimeInterval) {
    guard !idle else { return }
    if hypot(p.x - origin.x, p.y - origin.y) >= threshold { moved = true }
    if mode == .pressed && moved {
      hold?.cancel()
      if grabbed {
        beginMove()
      } else if selectable {
        mode = .selecting
        send(.rangeStart(origin))
      } else {
        mode = .panning
        send(.leave)
        last = origin
      }
    }
    switch mode {
    case .panning:
      let dx = p.x - last.x
      let dt = max(1.0 / 240, time - sampledAt)
      let speed = dx / CGFloat(dt)
      velocity = dt > 0.1 ? speed : 0.64 * velocity + 0.36 * speed
      sampledAt = time
      if dx != 0 { send(.pan(dx)) }
    case .selecting: send(.rangeDrag(rangePoint(p)))
    case .moving: send(.reorderDrag(p))
    case .inspecting: send(inside(p) ? .hover(p) : .leave)
    case .idle, .pressed: break
    }
    last = p
  }

  func up(_ p: CGPoint, time: TimeInterval) {
    guard !idle else { return }
    hold?.cancel()
    if p != last { drag(p, time: time) }
    let finished = mode
    mode = .idle
    switch finished {
    case .pressed:
      guard inside(p) else {
        send(.leave)
        return
      }
      // Defer a single tap just long enough to distinguish double-tap drag.
      // Record the frame now, while the original time mapping is still active.
      tapPoint = p
      newerHover = false
      send(.stage(p))
      singleTap = Task { [weak self, doubleTapDelay] in
        do { try await Task.sleep(for: doubleTapDelay) } catch { return }
        guard let self, self.tapPoint == p else { return }
        self.tapPoint = nil
        self.send(.commit(p))
        if !self.newerHover { self.send(.leave) }
      }
    case .inspecting:
      if inside(p) {
        send(.stage(p))
        send(.commit(p))
      }
      send(.leave)
    case .panning:
      let v = time - sampledAt > 0.09 ? 0 : min(5000, max(-5000, velocity))
      send(.coast(v))
    case .moving:
      send(.reorderEnd(moved && inside(p) ? p : nil))
    case .selecting:
      send(.rangeEnd(rangePoint(p)))
      if !inside(p) { send(.leave) }
    case .idle: break
    }
  }

  private func cancelTap() {
    guard tapPoint != nil else { return }
    singleTap?.cancel()
    tapPoint = nil
    send(.unstage)
  }

  func cancel() {
    hold?.cancel()
    cancelTap()
    if mode == .moving { send(.reorderEnd(nil)) }
    if mode == .selecting { send(.rangeEnd(nil)) }
    mode = .idle
    send(.coast(0))
    send(.leave)
  }

  func wheel(_ delta: CGFloat) {
    if !idle || tapPoint != nil { cancel() }
    send(.leave)
    send(.pan(delta))
  }

  func zoom(_ factor: CGFloat, anchor: CGFloat) {
    guard factor.isFinite, factor > 0, anchor.isFinite else { return }
    if !idle || tapPoint != nil { cancel() }
    // The zoom handler needs the current lens to resolve its anchor before dismissing it.
    send(.zoom(factor, min(size.width, max(0, anchor))))
  }
}

#if os(macOS)
  extension TimelineInput: NSViewRepresentable {
    func makeNSView(context: Context) -> TimelineInputView { TimelineInputView() }
    func updateNSView(_ view: TimelineInputView, context: Context) {
      view.driver.input = self
    }
    static func dismantleNSView(_ view: TimelineInputView, coordinator: ()) {
      view.driver.input = nil
      view.driver.cancel()
    }
  }

  final class TimelineInputView: NSView {
    let driver = TimelineGestureDriver()
    private var area: NSTrackingArea?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      NotificationCenter.default.removeObserver(
        self, name: NSWindow.didResignKeyNotification, object: nil)
      if let window {
        NotificationCenter.default.addObserver(
          self, selector: #selector(interrupted(_:)), name: NSWindow.didResignKeyNotification,
          object: window)
      }
    }

    @objc private func interrupted(_ note: Notification) { driver.cancel() }
    override func cancelOperation(_ sender: Any?) { driver.cancel() }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      // An inVisibleRect area follows layout automatically. Re-registering
      // on every layout can cause synthetic exits during live magnification.
      guard area == nil else { return }
      let replacement = NSTrackingArea(
        rect: .zero,
        options: [.activeInKeyWindow, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect],
        owner: self, userInfo: nil)
      addTrackingArea(replacement)
      area = replacement
    }

    private func position(_ event: NSEvent) -> CGPoint {
      driver.size = bounds.size
      return convert(event.locationInWindow, from: nil)
    }
    override func mouseEntered(with event: NSEvent) { driver.hover(position(event)) }
    override func mouseExited(with event: NSEvent) { driver.hover(nil) }
    override func mouseMoved(with event: NSEvent) { driver.hover(position(event)) }
    override func mouseDown(with event: NSEvent) {
      window?.makeFirstResponder(self)
      driver.down(
        position(event), time: event.timestamp, mouse: true, double: event.clickCount == 2,
        panOnly: event.modifierFlags.contains(.option))
    }
    override func mouseDragged(with event: NSEvent) {
      driver.drag(position(event), time: event.timestamp)
    }
    override func mouseUp(with event: NSEvent) { driver.up(position(event), time: event.timestamp) }

    override func scrollWheel(with event: NSEvent) {
      guard driver.idle else { return }
      let x = event.scrollingDeltaX
      let y = event.scrollingDeltaY
      let delta = (abs(x) > abs(y) ? x : y) * (event.hasPreciseScrollingDeltas ? 1 : 28)
      if !event.modifierFlags.intersection([.command, .option]).isEmpty {
        driver.zoom(exp(min(0.5, max(-0.5, delta * 0.006))), anchor: position(event).x)
      } else {
        driver.wheel(delta)
      }
    }
    override func magnify(with event: NSEvent) {
      driver.zoom(max(0.05, 1 + event.magnification), anchor: position(event).x)
    }
  }
#else
  extension TimelineInput: UIViewRepresentable {
    func makeUIView(context: Context) -> TimelineInputView { TimelineInputView() }
    func updateUIView(_ view: TimelineInputView, context: Context) {
      view.driver.input = self
    }
    static func dismantleUIView(_ view: TimelineInputView, coordinator: ()) {
      view.driver.input = nil
      view.driver.cancel()
    }
  }

  final class TimelineInputView: UIView {
    let driver = TimelineGestureDriver()
    private var touches = Set<UITouch>()
    private var multiTouch = false
    override init(frame: CGRect) {
      super.init(frame: frame)
      isMultipleTouchEnabled = true
      isOpaque = false
      let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:)))
      let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
      pinch.cancelsTouchesInView = false
      pinch.delaysTouchesEnded = false
      let scroll = UIPanGestureRecognizer(target: self, action: #selector(scrolled(_:)))
      scroll.allowedScrollTypesMask = .all
      scroll.allowedTouchTypes = []
      scroll.cancelsTouchesInView = false
      for gesture in [hover, pinch, scroll] { addGestureRecognizer(gesture) }
      NotificationCenter.default.addObserver(
        self, selector: #selector(interrupted(_:)),
        name: UIApplication.willResignActiveNotification, object: nil)
    }
    required init?(coder: NSCoder) { nil }
    @objc private func interrupted(_ note: Notification) { clearTouches() }
    private func clearTouches() {
      driver.cancel()
      multiTouch = false
      touches.removeAll()
    }
    @objc private func hovered(_ recognizer: UIHoverGestureRecognizer) {
      guard touches.isEmpty else { return }
      driver.size = bounds.size
      let active = recognizer.state == .began || recognizer.state == .changed
      driver.hover(active ? recognizer.location(in: self) : nil)
    }
    @objc private func pinched(_ recognizer: UIPinchGestureRecognizer) {
      guard recognizer.state == .began || recognizer.state == .changed else { return }
      driver.size = bounds.size
      driver.zoom(recognizer.scale, anchor: recognizer.location(in: self).x)
      recognizer.scale = 1
    }
    @objc private func scrolled(_ recognizer: UIPanGestureRecognizer) {
      guard driver.idle, touches.isEmpty else { return }
      let delta = recognizer.translation(in: self)
      recognizer.setTranslation(.zero, in: self)
      driver.wheel(abs(delta.x) > abs(delta.y) ? delta.x : delta.y)
    }
    override func touchesBegan(_ new: Set<UITouch>, with event: UIEvent?) {
      touches.formUnion(new)
      driver.size = bounds.size
      if touches.count > 1 {
        multiTouch = true
        driver.cancel()
      } else if let finger = new.first {
        driver.down(
          finger.location(in: self), time: finger.timestamp,
          mouse: finger.type == .indirectPointer, double: finger.tapCount == 2)
      }
    }
    override func touchesMoved(_ changed: Set<UITouch>, with event: UIEvent?) {
      guard !multiTouch, let finger = changed.first, touches.contains(finger) else { return }
      driver.size = bounds.size
      driver.drag(finger.location(in: self), time: finger.timestamp)
    }
    override func touchesEnded(_ ended: Set<UITouch>, with event: UIEvent?) {
      if !multiTouch, let finger = ended.first, touches.contains(finger) {
        driver.size = bounds.size
        driver.up(finger.location(in: self), time: finger.timestamp)
      }
      touches.subtract(ended)
      if touches.isEmpty { multiTouch = false }
    }
    override func touchesCancelled(_ cancelled: Set<UITouch>, with event: UIEvent?) {
      clearTouches()
    }
  }
#endif
