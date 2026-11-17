import CryptoKit
import Deskwoot
import UIKit
import UserNotifications

/// Signs a test user ON THE DEVICE with an identity secret that belongs to a
/// local test inbox only. A real app never holds an identity secret: its
/// backend computes `identifierHash` (see
/// https://deskwoot.com/docs/widget#identity). Against deskwoot.com or any
/// inbox with another secret, this user is refused, which is correct: the
/// chat then goes on as an anonymous visitor.
enum LocalIdentity {
    private static let localTestSecret = "sdk_local_identity_secret"

    /// The user the demo is signed in as, kept across launches.
    static var signedIn: String? {
        UserDefaults.standard.string(forKey: "DWSignedInUser")
    }

    @MainActor
    static func signIn(_ identifier: String) {
        UserDefaults.standard.set(identifier, forKey: "DWSignedInUser")
        Deskwoot.identify(user(identifier))
    }

    @MainActor
    static func signOut() {
        UserDefaults.standard.removeObject(forKey: "DWSignedInUser")
        Deskwoot.logout()
    }

    static func user(_ identifier: String) -> DeskwootUser {
        let key = SymmetricKey(data: Data(localTestSecret.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(identifier.utf8), using: key)
        let hash = mac.map { String(format: "%02x", $0) }.joined()
        let name = identifier.hasSuffix("4711") ? "Anna Weber" : "Ben Ortiz"
        // `-DWEmail <address>` gives the user an email (the server checks it).
        let email = UserDefaults.standard.string(forKey: "DWEmail").flatMap { $0.isEmpty ? nil : $0 }
        return DeskwootUser(identifier: identifier, identifierHash: hash, email: email, name: name)
    }
}

/// Every public call of the SDK, one row each.
final class DemoViewController: UITableViewController {
    private struct Row {
        let title: String
        let detail: String?
        let identifier: String
        let action: (DemoViewController) -> Void
    }

    private var sections: [(String, [Row])] = []
    private var unread = Deskwoot.unreadCount
    private var launcher = UserDefaults.standard.bool(forKey: "DWLauncher")
    private var cards = true
    private var lifted = UserDefaults.standard.double(forKey: "DWLauncherPadding") > 0
    private var observer: NSObjectProtocol?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Deskwoot SDK \(Deskwoot.sdkVersion)"
        navigationController?.navigationBar.prefersLargeTitles = true
        tableView.accessibilityIdentifier = "demo.list"
        observer = NotificationCenter.default.addObserver(forName: Deskwoot.unreadCountDidChange, object: nil, queue: .main) { [weak self] note in
            let count = note.userInfo?["count"] as? Int ?? 0
            MainActor.assumeIsolated {
                self?.unread = count
                self?.rebuild()
            }
        }
        rebuild()
    }

    func open(_ entry: String) {
        switch entry {
        case "conversation": Deskwoot.presentConversation()
        case "new": Deskwoot.presentNewConversation(text: "Hi! I have a question about my order.")
        case "help": Deskwoot.presentHelpCenter()
        default: Deskwoot.present()
        }
    }

