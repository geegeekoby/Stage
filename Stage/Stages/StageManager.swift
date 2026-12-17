import UIKit

enum StageSlot {
    case top, bottom
    var other: StageSlot { self == .top ? .bottom : .top }
}

enum DemoKind: String {
    case notes, chat
    var title: String { self == .notes ? "Notes (demo)" : "Chat (demo)" }
    var symbol: String { self == .notes ? "note.text" : "bubble.left.and.bubble.right.fill" }
}

enum PickerChoice {
    case demo(DemoKind)
    case guest(GuestApp)
}

enum StageContent: Equatable {
    case picker
    case demo(DemoKind)
    case guest(String)
}

final class StageCard {
    let id = UUID()
    var slot: StageSlot
    var content: StageContent = .picker
    var title = "New Stage"
    var icon: UIImage?
    let picker: PickerWindow
    let grabber: GrabberWindow
    let corner: CornerHandleWindow
    let rim: RimWindow
    var demoWindows: [DemoKind: UIWindow] = [:]
    var guestWindows: [UIWindow] = []
    var chip: CornerChipWindow?
    var minimised = false
    var lastFocus = Date()
    var frame: CGRect = .zero

    init(slot: StageSlot, picker: PickerWindow, grabber: GrabberWindow, corner: CornerHandleWindow, rim: RimWindow) {
        self.slot = slot
        self.picker = picker
        self.grabber = grabber
        self.corner = corner
        self.rim = rim
    }

    var contentWindows: [UIWindow] {
        switch content {
        case .picker: return [picker]
        case .demo(let kind): return demoWindows[kind].map { [$0] } ?? []
        case .guest: return guestWindows
        }
    }
    var allWindows: [UIWindow] { contentWindows + [rim, grabber, corner] }
}

/// Dynamic Stage's card model inside one app:
///  - pull up from the bottom-right corner (or use the edge tab) for a new stage with the picker in it
///  - one card floats in its half; two cards make a split screen with a resize bar between them
///  - grabber: drag down to put a card away, drag across the middle to move it to the other half
///  - bottom-right corner: drag down to put it away, drag inward to drop the app and get the picker back
///  - minimised cards sit in their corner and come back with a tap
///  - only the card being typed in lifts above the keyboard; the others slide off the side.
///    iOS's keyboard owner (first responder + keyboard frame) is the only source of truth.
final class StageManager: NSObject, UIGestureRecognizerDelegate {
    static let shared = StageManager()
    static let didChange = Notification.Name("StageManagerDidChange")

    private weak var scene: UIWindowScene?
    private(set) var cards: [StageCard] = []
    private var parkedGuests: [String: [UIWindow]] = [:]
    private var splitRatio: CGFloat = 0.5
    private var keyboardHeight: CGFloat = 0
    private weak var typingCard: StageCard?
    private var divider: DividerWindow?
    private var edgeTab: EdgeTabWindow?
    private var strip: StripWindow?
    private var peek: PeekWindow?
    private var homeEdge: HomeEdgeWindow?
    private var homeStart: CGPoint = .zero
    private var dragStart: CGPoint = .zero
    private var dragOrigin: CGRect = .zero
    private var cornerMode = 0
    private var hotCornerStart: CGPoint = .zero
    var pendingReload: (GuestApp, StageCard)?

    private var screen: CGRect { scene?.coordinateSpace.bounds ?? UIScreen.main.bounds }

