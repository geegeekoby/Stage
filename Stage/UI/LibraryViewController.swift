import UIKit
import UniformTypeIdentifiers

final class LibraryViewController: UITableViewController, UIDocumentPickerDelegate {
    private enum Section: Int, CaseIterable { case signing, apps, stages, more }
    private enum Purpose { case app, certificate }

    private var purpose: Purpose = .app
    private var busy: String? { didSet { navigationItem.prompt = busy } }
    private var importQueue: [URL] = []
    private var importing = false
    private var prepareQueue: [GuestApp] = []
    private var preparing = false
    private var askingPassword = false

    init() { super.init(style: .insetGrouped) }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Stage"
        navigationController?.navigationBar.prefersLargeTitles = true
        navigationItem.rightBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "square.and.arrow.down.on.square"), style: .plain, target: self, action: #selector(importAppTapped))
        navigationItem.rightBarButtonItem?.accessibilityLabel = "Import app"
        tableView.tableHeaderView = makeHeader()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(reload), name: GuestLibrary.didChange, object: nil)
        center.addObserver(self, selector: #selector(reload), name: StageManager.didChange, object: nil)
        center.addObserver(self, selector: #selector(drainIncoming), name: IncomingFiles.notification, object: nil)
        center.addObserver(self, selector: #selector(reprepare(_:)), name: GuestLibrary.needsReprepare, object: nil)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        drainIncoming()
    }

    @objc private func reload() { tableView.reloadData() }

    @objc private func drainIncoming() {
        guard view.window != nil else { return }
        for url in IncomingFiles.drain() { handle(file: url, purpose: nil) }
    }

    private func makeHeader() -> UIView {
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 128))
        let card = GradientCardView()
        card.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(card)
        let title = UILabel()
        title.text = "Apps, side by side."
        title.font = .systemFont(ofSize: 22, weight: .heavy)
        title.textColor = .white
        let body = UILabel()
        body.text = "Pull up from the bottom-right corner, or tap the tab on the right edge, to open a stage. Pick an app in it, or try the demo apps."
        body.numberOfLines = 0
        body.font = .systemFont(ofSize: 14)
        body.textColor = UIColor.white.withAlphaComponent(0.9)
        let stack = UIStackView(arrangedSubviews: [title, body])
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            card.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),
            card.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
            card.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -6),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -18),
            stack.centerYAnchor.constraint(equalTo: card.centerYAnchor),
        ])
        return container
    }

    // MARK: Table

    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section)! {
        case .signing: return 1
        case .apps: return max(GuestLibrary.shared.apps.count, 1)
        case .stages: return StageManager.shared.cards.count
        case .more: return 3
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section)! {
        case .signing: return "Signing"
        case .apps: return "Apps"
        case .stages: return StageManager.shared.cards.isEmpty ? nil : "Stages"
        case .more: return "More"
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section)! {
        case .signing: return "Stage re-signs each app with the certificate Assign used to install Stage. Export it from Assign as a .p12 and open it here. The password stays in memory only."
        case .more: return "Stage \(AppInfo.version)"
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.detailTextLabel?.numberOfLines = 2
        switch Section(rawValue: indexPath.section)! {
        case .signing:
            let store = CertificateStore.shared
            cell.imageView?.image = UIImage(systemName: store.hasCertificate ? "checkmark.seal.fill" : "seal")
            cell.textLabel?.text = store.hasCertificate ? (store.summary ?? "Signing certificate") : "Import certificate (.p12)"
            if store.hasCertificate {
                cell.detailTextLabel?.text = store.sessionPassword == nil ? "Locked. You'll be asked for the password when preparing." : "Unlocked for this session"
            } else {
                cell.detailTextLabel?.text = "Export it from Assign, then open it here"
            }
            cell.accessoryType = .disclosureIndicator
        case .apps:
            let apps = GuestLibrary.shared.apps
            if apps.isEmpty {
                cell.textLabel?.text = "No apps yet"
                cell.detailTextLabel?.text = "Tap here or the import button to add a decrypted .ipa"
                cell.imageView?.image = UIImage(systemName: "square.dashed")
            } else {
                let app = apps[indexPath.row]
                cell.textLabel?.text = app.name
                cell.detailTextLabel?.text = status(for: app)
                cell.imageView?.image = GuestLibrary.shared.icon(for: app)?.stageThumbnail(side: 40) ?? UIImage(systemName: "app")
            }
        case .stages:
            let item = StageManager.shared.cards[indexPath.row]
            cell.textLabel?.text = item.title
            cell.detailTextLabel?.text = item.minimised ? "Minimised. Tap to restore." : "On screen"
            cell.imageView?.image = item.icon?.stageThumbnail(side: 32) ?? UIImage(systemName: "rectangle.on.rectangle")
        case .more:
            let rows = [("rectangle.split.1x2", "New stage"), ("doc.text.magnifyingglass", "View log"), ("heart.text.square", "Acknowledgements")]
            cell.imageView?.image = UIImage(systemName: rows[indexPath.row].0)
            cell.textLabel?.text = rows[indexPath.row].1
        }
        cell.imageView?.tintColor = Brand.accent
        return cell
    }

    private func status(for app: GuestApp) -> String {
        let version = app.version.isEmpty ? "" : "\(app.version) · "
        if !app.supported { return version + "Not supported yet (SwiftUI app lifecycle)" }
        return version + (app.prepared ? "Ready. Tap to open." : "Needs preparing")
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let rect = tableView.rectForRow(at: indexPath)
        switch Section(rawValue: indexPath.section)! {
        case .signing:
            certificateTapped(rect)
        case .apps:
            let apps = GuestLibrary.shared.apps
            if apps.isEmpty { pick(.app) } else { appTapped(apps[indexPath.row], rect) }
        case .stages:
            StageManager.shared.restore(StageManager.shared.cards[indexPath.row])
        case .more:
            switch indexPath.row {
            case 0: StageManager.shared.newStage()
            case 1: navigationController?.pushViewController(TextViewController(title: "Log", text: StageLog.snapshot(), shareURL: StageLog.fileURL), animated: true)
            default: navigationController?.pushViewController(TextViewController(title: "Acknowledgements", text: Acknowledgements.text, shareURL: nil), animated: true)
            }
        }
    }

    // MARK: Actions

    private func appTapped(_ app: GuestApp, _ rect: CGRect) {
        let sheet = UIAlertController(title: app.name, message: app.bundleID, preferredStyle: .actionSheet)
        if app.prepared && app.supported {
            sheet.addAction(UIAlertAction(title: "Open in a stage", style: .default) { _ in self.open(app) })
        }
        if app.supported {
            sheet.addAction(UIAlertAction(title: app.prepared ? "Prepare again" : "Prepare (re-sign for Stage)", style: .default) { _ in self.prepare(app) })
        }
        sheet.addAction(UIAlertAction(title: "Delete", style: .destructive) { _ in GuestLibrary.shared.remove(app) })
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        sheet.popoverPresentationController?.sourceView = tableView
        sheet.popoverPresentationController?.sourceRect = rect
        presentSafely(sheet)
    }

    private func certificateTapped(_ rect: CGRect) {
        let store = CertificateStore.shared
        guard store.hasCertificate else { pick(.certificate); return }
        let sheet = UIAlertController(title: store.summary ?? "Signing certificate", message: nil, preferredStyle: .actionSheet)
        if store.sessionPassword == nil {
            sheet.addAction(UIAlertAction(title: "Unlock for this session", style: .default) { _ in self.withPassword { _ in self.reload() } })
        }
        sheet.addAction(UIAlertAction(title: "Replace certificate", style: .default) { _ in self.pick(.certificate) })
        sheet.addAction(UIAlertAction(title: "Remove certificate", style: .destructive) { _ in store.remove(); self.reload() })
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        sheet.popoverPresentationController?.sourceView = tableView
        sheet.popoverPresentationController?.sourceRect = rect
        presentSafely(sheet)
    }

    private func open(_ app: GuestApp) {
        do {
            try StageManager.shared.open(app: app)
        } catch {
            StageLog.write("Opening \(app.bundleID) failed: \(error.localizedDescription)")
            showError(error)
        }
    }

    @objc private func reprepare(_ notification: Notification) {
        guard let app = notification.object as? GuestApp else { return }
        queuePrepare(app)
    }

    private func prepare(_ app: GuestApp) {
        guard CertificateStore.shared.hasCertificate else {
            showAlert("Certificate needed", "Import the .p12 you exported from Assign first, then prepare the app.")
            return
        }
        askingPassword = false
        queuePrepare(app)
    }

    private func queuePrepare(_ app: GuestApp) {
        if !prepareQueue.contains(where: { $0.bundleID == app.bundleID }) { prepareQueue.append(app) }
        runPrepares()
    }

    /// Prepares queued apps one at a time, showing real progress.
    private func runPrepares() {
        guard !preparing, !askingPassword, let app = prepareQueue.first else { return }
        guard CertificateStore.shared.hasCertificate else {
            prepareQueue.removeAll()
            showAlert("Certificate needed", "Import the .p12 you exported from Assign first, then prepare your apps.")
            return
        }
        askingPassword = CertificateStore.shared.sessionPassword == nil
        withPassword { password in
            self.askingPassword = false
            guard !self.preparing else { return }
            self.preparing = true
            self.prepareQueue.removeAll { $0.bundleID == app.bundleID }
            let more = self.prepareQueue.count
            let suffix = more > 0 ? " (\(more) more queued)" : ""
            self.busy = "Preparing \(app.name)…\(suffix)"
            GuestLibrary.shared.prepareInBackground(app, password: password, progress: { fraction, step in
                self.busy = "Preparing \(app.name): \(Int(fraction * 100))%, \(step)\(suffix)"
            }, completion: { error in
                self.preparing = false
                self.busy = nil
                if let error = error {
                    self.showError(error)
                } else if let pending = StageManager.shared.pendingReload, pending.0.bundleID == app.bundleID {
                    StageManager.shared.pendingReload = nil
                    StageManager.shared.load(.guest(app), into: pending.1)
                } else if self.prepareQueue.isEmpty {
                    self.showAlert("\(app.name) is ready", "Tap it to open it in a stage, or pick it from a stage's picker.")
                }
                self.runPrepares()
            })
        }
    }

    private func withPassword(_ then: @escaping (String) -> Void) {
        if let password = CertificateStore.shared.sessionPassword { then(password); return }
        askPassword(title: "Certificate password", message: "Unlocks your certificate for this session. Stage keeps it in memory only.") { password in
            do {
                try CertificateStore.shared.unlock(password: password)
                self.reload()
                then(password)
            } catch {
                self.showError(error)
            }
        }
    }

    @objc private func importAppTapped() { pick(.app) }

    private func pick(_ purpose: Purpose) {
        self.purpose = purpose
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = purpose == .app
        presentSafely(picker)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        for url in urls { handle(file: url, purpose: purpose) }
    }

    private func handle(file url: URL, purpose: Purpose?) {
        let ext = url.pathExtension.lowercased()
        if ext == "p12" || ext == "pfx" || (purpose == .certificate && ext != "ipa") {
            importCertificate(url)
        } else if ext == "ipa" || ext == "zip" || purpose == .app {
            importApp(url)
        } else {
            showAlert("Unknown file", "Stage opens .ipa apps and .p12 certificates.")
        }
    }

    private func importApp(_ url: URL) {
        importQueue.append(url)
        runImports()
    }

    /// Imports queued IPAs one at a time (each unzips straight to disk), then queues them for preparing.
    private func runImports() {
        guard !importing, !importQueue.isEmpty else { return }
        importing = true
        let url = importQueue.removeFirst()
        let more = importQueue.count
        busy = "Importing \(url.lastPathComponent)…" + (more > 0 ? " (\(more) more)" : "")
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try GuestLibrary.shared.importIPA(from: url) }
            DispatchQueue.main.async {
                self.importing = false
                self.busy = nil
                switch result {
                case .success(let app):
                    if !app.supported {
                        self.showAlert("Imported, with a catch", "\(app.name) uses SwiftUI's App lifecycle, which this version of Stage can't start yet.")
                    } else if CertificateStore.shared.hasCertificate {
                        self.queuePrepare(app)
                    } else if self.importQueue.isEmpty {
                        self.showAlert("\(app.name) imported", "Next, import your certificate (.p12 from Assign) so Stage can prepare it.")
                    }
                case .failure(let error):
                    StageLog.durable("Import of \(url.lastPathComponent) failed: \(error.localizedDescription)")
                    self.showError(error)
                }
                self.runImports()
            }
        }
    }

    private func importCertificate(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        let data = try? Data(contentsOf: url)
        if scoped { url.stopAccessingSecurityScopedResource() }
        guard let data = data else { showAlert("Couldn't read that file", url.lastPathComponent); return }
        askPassword(title: "Certificate password", message: "The password you set when exporting the .p12 from Assign. Stage never saves it.") { password in
            do {
                let summary = try CertificateStore.shared.importP12(data: data, password: password)
                self.reload()
                self.showAlert("Certificate imported", summary)
            } catch {
                self.showError(error)
            }
        }
    }

    // MARK: Alerts

    private func askPassword(title: String, message: String, completion: @escaping (String) -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addTextField { field in
            field.isSecureTextEntry = true
            field.placeholder = "Password"
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Unlock", style: .default) { [weak alert] _ in
            completion(alert?.textFields?.first?.text ?? "")
        })
        presentSafely(alert)
    }

    private func showAlert(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        presentSafely(alert)
    }

    private func showError(_ error: Error) {
        showAlert("That didn't work", error.localizedDescription)
    }

    private func presentSafely(_ controller: UIViewController) {
        var top: UIViewController = navigationController ?? self
        while let presented = top.presentedViewController { top = presented }
        top.present(controller, animated: true)
    }
}

final class GradientCardView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }

    override init(frame: CGRect) {
        super.init(frame: frame)
        guard let gradient = layer as? CAGradientLayer else { return }
        gradient.colors = [Brand.accent.cgColor, Brand.accentDeep.cgColor]
        gradient.startPoint = CGPoint(x: 0, y: 0)
        gradient.endPoint = CGPoint(x: 1, y: 1)
        gradient.cornerRadius = 20
        gradient.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

final class TextViewController: UIViewController {
    private let text: String
    private let shareURL: URL?

    init(title: String, text: String, shareURL: URL?) {
        self.text = text
        self.shareURL = shareURL
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.largeTitleDisplayMode = .never
        let textView = UITextView(frame: view.bounds)
        textView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        textView.isEditable = false
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.text = text.isEmpty ? "Nothing here yet." : text
        view.addSubview(textView)
        if shareURL != nil {
            navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .action, target: self, action: #selector(share))
        }
    }

    @objc private func share() {
        guard let url = shareURL else { return }
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        activity.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItem
        present(activity, animated: true)
    }
}