    private func rebuild() {
        let language = Deskwoot.language ?? "app"
        let theme: String
        switch Deskwoot.theme {
        case .system: theme = "system"
        case .light: theme = "light"
        case .dark: theme = "dark"
        case .inbox: theme = "inbox"
        @unknown default: theme = "system"
        }
        sections = [
            ("Messenger", [
                Row(title: "Open the messenger", detail: "present()", identifier: "demo.present") { $0.open("start") },
                Row(title: "Open the conversation", detail: "presentConversation()", identifier: "demo.presentConversation") { $0.open("conversation") },
                Row(title: "New conversation with text", detail: "presentNewConversation(text:)", identifier: "demo.presentNew") { $0.open("new") },
                Row(title: "Open the help center", detail: "presentHelpCenter()", identifier: "demo.presentHelp") { $0.open("help") },
            ]),
            ("Visitor", [
                Row(title: "Identify Anna (user_4711)", detail: "identify(_:), signed on the device for local tests", identifier: "demo.identify") { _ in
                    LocalIdentity.signIn("user_4711")
                },
                Row(title: "Identify Ben (user_4712)", detail: "another user", identifier: "demo.identifyOther") { _ in
                    LocalIdentity.signIn("user_4712")
                },
                Row(title: "Log out", detail: "logout()", identifier: "demo.logout") { _ in LocalIdentity.signOut() },
            ]),
            ("Look", [
                Row(title: "Language", detail: language, identifier: "demo.language") { $0.pickLanguage() },
                Row(title: "Theme", detail: theme, identifier: "demo.theme") { $0.pickTheme() },
                Row(title: "Launcher button", detail: launcher ? "visible" : "hidden", identifier: "demo.launcher") { controller in
                    controller.launcher.toggle()
                    Deskwoot.setLauncherVisible(controller.launcher)
                    controller.rebuild()
                },
                Row(title: "Cards for replies", detail: cards ? "on" : "off", identifier: "demo.cards") { controller in
                    controller.cards.toggle()
                    Deskwoot.inAppNotificationsEnabled = controller.cards
                    controller.rebuild()
                },
            ]),
            ("Push", [
                Row(title: "Allow notifications", detail: "the app asks, never the SDK", identifier: "demo.pushPermission") { _ in
                    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
                },
            ]),
            ("Host app", [
                Row(title: "A full screen view", detail: "hides the status bar, portrait only", identifier: "demo.fullScreen") { controller in
                    // Pushed, not presented: the launcher stays (it steps aside for presented screens).
                    controller.navigationController?.pushViewController(FullScreenDemoViewController(), animated: true)
                },
                Row(title: "Launcher above a tab bar", detail: lifted ? "lifted by 49" : "at its place", identifier: "demo.launcherPadding") { controller in
                    controller.lifted.toggle()
                    Deskwoot.setLauncherBottomPadding(controller.lifted ? 49 : 0)
                    controller.rebuild()
                },
            ]),
            ("State", [
                Row(title: "Unread replies", detail: String(unread), identifier: "demo.unread") { _ in },
            ]),
        ]
        tableView.reloadData()
    }

    private func pickLanguage() {
        let sheet = UIAlertController(title: "Language", message: nil, preferredStyle: .actionSheet)
        for tag in ["app", "en", "de", "es", "fr", "pt-BR", "ar", "hi", "it", "ja", "zh-Hans"] {
            sheet.addAction(UIAlertAction(title: tag, style: .default) { [weak self] _ in
                Deskwoot.language = tag == "app" ? nil : tag
                self?.rebuild()
            })
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        sheet.popoverPresentationController?.sourceView = tableView
        present(sheet, animated: true)
    }

    private func pickTheme() {
        let sheet = UIAlertController(title: "Theme", message: nil, preferredStyle: .actionSheet)
        let choices: [(String, Deskwoot.Theme)] = [("system", .system), ("light", .light), ("dark", .dark), ("inbox", .inbox)]
        for (name, value) in choices {
            sheet.addAction(UIAlertAction(title: name, style: .default) { [weak self] _ in
                Deskwoot.theme = value
                self?.rebuild()
            })
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        sheet.popoverPresentationController?.sourceView = tableView
        present(sheet, animated: true)
    }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].1.count }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { sections[section].0 }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = sections[indexPath.section].1[indexPath.row]
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        var content = cell.defaultContentConfiguration()
        content.text = row.title
        content.secondaryText = row.detail
        content.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = content
        cell.accessibilityIdentifier = row.identifier
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        sections[indexPath.section].1[indexPath.row].action(self)
    }
}

/// A host screen like a game's: no status bar, portrait only, light content.
/// The launcher over it must not bring the status bar back or turn it.
final class FullScreenDemoViewController: UIViewController {
    override var prefersStatusBarHidden: Bool { true }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }

    init() {
        super.init(nibName: nil, bundle: nil)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.08, green: 0.1, blue: 0.2, alpha: 1)
        view.accessibilityIdentifier = "demo.fullScreenView"
        let label = UILabel()
        label.text = "Full screen, no status bar"
        label.textColor = .white
        label.font = .preferredFont(forTextStyle: .title2)
        let close = UIButton(type: .system)
        close.setTitle("Close", for: .normal)
        close.tintColor = .white
        close.accessibilityIdentifier = "demo.fullScreenClose"
        close.addAction(UIAction { [weak self] _ in self?.navigationController?.popViewController(animated: true) }, for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [label, close])
        stack.axis = .vertical
        stack.spacing = 16
        view.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
    }
}

/// The app's navigation lets its top screen decide the status bar and the
/// orientation (as a game or a video app does).
final class DemoNavigationController: UINavigationController {
    override var childForStatusBarHidden: UIViewController? { topViewController }
    override var childForStatusBarStyle: UIViewController? { topViewController }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { topViewController?.supportedInterfaceOrientations ?? .all }
}
