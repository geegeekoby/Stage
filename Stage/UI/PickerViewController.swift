import UIKit

/// The picker an empty stage shows: search, demo apps, and your prepared apps.
final class PickerViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UISearchBarDelegate {
    struct Plate {
        let title: String
        let icon: UIImage?
        let choice: PickerChoice
    }

    var onPick: ((PickerChoice) -> Void)?
    var onClose: (() -> Void)?

    private var query = ""
    private var plates: [[Plate]] = [[], []]
    private var collection: UICollectionView!
    private let search = UISearchBar()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
        blur.frame = view.bounds
        blur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(blur)

        let title = UILabel()
        title.text = "New Stage"
        title.font = .systemFont(ofSize: 20, weight: .bold)
        title.translatesAutoresizingMaskIntoConstraints = false

        let close = UIButton(type: .system)
        close.setImage(UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20)), for: .normal)
        close.tintColor = .secondaryLabel
        close.accessibilityLabel = "Close stage"
        close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        close.translatesAutoresizingMaskIntoConstraints = false

        search.searchBarStyle = .minimal
        search.placeholder = "Search apps"
        search.delegate = self
        search.translatesAutoresizingMaskIntoConstraints = false

        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 8
        layout.minimumLineSpacing = 8
        layout.sectionInset = UIEdgeInsets(top: 4, left: 16, bottom: 12, right: 16)
        layout.headerReferenceSize = CGSize(width: 100, height: 26)
        collection = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collection.backgroundColor = .clear
        collection.register(PlateCell.self, forCellWithReuseIdentifier: "plate")
        collection.register(PickerHeader.self, forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader, withReuseIdentifier: "header")
        collection.dataSource = self
        collection.delegate = self
        collection.keyboardDismissMode = .onDrag
        collection.alwaysBounceVertical = true
        collection.translatesAutoresizingMaskIntoConstraints = false

        [title, close, search, collection].forEach { view.addSubview($0) }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: view.topAnchor, constant: 28),
            title.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
            close.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            close.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            search.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            search.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            search.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            collection.topAnchor.constraint(equalTo: search.bottomAnchor),
            collection.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collection.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collection.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(reloadPlates), name: GuestLibrary.didChange, object: nil)
        reloadPlates()
    }

    @objc private func reloadPlates() {
        let needle = query.lowercased()
        let matches: (Plate) -> Bool = { needle.isEmpty || $0.title.lowercased().contains(needle) }
        let demos = [DemoKind.notes, DemoKind.chat].map { Plate(title: $0.title, icon: UIImage(systemName: $0.symbol), choice: .demo($0)) }
        let apps = GuestLibrary.shared.apps.filter { $0.prepared && $0.supported }.map {
            Plate(title: $0.name, icon: GuestLibrary.shared.icon(for: $0), choice: .guest($0))
        }
        plates = [demos.filter(matches), apps.filter(matches)]
        collection?.reloadData()
    }

    @objc private func closeTapped() { onClose?() }

    func showError(_ message: String) {
        let alert = UIAlertController(title: "That didn't work", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    func numberOfSections(in collectionView: UICollectionView) -> Int { plates.count }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { plates[section].count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "plate", for: indexPath) as! PlateCell
        let plate = plates[indexPath.section][indexPath.item]
        cell.configure(title: plate.title, icon: plate.icon)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView {
        let header = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: "header", for: indexPath) as! PickerHeader
        if indexPath.section == 0 {
            header.label.text = "Try it"
        } else {
            header.label.text = plates[1].isEmpty && query.isEmpty ? "Your apps: import and prepare them on Stage's home screen" : "Your apps"
        }
        return header
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        CGSize(width: max((collectionView.bounds.width - 40) / 2, 60), height: 48)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        view.endEditing(true)
        onPick?(plates[indexPath.section][indexPath.item].choice)
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        query = searchText
        reloadPlates()
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchBar.resignFirstResponder()
    }
}

final class PlateCell: UICollectionViewCell {
    private let icon = UIImageView()
    private let title = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .tertiarySystemFill
        contentView.layer.cornerRadius = 14
        contentView.layer.cornerCurve = .continuous
        icon.contentMode = .scaleAspectFit
        icon.tintColor = Brand.accent
        icon.layer.cornerRadius = 6
        icon.clipsToBounds = true
        icon.translatesAutoresizingMaskIntoConstraints = false
        title.font = .systemFont(ofSize: 14, weight: .medium)
        title.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(icon)
        contentView.addSubview(title)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 10),
            icon.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 26),
            icon.heightAnchor.constraint(equalToConstant: 26),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            title.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -8),
            title.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(title text: String, icon image: UIImage?) {
        title.text = text
        icon.image = image ?? UIImage(systemName: "app")
    }
}

final class PickerHeader: UICollectionReusableView {
    let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .secondaryLabel
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.7
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -18),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}