    func attach(scene: UIWindowScene) {
        self.scene = scene
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(keyboardWillChangeFrame(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardWillHide(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
        center.addObserver(self, selector: #selector(windowDidBecomeKey(_:)), name: UIWindow.didBecomeKeyNotification, object: nil)
        STGuestRuntime.shared.windowAdopted = { [weak self] guest, window in self?.adopt(window, for: guest) }

        let divider = DividerWindow(windowScene: scene)
        divider.configure()
        divider.onPan = { [weak self] recognizer in self?.dividerPan(recognizer) }
        divider.windowLevel = level(30)
        divider.isHidden = true
        self.divider = divider

        let tab = EdgeTabWindow(windowScene: scene)
        tab.configure()
        tab.onTap = { [weak self] in self?.toggleStrip() }
        tab.onHold = { [weak self] in self?.newStage() }
        tab.windowLevel = level(400)
        tab.frame = CGRect(x: screen.width - 22, y: screen.height * 0.36, width: 22, height: 96)
        tab.isHidden = false
        edgeTab = tab

        let home = HomeEdgeWindow(windowScene: scene)
        home.configure()
        home.windowLevel = level(390)
        home.onPan = { [weak self] recognizer in self?.homePan(recognizer) }
        home.isHidden = false
        homeEdge = home
        placeHomeEdge()
    }

    private func placeHomeEdge() {
        // Leave the bottom-right corner to the pull-up-for-a-new-stage gesture.
        let height = max(StageLayout.homeIndicatorClearance(screen), 24)
        homeEdge?.frame = CGRect(x: 0, y: screen.height - height, width: screen.width - StageLayout.triggerWidth, height: height)
    }

    /// Swipe up from the bottom edge: put every visible stage away, showing Stage's home screen.
    private func homePan(_ recognizer: UIPanGestureRecognizer) {
        let point = screenPoint(recognizer)
        if recognizer.state == .began { homeStart = point; return }
        guard recognizer.state == .ended else { return }
        let dy = point.y - homeStart.y
        let velocity = recognizer.velocity(in: nil).y
        guard dy < -24 || velocity < -400 else { return }
        let visible = cards.filter { !$0.minimised }
        guard !visible.isEmpty else { return }
        StageLog.write("Home swipe: putting \(visible.count) stage(s) away")
        for card in visible { minimise(card, relayout: false) }
        layout(animated: true)
        notify()
    }

    func installHotCorner(on window: UIWindow) {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(hotCornerPan(_:)))
        pan.name = "stage.hotcorner"
        pan.delegate = self
        window.addGestureRecognizer(pan)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer.name == "stage.hotcorner", let view = gestureRecognizer.view else { return true }
        let point = gestureRecognizer.location(in: view)
        return point.x > view.bounds.width - StageLayout.triggerWidth && point.y > view.bounds.height - StageLayout.triggerHeight - 30
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        gestureRecognizer.name == "stage.focus"
    }

    // MARK: Creating stages

    @discardableResult
    func newStage(slot preferred: StageSlot? = nil, from start: CGRect? = nil) -> StageCard? {
        guard let scene = scene else { return nil }
        hideStrip()
        let slot = claimSlot(preferred, excluding: nil)
        let picker = PickerWindow(windowScene: scene)
        let grabber = GrabberWindow(windowScene: scene)
        grabber.configure()
        let corner = CornerHandleWindow(windowScene: scene)
        corner.configure()
        let rim = RimWindow(windowScene: scene)
        rim.configure()
        let card = StageCard(slot: slot, picker: picker, grabber: grabber, corner: corner, rim: rim)
        rim.onPan = { [weak self, weak card] recognizer in if let card = card { self?.grabberPan(recognizer, card) } }
        picker.configure(onPick: { [weak self, weak card] choice in
            if let card = card { self?.load(choice, into: card) }
        }, onClose: { [weak self, weak card] in
            if let card = card { self?.close(card) }
        })
        grabber.onPan = { [weak self, weak card] recognizer in if let card = card { self?.grabberPan(recognizer, card) } }
        corner.onPan = { [weak self, weak card] recognizer in if let card = card { self?.cornerPan(recognizer, card) } }
        prepare(picker)
        let resting = StageLayout.restingFrame(screen, slot: slot, topInset: StageLayout.statusBarClearance(screen))
        let startFrame = start ?? resting.offsetBy(dx: 0, dy: screen.height)
        picker.frame = startFrame
        card.frame = startFrame
        grabber.isHidden = false
        corner.isHidden = false
        rim.isHidden = false
        cards.append(card)
        layout(animated: true)
        notify()
        return card
    }

    func open(app: GuestApp) throws {
        if let existing = cards.first(where: { $0.content == .guest(app.id) }) {
            restore(existing)
            return
        }
        if let card = newStage() { load(.guest(app), into: card) }
    }

    /// The preferred half if it's free, otherwise the other half, otherwise the
    /// least recently used card goes to its corner.
    private func claimSlot(_ preferred: StageSlot?, excluding card: StageCard?) -> StageSlot {
        let visible = cards.filter { !$0.minimised && $0 !== card }
        let wanted = preferred ?? .bottom
        if !visible.contains(where: { $0.slot == wanted }) { return wanted }
        if !visible.contains(where: { $0.slot == wanted.other }) { return wanted.other }
        if let oldest = visible.min(by: { $0.lastFocus < $1.lastFocus }) {
            let slot = oldest.slot
            minimise(oldest, relayout: false)
            return slot
        }
        return wanted
    }

    func load(_ choice: PickerChoice, into card: StageCard) {
        switch choice {
        case .demo(let kind):
            let window = card.demoWindows[kind] ?? makeDemoWindow(kind)
            card.demoWindows[kind] = window
            switchContent(of: card, to: .demo(kind), windows: [window], title: kind.title, icon: UIImage(systemName: kind.symbol))
        case .guest(let app):
            if let other = cards.first(where: { $0 !== card && $0.content == .guest(app.id) }) {
                restore(other)
                return
            }
            var windows = parkedGuests.removeValue(forKey: app.id) ?? []
            if windows.isEmpty {
                if let running = GuestLibrary.shared.runningCopy(of: app) {
                    StageLog.write("Not loading \(app.id): another copy (\(running.id)) of \(app.bundleID) is already running")
                    card.picker.showError("\(running.name) is another copy of this app and it's already running. iOS only lets Stage load one copy of the same app at a time, so close Stage fully and reopen it to switch copies. Different apps can run side by side.")
                    return
                }
                if GuestLibrary.shared.needsRepair(app) {
                    StageLog.durable("\(app.bundleID) was prepared by an older Stage (MH_PIE still set); preparing it again first")
                    pendingReload = (app, card)
                    NotificationCenter.default.post(name: GuestLibrary.needsReprepare, object: app)
                    card.picker.showError("\(app.name) was prepared by an older Stage and needs preparing again. Stage is doing that now.")
                    return
                }
                if let problem = GuestLibrary.logSignatureDiagnosis(for: app, password: CertificateStore.shared.sessionPassword) {
                    StageLog.durable("Not loading \(app.bundleID): \(problem)")
                    card.picker.showError(problem + " Fix: install Stage again from Assign using the certificate you exported, then import that same .p12 into Stage and prepare \(app.name) again.")
                    return
                }
                do {
                    windows = try STGuestRuntime.shared.launch(GuestLibrary.shared.runtimeGuest(for: app))
                } catch {
                    StageLog.write("Opening \(app.bundleID) failed: \(error.localizedDescription)")
                    card.picker.showError(error.localizedDescription)
                    return
                }
            }
            guard !windows.isEmpty else {
                card.picker.showError("\(app.name) started but hasn't shown a window yet.")
                return
            }
            let old = card.contentWindows
            card.guestWindows = windows
            hide(old.filter { !windows.contains($0) })
            switchContent(of: card, to: .guest(app.id), windows: windows, title: app.name, icon: GuestLibrary.shared.icon(for: app))
        }
    }

    private func switchContent(of card: StageCard, to content: StageContent, windows: [UIWindow], title: String, icon: UIImage?) {
        let old = card.contentWindows
        card.content = content
        card.title = title
        card.icon = icon
        for window in windows {
            prepare(window)
            window.frame = card.frame
        }
        hide(old.filter { !windows.contains($0) })
        card.lastFocus = Date()
        layout(animated: false)
        windows.first?.makeKey()
        notify()
    }

    func backToPicker(_ card: StageCard) {
        guard card.content != .picker else { return }
        let old = card.contentWindows
        if case .guest(let id) = card.content {
            parkedGuests[id] = card.guestWindows
            card.guestWindows = []
        }
        hide(old)
        switchContent(of: card, to: .picker, windows: [card.picker], title: "New Stage", icon: nil)
    }

    private func hide(_ windows: [UIWindow]) {
        for window in windows {
            window.endEditing(true)
            window.isHidden = true
        }
    }

    private func makeDemoWindow(_ kind: DemoKind) -> UIWindow {
        let window = DemoAppWindow(windowScene: scene!)
        window.configure(kind: kind)
        return window
    }

    private func prepare(_ window: UIWindow) {
        window.layer.cornerRadius = StageLayout.cardRadius
        window.layer.cornerCurve = .continuous
        window.layer.masksToBounds = true
        if window.gestureRecognizers?.contains(where: { $0.name == "stage.focus" }) != true {
            let tap = UITapGestureRecognizer(target: self, action: #selector(contentTapped(_:)))
            tap.name = "stage.focus"
            tap.cancelsTouchesInView = false
            tap.delaysTouchesBegan = false
            tap.delaysTouchesEnded = false
            tap.delegate = self
            window.addGestureRecognizer(tap)
        }
        reveal(window)
    }

    private func reveal(_ window: UIWindow) {
        window.transform = .identity
        window.alpha = 1
        window.isHidden = false
    }

    private func adopt(_ window: UIWindow, for guest: STGuest) {
        let guestID = GuestLibrary.shared.appID(for: guest) ?? guest.bundleIdentifier
        if let card = cards.first(where: { $0.content == .guest(guestID) }) {
            guard !card.guestWindows.contains(window) else { return }
            card.guestWindows.append(window)
            prepare(window)
            if card.minimised { window.isHidden = true }
            layout(animated: false)
        } else if var parked = parkedGuests[guestID] {
            parked.append(window)
            parkedGuests[guestID] = parked
            window.isHidden = true
        }
    }

    @objc private func contentTapped(_ recognizer: UITapGestureRecognizer) {
        guard let window = recognizer.view as? UIWindow, let card = cards.first(where: { $0.contentWindows.contains(window) }) else { return }
        focus(card)
    }

    // MARK: Focus, minimise, restore, close, swap

    func focus(_ card: StageCard) {
        card.lastFocus = Date()
        updateLevels()
        if keyboardHeight == 0 { card.contentWindows.first?.makeKey() }
        notify()
    }

    func minimise(_ card: StageCard, relayout: Bool = true) {
        guard !card.minimised, let scene = scene else { return }
        card.allWindows.forEach { $0.endEditing(true) }
        card.minimised = true
        if typingCard === card { typingCard = nil }
        let chip = CornerChipWindow(windowScene: scene)
        chip.configure(title: card.title, icon: card.icon)
        chip.onTap = { [weak self, weak card] in if let card = card { self?.restore(card) } }
        card.chip = chip
        let target = chipFrame(for: card)
        chip.frame = target
        chip.alpha = 0
        chip.isHidden = false
        let windows = card.allWindows
        let centre = CGPoint(x: target.midX, y: target.midY)
        UIView.animate(withDuration: 0.32, delay: 0, options: [.beginFromCurrentState], animations: {
            for window in windows {
                let dx = centre.x - window.frame.midX
                let dy = centre.y - window.frame.midY
                window.transform = CGAffineTransform(translationX: dx, y: dy).scaledBy(x: 0.12, y: 0.12)
                window.alpha = 0
            }
            chip.alpha = 1
        }, completion: { _ in
            guard card.minimised else { return }
            for window in windows {
                window.isHidden = true
                window.transform = .identity
                window.alpha = 1
            }
        })
        if relayout {
            layout(animated: true)
            notify()
        }
    }

    func restore(_ card: StageCard) {
        hideStrip()
        guard card.minimised else { focus(card); return }
        card.slot = claimSlot(card.slot, excluding: card)
        card.minimised = false
        if let chip = card.chip {
            UIView.animate(withDuration: 0.2, animations: { chip.alpha = 0 }, completion: { _ in chip.isHidden = true })
            card.chip = nil
        }
        for window in card.allWindows { reveal(window) }
        card.lastFocus = Date()
        layout(animated: true)
        card.contentWindows.first?.makeKey()
        notify()
    }

    func close(_ card: StageCard) {
        if case .guest(let id) = card.content { parkedGuests[id] = card.guestWindows }
        hide(card.allWindows)
        card.chip?.isHidden = true
        card.chip = nil
        cards.removeAll { $0 === card }
        if cards.count < 2 { splitRatio = 0.5 }
        if typingCard === card { typingCard = nil }
        layout(animated: true)
        notify()
    }

    func closeAll() {
        for card in cards { close(card) }
    }

    func swap() {
        for card in cards { card.slot = card.slot.other }
        splitRatio = 1 - splitRatio
        layout(animated: true)
        notify()
    }

    private func move(_ card: StageCard, to slot: StageSlot) {
        if card.slot != slot {
            if let other = cards.first(where: { $0 !== card && !$0.minimised && $0.slot == slot }) {
                other.slot = card.slot
                splitRatio = 1 - splitRatio
            }
            card.slot = slot
        }
        layout(animated: true)
        notify()
    }

    private func notify() {
        NotificationCenter.default.post(name: StageManager.didChange, object: nil)
    }

    // MARK: Gestures

    private func screenPoint(_ recognizer: UIGestureRecognizer) -> CGPoint {
        guard let window = (recognizer.view as? UIWindow) ?? recognizer.view?.window else { return .zero }
        return window.convert(recognizer.location(in: window), to: window.screen.coordinateSpace)
    }

    @objc private func hotCornerPan(_ recognizer: UIPanGestureRecognizer) {
        guard let scene = scene, let view = recognizer.view else { return }
        let point = recognizer.location(in: view)
        switch recognizer.state {
        case .began:
            hotCornerStart = point
            let peek = PeekWindow(windowScene: scene)
            peek.configure()
            peek.windowLevel = level(50)
            peek.frame = peekFrame(at: point, travel: 0)
            peek.isHidden = false
            self.peek = peek
        case .changed:
            peek?.frame = peekFrame(at: point, travel: max(0, hotCornerStart.y - point.y))
        case .ended, .cancelled, .failed:
            guard let peek = peek else { return }
            self.peek = nil
            let travel = hotCornerStart.y - point.y
            if recognizer.state == .ended && (travel > 90 || recognizer.velocity(in: view).y < -600) {
                newStage(from: peek.frame)
                UIView.animate(withDuration: 0.2, animations: { peek.alpha = 0 }, completion: { _ in peek.isHidden = true })
            } else {
                let corner = CGPoint(x: screen.width, y: screen.height)
                UIView.animate(withDuration: 0.25, animations: {
                    peek.frame = self.peekFrame(at: corner, travel: 0)
                    peek.alpha = 0
                }, completion: { _ in peek.isHidden = true })
            }
        default:
            break
        }
    }

    private func peekFrame(at point: CGPoint, travel: CGFloat) -> CGRect {
        let scale = 0.45 + min(travel / 320, 1) * 0.55
        let width = StageLayout.peekWidth * scale
        let height = StageLayout.peekHeight * scale
        let x = min(point.x - width * 0.75, screen.width - width - 6)
        return CGRect(x: x, y: point.y - height * 0.8, width: width, height: height)
    }

    private func grabberPan(_ recognizer: UIPanGestureRecognizer, _ card: StageCard) {
        let point = screenPoint(recognizer)
        switch recognizer.state {
        case .began:
            dragStart = point
            dragOrigin = card.frame
            focus(card)
        case .changed:
            apply(dragOrigin.offsetBy(dx: 0, dy: point.y - dragStart.y), to: card)
        case .ended, .cancelled:
            let dy = point.y - dragStart.y
            let velocity = recognizer.velocity(in: nil).y
            let centre = dragOrigin.midY + dy
            let middle = screen.height / 2
            if card.slot == .bottom {
                if dy > 110 || velocity > 900 { minimise(card) }
                else if centre < middle { move(card, to: .top) }
                else { layout(animated: true) }
            } else {
                if centre > middle { move(card, to: .bottom) }
                else if velocity > 900 || dy < -50 || velocity < -900 { minimise(card) }
                else { layout(animated: true) }
            }
        default:
            break
        }
    }

    private func cornerPan(_ recognizer: UIPanGestureRecognizer, _ card: StageCard) {
        let point = screenPoint(recognizer)
        if recognizer.state == .began {
            dragStart = point
            dragOrigin = card.frame
            cornerMode = 0
            focus(card)
            return
        }
        let dx = point.x - dragStart.x
        let dy = point.y - dragStart.y
        switch recognizer.state {
        case .changed:
            // The first 14 points decide: down puts the card away, inward (up and/or left) drops the app.
            if cornerMode == 0 && hypot(dx, dy) > 14 { cornerMode = dy > abs(dx) ? 1 : 2 }
            if cornerMode == 1 {
                apply(dragOrigin.offsetBy(dx: 0, dy: max(0, dy)), to: card)
            } else if cornerMode == 2 {
                let scale = max(0.86, 1 - hypot(dx, dy) / 700)
                for window in card.contentWindows { window.transform = CGAffineTransform(scaleX: scale, y: scale) }
            }
        case .ended, .cancelled:
            for window in card.contentWindows { window.transform = .identity }
            if cornerMode == 1 && (dy > 80 || recognizer.velocity(in: nil).y > 800) {
                minimise(card)
            } else if cornerMode == 2 && recognizer.state == .ended && hypot(dx, dy) > 60 {
                backToPicker(card)
                layout(animated: true)
            } else {
                layout(animated: true)
            }
            cornerMode = 0
        default:
            break
        }
    }

    private func dividerPan(_ recognizer: UIPanGestureRecognizer) {
        guard recognizer.state == .began || recognizer.state == .changed else { return }
        let point = screenPoint(recognizer)
        let top = StageLayout.statusBarClearance(screen)
        let usable = screen.height - top - StageLayout.stageInset - StageLayout.dividerHeight
        splitRatio = min(max((point.y - top - StageLayout.dividerHeight / 2) / usable, 0.25), 0.75)
        layout(animated: false)
    }

    // MARK: Edge tab strip

    private func toggleStrip() {
        if strip != nil { hideStrip() } else { showStrip() }
    }

    private func showStrip() {
        guard let scene = scene else { return }
        var items: [StripItem] = [StripItem(symbol: "plus", image: nil, label: "New Stage", tap: { [weak self] in self?.newStage() })]
        if cards.isEmpty {
            var choices: [(String, UIImage?, String?, PickerChoice)] = [
                (DemoKind.notes.title, nil, DemoKind.notes.symbol, .demo(.notes)),
                (DemoKind.chat.title, nil, DemoKind.chat.symbol, .demo(.chat)),
            ]
            for app in GuestLibrary.shared.apps where app.prepared && app.supported {
                let icon = GuestLibrary.shared.icon(for: app)
                choices.append((app.name, icon, icon == nil ? "app" : nil, .guest(app)))
            }
            for choice in choices {
                items.append(StripItem(symbol: choice.2, image: choice.1, label: choice.0, tap: { [weak self] in
                    if let card = self?.newStage() { self?.load(choice.3, into: card) }
                }))
            }
        } else {
            let ordered = cards.sorted { ($0.slot == .top ? 0 : 1) < ($1.slot == .top ? 0 : 1) }
            for card in ordered {
                items.append(StripItem(symbol: card.icon == nil ? "rectangle.on.rectangle" : nil,
                                       image: card.icon,
                                       label: (card.slot == .top ? "Top: " : "Bottom: ") + card.title,
                                       dimmed: card.minimised,
                                       tap: { [weak self, weak card] in
                                           guard let self = self, let card = card else { return }
                                           if card.minimised { self.restore(card) } else { self.minimise(card) }
                                       },
                                       hold: { [weak self, weak card] in
                                           guard let self = self, let card = card else { return }
                                           if card.minimised { self.restore(card) }
                                           self.backToPicker(card)
                                       }))
            }
            if cards.filter({ !$0.minimised }).count == 2 {
                items.append(StripItem(symbol: "arrow.up.arrow.down", image: nil, label: "Swap top and bottom", tap: { [weak self] in self?.swap() }))
            }
            items.append(StripItem(symbol: "xmark", image: nil, label: "Close all stages", confirm: "Close all stages?", tap: { [weak self] in self?.closeAll() }))
        }
        let strip = StripWindow(windowScene: scene)
        strip.configure(items: items, anchor: edgeTab?.frame ?? .zero)
        strip.onDismiss = { [weak self] in self?.hideStrip() }
        strip.windowLevel = level(410)
        strip.frame = screen
        strip.isHidden = false
        self.strip = strip
    }

    private func hideStrip() {
        strip?.isHidden = true
        strip = nil
    }

    // MARK: Keyboard (iOS's keyboard owner is the only source of truth)

    @objc private func keyboardWillChangeFrame(_ notification: Notification) {
        guard let end = (notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return }
        let overlap = screen.intersection(end)
        let height = overlap.isNull ? 0 : overlap.height
        updateKeyboard(height: height >= StageLayout.keyboardPresentHeight ? height : 0, notification: notification)
    }

    @objc private func keyboardWillHide(_ notification: Notification) {
        updateKeyboard(height: 0, notification: notification)
    }

    @objc private func windowDidBecomeKey(_ notification: Notification) {
        guard keyboardHeight > 0 else { return }
        let owner = currentTypingCard()
        if owner !== typingCard {
            typingCard = owner
            layout(animated: true)
        }
    }

    private func updateKeyboard(height: CGFloat, notification: Notification) {
        keyboardHeight = height
        typingCard = height > 0 ? currentTypingCard() : nil
        typingCard?.lastFocus = Date()
        let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
        layout(animated: true, duration: max(duration, 0.25))
    }

    private func currentTypingCard() -> StageCard? {
        if let responder = UIResponder.stageCurrentFirstResponder() {
            let view = (responder as? UIView) ?? (responder as? UIViewController)?.viewIfLoaded
            if let window = view?.window, let card = cards.first(where: { $0.contentWindows.contains(window) }) { return card }
        }
        if let key = scene?.windows.first(where: { $0.isKeyWindow }) {
            return cards.first { $0.contentWindows.contains(key) }
        }
        return nil
    }

    // MARK: Layout

    func layout(animated: Bool, duration: TimeInterval = 0.42) {
        let bounds = screen
        let top = StageLayout.statusBarClearance(bounds)
        let visible = cards.filter { !$0.minimised }
        var frames: [UUID: CGRect] = [:]
        var dividerFrame: CGRect?
        if let topCard = visible.first(where: { $0.slot == .top }), let bottomCard = visible.first(where: { $0.slot == .bottom }) {
            let split = StageLayout.splitFrames(bounds, ratio: splitRatio, topInset: top)
            frames[topCard.id] = split.top
            frames[bottomCard.id] = split.bottom
            dividerFrame = split.divider
        } else {
            for card in visible { frames[card.id] = StageLayout.restingFrame(bounds, slot: card.slot, topInset: top) }
        }
        placeHomeEdge()
        if keyboardHeight >= StageLayout.keyboardPresentHeight, let typing = visible.first(where: { $0 === typingCard }), let typed = frames[typing.id] {
            for card in visible {
                guard let frame = frames[card.id] else { continue }
                frames[card.id] = card === typing
                    ? StageLayout.typingFrame(card: typed, screen: bounds, keyboardHeight: keyboardHeight, headroom: top)
                    : StageLayout.offscreenFrame(resting: frame, screen: bounds, toLeading: card.slot == .top)
            }
            if visible.count > 1 { dividerFrame = nil }
        }
        let divider = self.divider
        if let frame = dividerFrame, divider?.isHidden == true {
            divider?.frame = frame
            divider?.alpha = 0
            divider?.isHidden = false
        }
        let changes = {
            for card in visible {
                if let frame = frames[card.id] { self.apply(frame, to: card) }
            }
            if let frame = dividerFrame {
                divider?.frame = frame
                divider?.alpha = 1
            } else {
                divider?.alpha = 0
            }
            self.layoutChips()
        }
        let finish: (Bool) -> Void = { _ in
            if divider?.alpha == 0 { divider?.isHidden = true }
        }
        if animated {
            UIView.animate(withDuration: duration, delay: 0, usingSpringWithDamping: StageLayout.springDamping, initialSpringVelocity: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction], animations: changes, completion: finish)
        } else {
            changes()
            finish(true)
        }
        updateLevels()
    }

    private func apply(_ frame: CGRect, to card: StageCard) {
        card.frame = frame
        for window in card.contentWindows { window.frame = frame }
        card.grabber.frame = CGRect(x: frame.midX - 70, y: frame.minY, width: 140, height: 26)
        card.corner.frame = CGRect(x: frame.maxX - 44, y: frame.maxY - 44, width: 44, height: 44)
        card.rim.frame = frame
    }

    private func level(_ offset: CGFloat) -> UIWindow.Level {
        UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue + offset)
    }

    private func updateLevels() {
        let ordered = cards.filter { !$0.minimised }.sorted { $0.lastFocus < $1.lastFocus }
        for (index, card) in ordered.enumerated() {
            let base = 10 + CGFloat(index) * 4
            for window in card.contentWindows { window.windowLevel = level(base) }
            card.rim.windowLevel = level(base + 0.5)
            card.grabber.windowLevel = level(base + 1)
            card.corner.windowLevel = level(base + 1)
        }
    }

    private func chipFrame(for card: StageCard) -> CGRect {
        let bounds = screen
        let size = StageLayout.chipSize
        let margin: CGFloat = 12
        let sameCorner = cards.filter { $0.minimised && $0.slot == card.slot }
        let index = CGFloat(sameCorner.firstIndex(where: { $0 === card }) ?? sameCorner.count)
        let x = bounds.width - margin - size - index * (size + 8)
        if card.slot == .top {
            return CGRect(x: x, y: StageLayout.statusBarClearance(bounds) + 6, width: size, height: size)
        }
        var y = bounds.height - StageLayout.homeIndicatorClearance(bounds) - size - 6
        if keyboardHeight > 0 { y = min(y, bounds.height - keyboardHeight - size - 8) }
        return CGRect(x: x, y: y, width: size, height: size)
    }

    private func layoutChips() {
        for card in cards where card.minimised { card.chip?.frame = chipFrame(for: card) }
    }
}
