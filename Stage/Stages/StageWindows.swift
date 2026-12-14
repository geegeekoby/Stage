import UIKit

final class HostMainWindow: STHostWindow {}

/// Lets the bottom-right pull start without iOS taking it as the home gesture first.
final class StageNavigationController: UINavigationController {
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .bottom }
}

private weak var stageProbedResponder: UIResponder?

extension UIResponder {
    /// Asks UIKit who owns the keyboard right now.
    static func stageCurrentFirstResponder() -> UIResponder? {
        stageProbedResponder = nil
        UIApplication.shared.sendAction(#selector(UIResponder.stageCaptureFirstResponder(_:)), to: nil, from: nil, for: nil)
        return stageProbedResponder
    }

    @objc func stageCaptureFirstResponder(_ sender: Any?) {
        stageProbedResponder = self
    }
}

class ClearRootController: UIViewController {
    override func loadView() {
        view = UIView()
        view.backgroundColor = .clear
    }
}

/// A small host window that hands its gestures to the stage manager.
class GestureWindow: STHostWindow {
    var onPan: ((UIPanGestureRecognizer) -> Void)?
    var onTap: (() -> Void)?
    var onHold: (() -> Void)?
    let canvas = ClearRootController()

    func setUpCanvas() {
        rootViewController = canvas
        backgroundColor = .clear
    }

    func addPan() {
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:))))
    }

    func addTapAndHold() {
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap)))
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(handleHold(_:)))
        hold.minimumPressDuration = 0.45
        addGestureRecognizer(hold)
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) { onPan?(recognizer) }
    @objc private func handleTap() { onTap?() }
    @objc private func handleHold(_ recognizer: UILongPressGestureRecognizer) {
        if recognizer.state == .began { onHold?() }
    }

    func addPill(width: CGFloat, height: CGFloat, top: CGFloat?, color: UIColor) {
        let pill = UIView()
        pill.backgroundColor = color
        pill.layer.cornerRadius = height / 2
        pill.layer.borderColor = UIColor.black.withAlphaComponent(0.12).cgColor
        pill.layer.borderWidth = 0.5
        pill.translatesAutoresizingMaskIntoConstraints = false
        canvas.view.addSubview(pill)
        var constraints = [
            pill.centerXAnchor.constraint(equalTo: canvas.view.centerXAnchor),
            pill.widthAnchor.constraint(equalToConstant: width),
            pill.heightAnchor.constraint(equalToConstant: height),
        ]
        if let top = top {
            constraints.append(pill.topAnchor.constraint(equalTo: canvas.view.topAnchor, constant: top))
        } else {
            constraints.append(pill.centerYAnchor.constraint(equalTo: canvas.view.centerYAnchor))
        }
        NSLayoutConstraint.activate(constraints)
    }
}

/// The grabber at the top of a card. It sits above the card's content, so a drag
/// that starts on it belongs to the card.
final class GrabberWindow: GestureWindow {
    /// The drawn pill: 40x5, 8pt below the window's top.
    static let pill = CGRect(x: 0, y: 8, width: 40, height: 5)

    func configure() {
        setUpCanvas()
        addPan()
        addPill(width: 40, height: 5, top: 8, color: UIColor.systemGray.withAlphaComponent(0.85))
    }

    /// Only the drawn pill plus padding takes touches; the rest passes through to the card.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let pill = CGRect(x: bounds.midX - Self.pill.width / 2, y: Self.pill.minY, width: Self.pill.width, height: Self.pill.height)
        guard pill.insetBy(dx: -22, dy: -8).contains(point) else { return nil }
        return super.hitTest(point, with: event)
    }
}

/// A transparent strip over the bottom screen edge. A swipe up from here is
/// Stage's "go home": it puts the staged apps away. Stage's gesture wins over the guest's.
final class HomeEdgeWindow: GestureWindow {
    func configure() {
        setUpCanvas()
        addPan()
        isUserInteractionEnabled = true
    }
}

/// The rim of a card: a band at least 44pt wide around its edges that drags the
/// card. Touches in the middle pass straight through to the app inside.
final class RimWindow: GestureWindow {
    static let band: CGFloat = 44
    /// Gaps left for the grabber pill (top middle) and the corner grip (bottom right).
    var grabberGap: CGFloat = 96
    var cornerGap: CGFloat = 44

    func configure() {
        setUpCanvas()
        addPan()
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let band = Self.band
        let onRim = point.x < band || point.x > bounds.width - band || point.y < band || point.y > bounds.height - band
        guard onRim else { return nil }
        if point.y < band && abs(point.x - bounds.midX) < grabberGap / 2 { return nil }
        if point.y > bounds.height - cornerGap && point.x > bounds.width - cornerGap { return nil }
        return super.hitTest(point, with: event)
    }
}

