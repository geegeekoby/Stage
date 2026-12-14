import UIKit

final class StageItem {
    let id = UUID()
    let title: String
    let icon: UIImage?
    let guestID: String?
    var windows: [UIWindow]
    let shell: StageShellWindow
    var chip: CornerChipWindow?
    var minimised = false
    var lastFocus = Date()

    init(title: String, icon: UIImage?, guestID: String?, windows: [UIWindow], shell: StageShellWindow) {
        self.title = title
        self.icon = icon
        self.guestID = guestID
        self.windows = windows
        self.shell = shell
    }
}

/// Dynamic Stage's window model on stock iOS:
///  - up to two stages on screen, stacked as halves (one stage fills the screen)
///  - the stage being typed in sits just above the keyboard; every other stage
///    slides off the side. The keyboard owner iOS reports (first responder and
///    keyboard frame notifications) is the only source of truth, with no
///    per-app special cases.
///  - minimised stages become chips in the corners and can always be restored
///    from there (chips lift above the keyboard when it's up).
final class StageManager: NSObject, UIGestureRecognizerDelegate {
    static let shared = StageManager()
    static let didChange = Notification.Name("StageManagerDidChange")

    private weak var scene: UIWindowScene?
    private(set) var stages: [StageItem] = []
    private var parked: [String: StageItem] = [:]
    private var minimisedOrder: [UUID] = []
    private var keyboardHeight: CGFloat = 0
    private weak var typingStage: StageItem?
    private var demoCount = 0

    private var screenBounds: CGRect { scene?.coordinateSpace.bounds ?? UIScreen.main.bounds }

