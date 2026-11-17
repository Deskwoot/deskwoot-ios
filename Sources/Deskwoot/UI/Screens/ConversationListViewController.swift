#if canImport(UIKit)
import UIKit

/// "Your conversations" (design 2.8): every conversation, newest first, and
/// "New conversation". Klartext: rows on the page, the button in a footer;
/// Empfang: the rows in one card on the canvas, a floating pill above the
/// tab bar; Direkt: a sheet with the rows and the button in its footer.
final class ConversationListViewController: MessengerScreen {
    private let kind: DesignKind
    private let scroll: FillingScrollView
    private let rows = UIStackView()
    private let card = EmpfangCard(padding: NSDirectionalEdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8))
    private let empty = TextLabel(size: 14.5, lineHeight: 1.5)
    private let footer = UIView()
    private let footerLine = Hairline()
    private let newButton = PrimaryButton(leading: .pencil)
    private var rendered: [ConversationRowModel]?

    override init(context: MessengerContext) {
        kind = context.design.kind
        switch kind {
        case .klartext: scroll = FillingScrollView(padding: UIEdgeInsets(top: 8, left: 20, bottom: 12, right: 20))
        case .empfang: scroll = FillingScrollView(padding: UIEdgeInsets(top: 14, left: 14, bottom: 0, right: 14))
        case .direkt: scroll = FillingScrollView(padding: UIEdgeInsets(top: 4, left: 18, bottom: 12, right: 18))
        }
        super.init(context: context)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "deskwoot.conversations"
        let header = installHeader(.conversations)
        rows.axis = .vertical
        let emptyWrap = UIView()
        emptyWrap.addSubview(empty)
        empty.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            empty.topAnchor.constraint(equalTo: emptyWrap.topAnchor, constant: 22),
            empty.bottomAnchor.constraint(equalTo: emptyWrap.bottomAnchor, constant: -22),
            empty.leadingAnchor.constraint(equalTo: emptyWrap.leadingAnchor, constant: 4),
            empty.trailingAnchor.constraint(equalTo: emptyWrap.trailingAnchor, constant: -4),
        ])
        if kind == .empfang {
            card.stack.addArrangedSubview(rows)
            scroll.content.addArrangedSubview(card)
        } else {
            scroll.content.addArrangedSubview(rows)
        }
        scroll.content.addArrangedSubview(emptyWrap)
        scroll.content.addArrangedSubview(FlexibleSpace())
        newButton.accessibilityIdentifier = "deskwoot.list.newConversation"
        newButton.onTap = { [weak self] in
            Haptics.tap()
            self?.navigator?.startConversation(draft: nil, article: nil)
        }
        view.addSubview(scroll)
        view.addSubview(footer)
        footer.addSubview(newButton)
        for item in [scroll, footer, newButton] { item.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            footer.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
        ])

        if kind == .empfang {
            // 64 of room at the list's end; the pill floats 72 + the home
            // indicator above the bottom, over the tab bar's top.
            scroll.content.addArrangedSubview(spacer(64))
            let bar = installSectionBar(.conversation)
            view.bringSubviewToFront(footer)
            footer.isUserInteractionEnabled = true
            newButton.pill = true
            newButton.minHeight = 46
            NSLayoutConstraint.activate([
                scroll.bottomAnchor.constraint(equalTo: bar.topAnchor),
                footer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -72),
                newButton.topAnchor.constraint(equalTo: footer.topAnchor),
                newButton.bottomAnchor.constraint(equalTo: footer.bottomAnchor),
                newButton.centerXAnchor.constraint(equalTo: footer.centerXAnchor),
                newButton.leadingAnchor.constraint(greaterThanOrEqualTo: footer.leadingAnchor, constant: 16),
            ])
        } else {
            footer.addSubview(footerLine)
            NSLayoutConstraint.activate([
                scroll.bottomAnchor.constraint(equalTo: footer.topAnchor),
                footer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                footerLine.topAnchor.constraint(equalTo: footer.topAnchor),
                footerLine.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
                footerLine.trailingAnchor.constraint(equalTo: footer.trailingAnchor),
                newButton.topAnchor.constraint(equalTo: footer.topAnchor, constant: 12),
                newButton.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 16),
                newButton.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -16),
                newButton.bottomAnchor.constraint(equalTo: footer.safeAreaLayoutGuide.bottomAnchor, constant: -14),
            ])
        }
        startObserving()
        fadeUp(scroll.content)
    }

    override func render(_ state: SessionState) {
        refreshSectionBar()
        guard let models = context.models else { return }
        let theme = context.theme
        view.backgroundColor = kind == .empfang ? theme.eCanvas : theme.bg
        footer.backgroundColor = kind == .empfang ? .clear : theme.bg
        footerLine.backgroundColor = theme.line
        card.apply(theme)
        header?.configure(HeaderContent(title: strings(.yourConversations), showsBack: kind != .direkt), context: context)
        newButton.title = strings(.newConversation)
        newButton.apply(theme)
        if kind == .empfang { theme.applySoftShadow(to: newButton.layer, traits: traitCollection) }
        let now = Date()
        let list = state.conversations.map { models.row($0, formatting: context.formatting, now: now) }
        empty.set(strings(.noConversations), color: theme.ink2)
        empty.superview?.isHidden = !list.isEmpty
        card.isHidden = list.isEmpty
        guard list != rendered else { return }
        rendered = list
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let look: ConversationRowLook = kind == .klartext ? .klartext : kind == .empfang ? .empfangList : .direkt
        for (index, row) in list.enumerated() {
            let view = ConversationRowView(look: look)
            let line = look.line == .above ? index > 0 : index < list.count - 1
            view.configure(row, context: context, separator: line)
            view.onTap = { [weak self] in self?.navigator?.openConversation(id: row.id) }
            rows.addArrangedSubview(view)
        }
    }
}
#endif