/// The card's bottom-right corner grip.
final class CornerHandleWindow: GestureWindow {
    func configure() {
        setUpCanvas()
        addPan()
        let arc = CAShapeLayer()
        let radius: CGFloat = 16
        let centre = CGPoint(x: 44 - 7 - radius, y: 44 - 7 - radius)
        arc.path = UIBezierPath(arcCenter: centre, radius: radius, startAngle: 0, endAngle: .pi / 2, clockwise: true).cgPath
        arc.strokeColor = Brand.accent.cgColor
        arc.fillColor = UIColor.clear.cgColor
        arc.lineWidth = 4
        arc.lineCap = .round
        canvas.view.layer.addSublayer(arc)
    }
}

/// The resize bar between the top and bottom cards.
final class DividerWindow: GestureWindow {
    func configure() {
        setUpCanvas()
        addPan()
        addPill(width: 48, height: 5, top: nil, color: UIColor.systemGray)
    }
}

/// The glass tab on the right edge. Tap for the strip, hold for a new stage.
final class EdgeTabWindow: GestureWindow {
    func configure() {
        setUpCanvas()
        addTapAndHold()
        let glass = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
        glass.layer.cornerRadius = 3.5
        glass.layer.borderWidth = 1
        glass.layer.borderColor = Brand.accent.withAlphaComponent(0.8).cgColor
        glass.clipsToBounds = true
        glass.translatesAutoresizingMaskIntoConstraints = false
        canvas.view.addSubview(glass)
        NSLayoutConstraint.activate([
            glass.trailingAnchor.constraint(equalTo: canvas.view.trailingAnchor, constant: -3),
            glass.centerYAnchor.constraint(equalTo: canvas.view.centerYAnchor),
            glass.widthAnchor.constraint(equalToConstant: 7),
            glass.heightAnchor.constraint(equalToConstant: 72),
        ])
    }
}

/// The card that lifts out of the corner and follows the finger.
final class PeekWindow: GestureWindow {
    func configure() {
        setUpCanvas()
        let card = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
        card.frame = canvas.view.bounds
        card.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        card.layer.cornerRadius = StageLayout.peekCornerRadius
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 1.5
        card.layer.borderColor = Brand.accent.cgColor
        card.clipsToBounds = true
        canvas.view.addSubview(card)
        let plus = UIImageView(image: UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 26, weight: .bold)))
        plus.tintColor = Brand.accent
        plus.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(plus)
        NSLayoutConstraint.activate([
            plus.centerXAnchor.constraint(equalTo: card.contentView.centerXAnchor),
            plus.centerYAnchor.constraint(equalTo: card.contentView.centerYAnchor),
        ])
    }
}

/// An empty stage shows the picker.
final class PickerWindow: STHostWindow {
    private(set) var controller: PickerViewController?

    func configure(onPick: @escaping (PickerChoice) -> Void, onClose: @escaping () -> Void) {
        let controller = PickerViewController()
        controller.onPick = onPick
        controller.onClose = onClose
        self.controller = controller
        rootViewController = controller
        backgroundColor = .clear
    }

    func showError(_ message: String) {
        controller?.showError(message)
    }
}

struct StripItem {
    var symbol: String?
    var image: UIImage?
    var label: String
    var dimmed = false
    var confirm: String? = nil
    var tap: () -> Void
    var hold: (() -> Void)? = nil
}

/// The strip that opens from the edge tab.
final class StripWindow: STHostWindow {
    var onDismiss: (() -> Void)?

    func configure(items: [StripItem], anchor: CGRect) {
        let controller = StripController()
        controller.items = items
        controller.anchor = anchor
        controller.onDismiss = { [weak self] in self?.onDismiss?() }
        rootViewController = controller
        backgroundColor = .clear
    }
}