    func attach(scene: UIWindowScene) {
        self.scene = scene
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(keyboardWillChangeFrame(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardWillHide(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
        center.addObserver(self, selector: #selector(windowDidBecomeKey(_:)), name: UIWindow.didBecomeKeyNotification, object: nil)
        STGuestRuntime.shared.windowAdopted = { [weak self] guest, window in
            self?.adopt(window, for: guest)
        }
    }

    // MARK: Opening

    func open(app: GuestApp) throws {
        if let existing = stages.first(where: { $0.guestID == app.bundleID }) {
            restore(existing)
            return
        }
        if let item = parked.removeValue(forKey: app.bundleID) {
            item.minimised = false
            for window in item.windows + [item.shell] { reveal(window) }
            stages.append(item)
            arrange(focus: item)
            return
        }
        let guest = GuestLibrary.shared.runtimeGuest(for: app)
        let windows = try STGuestRuntime.shared.launch(guest)
        guard !windows.isEmpty else {
            throw StageError("\(app.name) started but hasn't shown a window yet.")
        }
        let item = makeItem(title: app.name, icon: GuestLibrary.shared.icon(for: app), guestID: app.bundleID, windows: windows)
        stages.append(item)
        arrange(focus: item)
    }

    func openDemo() {
        guard let scene = scene else { return }
        demoCount += 1
        let window = DemoStageWindow(windowScene: scene)
        window.configure(number: demoCount)
        let item = makeItem(title: "Demo stage \(demoCount)", icon: nil, guestID: nil, windows: [window])
        stages.append(item)
        arrange(focus: item)
    }

    private func makeItem(title: String, icon: UIImage?, guestID: String?, windows: [UIWindow]) -> StageItem {
        let shell = StageShellWindow(windowScene: scene!)
        shell.configure(title: title, icon: icon)
        let item = StageItem(title: title, icon: icon, guestID: guestID, windows: windows, shell: shell)
        shell.onMinimise = { [weak self, weak item] in if let item = item { self?.minimise(item) } }
        shell.onClose = { [weak self, weak item] in if let item = item { self?.close(item) } }
        shell.onFocus = { [weak self, weak item] in if let item = item { self?.focus(item) } }
        for window in windows { prepare(window) }
        // Start from the stage's resting spot so the first layout doesn't fly in from (0,0).
        shell.isHidden = false
        return item
    }

    private func prepare(_ window: UIWindow) {
        window.layer.cornerRadius = StageLayout.cardRadius
        window.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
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
        guard let item = stages.first(where: { $0.guestID == guest.bundleIdentifier }) ?? parked[guest.bundleIdentifier] else { return }
        if !item.windows.contains(window) {
            item.windows.append(window)
            prepare(window)
            if item.minimised { window.isHidden = true }
            layout(animated: false)
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    @objc private func contentTapped(_ recognizer: UITapGestureRecognizer) {
        guard let window = recognizer.view as? UIWindow, let item = stages.first(where: { $0.windows.contains(window) }) else { return }
        focus(item)
    }

    // MARK: Focus, minimise, restore, close

    func focus(_ item: StageItem) {
        item.lastFocus = Date()
        updateLevels()
        if keyboardHeight == 0 { item.windows.first?.makeKey() }
        NotificationCenter.default.post(name: StageManager.didChange, object: nil)
    }

    private func arrange(focus item: StageItem?) {
        if let item = item { item.lastFocus = Date() }
        var visible = stages.filter { !$0.minimised }
        while visible.count > 2 {
            guard let oldest = visible.filter({ $0 !== item }).min(by: { $0.lastFocus < $1.lastFocus }) else { break }
            minimise(oldest, relayout: false)
            visible = stages.filter { !$0.minimised }
        }
        layout(animated: true)
        if let item = item, keyboardHeight == 0 { item.windows.first?.makeKey() }
        NotificationCenter.default.post(name: StageManager.didChange, object: nil)
    }

    func minimise(_ item: StageItem, relayout: Bool = true) {
        guard !item.minimised, let scene = scene else { return }
        item.windows.forEach { $0.endEditing(true) }
        item.minimised = true
        minimisedOrder.append(item.id)
        if typingStage === item { typingStage = nil }

        let chip = CornerChipWindow(windowScene: scene)
        chip.configure(title: item.title, icon: item.icon)
        chip.onTap = { [weak self, weak item] in if let item = item { self?.restore(item) } }
        chip.frame = chipFrame(index: minimisedOrder.count - 1)
        chip.alpha = 0
        chip.isHidden = false
        item.chip = chip

        let windows = item.windows + [item.shell]
        UIView.animate(withDuration: 0.28, delay: 0, options: [.beginFromCurrentState], animations: {
            for window in windows {
                window.alpha = 0
                window.transform = CGAffineTransform(scaleX: 0.35, y: 0.35)
            }
            chip.alpha = 1
        }, completion: { _ in
            guard item.minimised else { return }
            for window in windows {
                window.isHidden = true
                window.transform = .identity
                window.alpha = 1
            }
        })
        if relayout {
            layout(animated: true)
            NotificationCenter.default.post(name: StageManager.didChange, object: nil)
        }
    }

    func restore(_ item: StageItem) {
        guard item.minimised else { focus(item); return }
        item.minimised = false
        minimisedOrder.removeAll { $0 == item.id }
        if let chip = item.chip {
            UIView.animate(withDuration: 0.2, animations: { chip.alpha = 0 }, completion: { _ in chip.isHidden = true })
            item.chip = nil
        }
        for window in item.windows + [item.shell] { reveal(window) }
        arrange(focus: item)
    }

    func close(_ item: StageItem) {
        item.windows.forEach { $0.endEditing(true) }
        if let chip = item.chip { chip.isHidden = true; item.chip = nil }
        minimisedOrder.removeAll { $0 == item.id }
        for window in item.windows + [item.shell] { window.isHidden = true }
        stages.removeAll { $0 === item }
        if typingStage === item { typingStage = nil }
        // A guest's code can't be unloaded, so its stage is parked and reused if it's opened again.
        if let guestID = item.guestID { parked[guestID] = item }
        layout(animated: true)
        NotificationCenter.default.post(name: StageManager.didChange, object: nil)
    }

    // MARK: Keyboard (iOS's keyboard owner is the only source of truth)

    @objc private func keyboardWillChangeFrame(_ notification: Notification) {
        guard let end = (notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return }
        let overlap = screenBounds.intersection(end)
        let height = overlap.isNull ? 0 : overlap.height
        updateKeyboard(height: height >= StageLayout.keyboardPresentHeight ? height : 0, notification: notification)
    }

    @objc private func keyboardWillHide(_ notification: Notification) {
        updateKeyboard(height: 0, notification: notification)
    }

    @objc private func windowDidBecomeKey(_ notification: Notification) {
        guard keyboardHeight > 0 else { return }
        let owner = currentTypingStage()
        if owner !== typingStage {
            typingStage = owner
            layout(animated: true)
        }
    }

    private func updateKeyboard(height: CGFloat, notification: Notification) {
        keyboardHeight = height
        typingStage = height > 0 ? currentTypingStage() : nil
        if let typing = typingStage { typing.lastFocus = Date() }
        let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
        layout(animated: true, duration: max(duration, 0.2))
    }

    private func currentTypingStage() -> StageItem? {
        if let responder = UIResponder.stageCurrentFirstResponder() {
            let view = (responder as? UIView) ?? (responder as? UIViewController)?.viewIfLoaded
            if let window = view?.window, let item = stages.first(where: { $0.windows.contains(window) }) { return item }
        }
        if let key = scene?.windows.first(where: { $0.isKeyWindow }) {
            return stages.first { $0.windows.contains(key) }
        }
        return nil
    }

    // MARK: Layout

    func layout(animated: Bool, duration: TimeInterval = 0.32) {
        let screen = screenBounds
        let top = StageLayout.statusBarClearance(screen)
        let bottom = StageLayout.homeIndicatorClearance(screen)
        let visible = stages.filter { !$0.minimised }
        let typing = visible.first { $0 === typingStage }
        var frames: [UUID: CGRect] = [:]
        for (index, item) in visible.enumerated() {
            let resting: CGRect
            if visible.count == 1 {
                resting = StageLayout.singleFrame(screen, topInset: top, bottomInset: bottom)
            } else {
                resting = StageLayout.stackHalfScreenFrame(screen, slot: index == 0 ? 1 : 0, gap: StageLayout.stackSlotGap,
                                                           inset: StageLayout.stageInset, topInset: top, bottomInset: bottom)
            }
            if keyboardHeight >= StageLayout.keyboardPresentHeight, let typing = typing {
                frames[item.id] = item === typing
                    ? StageLayout.typingFrame(resting: resting, screen: screen, keyboardHeight: keyboardHeight, headroom: top)
                    : StageLayout.offscreenFrame(resting: resting, screen: screen, toLeading: index == 0)
            } else {
                frames[item.id] = resting
            }
        }
        let changes = {
            for item in visible {
                if let region = frames[item.id] { self.apply(region, to: item) }
            }
            self.layoutChips()
        }
        if animated {
            UIView.animate(withDuration: duration, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction], animations: changes)
        } else {
            changes()
        }
        updateLevels()
    }

    private func apply(_ region: CGRect, to item: StageItem) {
        let bar = CGRect(x: region.minX, y: region.minY, width: region.width, height: StageLayout.shellBarHeight)
        let content = CGRect(x: region.minX, y: bar.maxY, width: region.width, height: max(region.height - bar.height, 80))
        item.shell.frame = bar
        for window in item.windows { window.frame = content }
    }

    private func updateLevels() {
        let ordered = stages.filter { !$0.minimised }.sorted { $0.lastFocus < $1.lastFocus }
        for (index, item) in ordered.enumerated() {
            let base = UIWindow.Level.normal.rawValue + 10 + CGFloat(index) * 4
            for window in item.windows { window.windowLevel = UIWindow.Level(rawValue: base) }
            item.shell.windowLevel = UIWindow.Level(rawValue: base + 1)
        }
    }

    private func chipFrame(index: Int) -> CGRect {
        let screen = screenBounds
        let size = StageLayout.chipSize
        let margin: CGFloat = 12
        let top = StageLayout.statusBarClearance(screen) + 6
        var bottomY = screen.height - StageLayout.homeIndicatorClearance(screen) - size - 6
        if keyboardHeight > 0 { bottomY = min(bottomY, screen.height - keyboardHeight - size - 8) }
        let step = (size + 8) * CGFloat(index / 4)
        switch index % 4 {
        case 0: return CGRect(x: screen.width - margin - size - step, y: bottomY, width: size, height: size)
        case 1: return CGRect(x: margin + step, y: bottomY, width: size, height: size)
        case 2: return CGRect(x: screen.width - margin - size - step, y: top, width: size, height: size)
        default: return CGRect(x: margin + step, y: top, width: size, height: size)
        }
    }

    private func layoutChips() {
        for (index, id) in minimisedOrder.enumerated() {
            if let chip = stages.first(where: { $0.id == id })?.chip { chip.frame = chipFrame(index: index) }
        }
    }
}
