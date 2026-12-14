import UIKit

final class HostMainWindow: STHostWindow {}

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

/// The bar above each stage: icon, name, minimise and close.
final class StageShellWindow: STHostWindow {
    var onMinimise: (() -> Void)?
    var onClose: (() -> Void)?
    var onFocus: (() -> Void)?

    func configure(title: String, icon: UIImage?) {
        let controller = ShellBarController()
        controller.titleText = title
        controller.icon = icon
        controller.onMinimise = { [weak self] in self?.onMinimise?() }
        controller.onClose = { [weak self] in self?.onClose?() }
        controller.onFocus = { [weak self] in self?.onFocus?() }
        rootViewController = controller
        backgroundColor = .clear
        layer.cornerRadius = StageLayout.cardRadius
        layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        layer.masksToBounds = true
    }
}

final class ShellBarController: UIViewController {
    var titleText = ""
    var icon: UIImage?
    var onMinimise: (() -> Void)?
    var onClose: (() -> Void)?
    var onFocus: (() -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
        blur.frame = view.bounds
        blur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(blur)

        let grabber = UIView()
        grabber.backgroundColor = Brand.accent
        grabber.layer.cornerRadius = 1.5
        grabber.translatesAutoresizingMaskIntoConstraints = false

        let iconView = UIImageView(image: icon ?? UIImage(systemName: "rectangle.on.rectangle"))
        iconView.contentMode = .scaleAspectFill
        iconView.layer.cornerRadius = 5
        iconView.clipsToBounds = true
        iconView.tintColor = Brand.accent
        iconView.translatesAutoresizingMaskIntoConstraints = false

        let label = UILabel()
        label.text = titleText
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .label
        label.translatesAutoresizingMaskIntoConstraints = false

        let minimise = makeButton("arrow.down.right.and.arrow.up.left", label: "Minimise", action: #selector(minimiseTapped))
        let close = makeButton("xmark", label: "Close", action: #selector(closeTapped))

        [grabber, iconView, label, minimise, close].forEach { view.addSubview($0) }
        NSLayoutConstraint.activate([
            grabber.topAnchor.constraint(equalTo: view.topAnchor, constant: 4),
            grabber.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            grabber.widthAnchor.constraint(equalToConstant: 28),
            grabber.heightAnchor.constraint(equalToConstant: 3),
            iconView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            iconView.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: 2),
            iconView.widthAnchor.constraint(equalToConstant: 18),
            iconView.heightAnchor.constraint(equalToConstant: 18),
            label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: minimise.leadingAnchor, constant: -8),
            close.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            close.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),
            close.widthAnchor.constraint(equalToConstant: 32),
            close.heightAnchor.constraint(equalToConstant: 28),
            minimise.trailingAnchor.constraint(equalTo: close.leadingAnchor, constant: -2),
            minimise.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),
            minimise.widthAnchor.constraint(equalToConstant: 32),
            minimise.heightAnchor.constraint(equalToConstant: 28),
        ])
        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(focusTapped)))
    }

    private func makeButton(_ symbol: String, label: String, action: Selector) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold)), for: .normal)
        button.tintColor = .secondaryLabel
        button.accessibilityLabel = label
        button.translatesAutoresizingMaskIntoConstraints = false
        button.addTarget(self, action: action, for: .touchUpInside)
        return button
    }

    @objc private func minimiseTapped() { onMinimise?() }
    @objc private func closeTapped() { onClose?() }
    @objc private func focusTapped() { onFocus?() }
}

/// A minimised stage, parked in a corner. Tap to restore.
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
        card.layer.cornerRadius = 18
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
        image.contentMode = .scaleAspectFill
        image.layer.cornerRadius = 10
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
            image.widthAnchor.constraint(equalTo: card.widthAnchor, multiplier: 0.68),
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

/// A built-in stage for trying layout, minimise and keyboard behaviour without importing an app.
final class DemoStageWindow: STHostWindow {
    func configure(number: Int) {
        let controller = DemoStageViewController()
        controller.number = number
        rootViewController = controller
        backgroundColor = .systemBackground
    }
}

final class DemoStageViewController: UIViewController {
    var number = 1

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let title = UILabel()
        title.text = "Demo stage \(number)"
        title.font = .systemFont(ofSize: 20, weight: .bold)
        let note = UILabel()
        note.text = "Tap the box and type. This stage should sit just above the keyboard while any other stage slides off to the side."
        note.numberOfLines = 0
        note.font = .systemFont(ofSize: 13)
        note.textColor = .secondaryLabel
        let text = UITextView()
        text.font = .systemFont(ofSize: 16)
        text.backgroundColor = .secondarySystemBackground
        text.layer.cornerRadius = 10
        let stack = UIStackView(arrangedSubviews: [title, note, text])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            text.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
    }
}