final class StripController: UIViewController {
    var items: [StripItem] = []
    var anchor: CGRect = .zero
    var onDismiss: (() -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor.black.withAlphaComponent(0.08)
        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(dismissTapped)))
        let swipe = UISwipeGestureRecognizer(target: self, action: #selector(dismissTapped))
        swipe.direction = .right
        view.addGestureRecognizer(swipe)

        let panel = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
        panel.layer.cornerRadius = 30
        panel.layer.cornerCurve = .continuous
        panel.clipsToBounds = true
        panel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(panel)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 10
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        for (index, item) in items.enumerated() { stack.addArrangedSubview(makeButton(item, tag: index)) }
        panel.contentView.addSubview(stack)

        let centre = panel.centerYAnchor.constraint(equalTo: view.topAnchor, constant: anchor.midY > 0 ? anchor.midY : 300)
        centre.priority = .defaultHigh
        NSLayoutConstraint.activate([
            panel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28),
            panel.widthAnchor.constraint(equalToConstant: 64),
            centre,
            panel.topAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            panel.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: panel.contentView.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: panel.contentView.bottomAnchor, constant: -10),
            stack.centerXAnchor.constraint(equalTo: panel.contentView.centerXAnchor),
        ])
    }

    private func makeButton(_ item: StripItem, tag: Int) -> UIButton {
        let button = UIButton(type: .system)
        button.tag = tag
        if let image = item.image {
            button.setImage(image.stageThumbnail(side: 40).withRenderingMode(.alwaysOriginal), for: .normal)
        } else {
            button.setImage(UIImage(systemName: item.symbol ?? "app", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)), for: .normal)
            button.tintColor = Brand.accent
        }
        button.backgroundColor = .tertiarySystemFill
        button.layer.cornerRadius = 12
        button.alpha = item.dimmed ? 0.5 : 1
        button.accessibilityLabel = item.label
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 44),
            button.heightAnchor.constraint(equalToConstant: 44),
        ])
        button.addTarget(self, action: #selector(tapped(_:)), for: .touchUpInside)
        if item.hold != nil {
            let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
            hold.minimumPressDuration = 0.45
            button.addGestureRecognizer(hold)
        }
        return button
    }

    @objc private func dismissTapped() { onDismiss?() }

    @objc private func tapped(_ button: UIButton) {
        let item = items[button.tag]
        if let question = item.confirm {
            let alert = UIAlertController(title: question, message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            alert.addAction(UIAlertAction(title: "Close all", style: .destructive) { [weak self] _ in
                self?.onDismiss?()
                item.tap()
            })
            present(alert, animated: true)
            return
        }
        onDismiss?()
        item.tap()
    }

    @objc private func held(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began, let tag = recognizer.view?.tag, let hold = items[tag].hold else { return }
        onDismiss?()
        hold()
    }
}

/// A minimised card, parked in its corner. Tap to restore.
final class CornerChipWindow: STHostWindow {
    var onTap: (() -> Void)?

    func configure(title: String, icon: UIImage?) {
        let controller = ChipController()
        controller.titleText = title
        controller.icon = icon
        controller.onTap = { [weak self] in self?.onTap?() }
        rootViewController = controller
        backgroundColor = .clear
        windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue + 300)
    }
}

final class ChipController: UIViewController {
    var titleText = ""
    var icon: UIImage?
    var onTap: (() -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        let card = UIView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = Brand.chip
        card.layer.cornerRadius = 16
        card.layer.cornerCurve = .continuous
        card.layer.borderWidth = 2
        card.layer.borderColor = Brand.accent.cgColor
        card.layer.shadowColor = UIColor.black.cgColor
        card.layer.shadowOpacity = 0.25
        card.layer.shadowRadius = 6
        card.layer.shadowOffset = CGSize(width: 0, height: 2)
        view.addSubview(card)

        let image = UIImageView(image: icon)
        image.translatesAutoresizingMaskIntoConstraints = false
        image.contentMode = .scaleAspectFit
        image.tintColor = .white
        image.layer.cornerRadius = 9
        image.clipsToBounds = true
        image.isHidden = icon == nil
        card.addSubview(image)

        let initial = UILabel()
        initial.translatesAutoresizingMaskIntoConstraints = false
        initial.text = String(titleText.prefix(1)).uppercased()
        initial.font = .systemFont(ofSize: 22, weight: .heavy)
        initial.textColor = .white
        initial.textAlignment = .center
        initial.isHidden = icon != nil
        card.addSubview(initial)

        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 3),
            card.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -3),
            card.topAnchor.constraint(equalTo: view.topAnchor, constant: 3),
            card.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -3),
            image.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            image.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            image.widthAnchor.constraint(equalTo: card.widthAnchor, multiplier: 0.64),
            image.heightAnchor.constraint(equalTo: image.widthAnchor),
            initial.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            initial.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            initial.centerYAnchor.constraint(equalTo: card.centerYAnchor),
        ])
        view.isAccessibilityElement = true
        view.accessibilityLabel = "Restore \(titleText)"
        view.accessibilityTraits = .button
        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
    }

    @objc private func tapped() { onTap?() }
}
