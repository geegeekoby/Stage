import UIKit

/// Built-in apps so stages, split screen and the keyboard rules can be tried without an IPA.
final class DemoAppWindow: STHostWindow {
    func configure(kind: DemoKind) {
        rootViewController = kind == .notes ? DemoNotesViewController() : DemoChatViewController()
        backgroundColor = .systemBackground
    }
}

class DemoBaseViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let tap = UITapGestureRecognizer(target: self, action: #selector(tappedOutside(_:)))
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)
    }

    /// Tapping outside the text box dismisses the keyboard, like stock Messages.
    @objc private func tappedOutside(_ recognizer: UITapGestureRecognizer) {
        let hit = view.hitTest(recognizer.location(in: view), with: nil)
        if hit is UITextView || hit is UITextField || hit?.superview is UITextField { return }
        view.endEditing(true)
    }

    func makeTitle(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = .systemFont(ofSize: 20, weight: .bold)
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }
}

final class DemoNotesViewController: DemoBaseViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let title = makeTitle("Notes")
        let text = UITextView()
        text.font = .systemFont(ofSize: 16)
        text.text = "Tap here and type. This card lifts to sit just above the keyboard, and the other card slides off to the side."
        text.backgroundColor = .secondarySystemBackground
        text.layer.cornerRadius = 12
        text.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(title)
        view.addSubview(text)
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: view.topAnchor, constant: 30),
            title.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
            text.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 10),
            text.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            text.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            text.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -50),
        ])
    }
}

final class DemoChatViewController: DemoBaseViewController, UITableViewDataSource, UITextFieldDelegate {
    private var messages = ["Hey! This is a demo chat inside a stage.", "Type below. The input bar stays just above the keyboard."]
    private let table = UITableView()
    private let field = UITextField()

    override func viewDidLoad() {
        super.viewDidLoad()
        let title = makeTitle("Chat")
        table.dataSource = self
        table.separatorStyle = .none
        table.keyboardDismissMode = .interactive
        table.register(UITableViewCell.self, forCellReuseIdentifier: "m")
        table.translatesAutoresizingMaskIntoConstraints = false

        let bar = UIView()
        bar.backgroundColor = .secondarySystemBackground
        bar.translatesAutoresizingMaskIntoConstraints = false
        field.placeholder = "Message"
        field.borderStyle = .roundedRect
        field.returnKeyType = .send
        field.delegate = self
        field.translatesAutoresizingMaskIntoConstraints = false
        let send = UIButton(type: .system)
        send.setImage(UIImage(systemName: "arrow.up.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 26)), for: .normal)
        send.tintColor = Brand.accent
        send.addTarget(self, action: #selector(sendTapped), for: .touchUpInside)
        send.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(field)
        bar.addSubview(send)

        [title, table, bar].forEach { view.addSubview($0) }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: view.topAnchor, constant: 30),
            title.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
            table.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 6),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: bar.topAnchor),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            bar.heightAnchor.constraint(equalToConstant: 58),
            field.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 14),
            field.centerYAnchor.constraint(equalTo: bar.centerYAnchor, constant: -4),
            field.trailingAnchor.constraint(equalTo: send.leadingAnchor, constant: -8),
            send.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -40),
            send.centerYAnchor.constraint(equalTo: field.centerYAnchor),
        ])
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { messages.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "m", for: indexPath)
        cell.textLabel?.text = messages[indexPath.row]
        cell.textLabel?.numberOfLines = 0
        cell.textLabel?.textAlignment = indexPath.row % 2 == 0 ? .left : .right
        cell.selectionStyle = .none
        return cell
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        sendTapped()
        return false
    }

    @objc private func sendTapped() {
        guard let text = field.text, !text.isEmpty else { return }
        messages.append(text)
        field.text = ""
        table.reloadData()
        table.scrollToRow(at: IndexPath(row: messages.count - 1, section: 0), at: .bottom, animated: true)
    }
}
