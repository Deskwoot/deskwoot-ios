#if canImport(UIKit)
import QuickLook
import UIKit

/// The chat (design 2.9 to 2.13): the header of who answers now, the
/// thread as a recycled list with exact heights and stable ids, and under
/// it the status lines, the composer (or the closed line, or "Start a new
/// conversation") riding on the keyboard, "End conversation" and the
/// powered line.
class ThreadViewController: MessengerScreen, UICollectionViewDelegate, ThreadCellDelegate {
    private var env: ThreadEnvironment!
    private let layout = ThreadLayout()
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Int, String>!
    private var items: [ThreadItem] = []
    private var itemsById: [String: ThreadItem] = [:]
    private var measured: [String: (item: ThreadItem, width: CGFloat, generation: Int, height: CGFloat, layout: MessageLayout?)] = [:]
    private var csatSizer: CsatCell?
    private var transcriptSizer: TranscriptCell?

    private let bottomStack = UIStackView()
    private let notices = UIStackView()
    private let offlineLine = NoticeLine()
    private let queueLine = NoticeLine()
    private let composer = ComposerView()
    private let closedLine = UIView()
    private let closedLabel = UILabel()
    private let startNewWrap = UIView()
    private let startNew = PrimaryButton()
    private let footer = UIStackView()
    private let endButton = EndConversationButton()
    private let endFailure = UILabel()
    private let powered = PoweredByView()
    private let chip = NewMessagesChip()
    /// Direkt: articles that fit what the visitor types, under the composer.
    private let tray = ArticleTrayView()
    private var trayTask: Task<Void, Never>?
    private var trayQuery = ""
    /// Empfang: `bg` behind the queue line, the composer, End and the powered line.
    private let bottomFill = UIView()
    private var leadSizer: LeadCell?
    /// Direkt: a sheet lies over the chat (it is not what the visitor sees).
    private var covered = false

    private var following = true
    private var firstPaint = true
    private var scrollToEndOnNextUpdate = false
    private var lastCollectionHeight: CGFloat = 0
    private var lastCollectionWidth: CGFloat = 0
    /// The end was asked for before the list had a size: done on its first layout.
    private var pendingScrollToEnd = false
    private var reply: (quote: MessageQuote, author: String, text: String)? {
        didSet { storeMemory() }
    }
    /// The help center article the next message carries (the ask of an
    /// article): above the field until sent or taken off.
    private var article: HelpArticleRef? {
        didSet { storeMemory() }
    }
    private var restoringMemory = false
    private var fixedBusy = false
    private var fixedFailed = false
    private var ending = false
    private var endFailed = false
    private let afterChat = AfterChatState()
    private var conversationId: String?
    private var draftKey = ""
    let picker = AttachmentPicker()
    private var shownUploadErrors: Set<String> = []
    /// Stored messages that came from this view's uploads (message id to upload id).
    private var uploadMessages: [String: String] = [:]
    private var uploadErrorLines: [String: String] = [:]
    private var emojiOverlay: UIView?
    private var gateRequested = false
    private var visible = false
    private var previewSource: FilePreviewSource?
    private var transcriptTimer: Task<Void, Never>?

    deinit {
        transcriptTimer?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "deskwoot.thread"
        env = ThreadEnvironment(context: context, traits: traitCollection)
        let header = installHeader(.thread)

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.keyboardDismissMode = .interactive
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.delegate = self
        collectionView.accessibilityIdentifier = "deskwoot.thread.list"
        // A tap on the thread puts the keyboard away; taps on its controls still work.
        let dismissTap = UITapGestureRecognizer(target: self, action: #selector(threadTapped))
        dismissTap.cancelsTouchesInView = false
        collectionView.addGestureRecognizer(dismissTap)
        collectionView.register(MessageCell.self, forCellWithReuseIdentifier: MessageCell.reuseId)
        collectionView.register(SystemLineCell.self, forCellWithReuseIdentifier: SystemLineCell.reuseId)
        collectionView.register(TypingCell.self, forCellWithReuseIdentifier: TypingCell.reuseId)
        collectionView.register(ButtonsCell.self, forCellWithReuseIdentifier: ButtonsCell.reuseId)
        collectionView.register(CsatCell.self, forCellWithReuseIdentifier: CsatCell.reuseId)
        collectionView.register(TranscriptCell.self, forCellWithReuseIdentifier: TranscriptCell.reuseId)
        collectionView.register(LeadCell.self, forCellWithReuseIdentifier: LeadCell.reuseId)
        layout.metrics = { [weak self] indexPath, width in
            self?.metrics(at: indexPath.item, width: width) ?? (0, 0, 0)
        }
        dataSource = UICollectionViewDiffableDataSource<Int, String>(collectionView: collectionView) { [weak self] collectionView, indexPath, id in
            self?.cell(collectionView, indexPath: indexPath, id: id) ?? UICollectionViewCell()
        }

        // The bottom: notices, then the composer or what stands in its place.
        bottomStack.axis = .vertical
        notices.axis = .vertical
        notices.spacing = 8
        notices.isLayoutMarginsRelativeArrangement = true
        notices.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 8, trailing: 16)
        notices.addArrangedSubview(offlineLine)
        notices.addArrangedSubview(queueLine)
        offlineLine.accessibilityIdentifier = "deskwoot.offline"
        queueLine.accessibilityIdentifier = "deskwoot.queue"
        bottomStack.addArrangedSubview(notices)
        bottomStack.addArrangedSubview(composer)
        bottomStack.addArrangedSubview(closedLine)
        bottomStack.addArrangedSubview(startNewWrap)
        bottomStack.addArrangedSubview(tray)
        tray.isHidden = true
        tray.onOpen = { [weak self] article in self?.navigator?.show(.article(slug: article.slug, title: article.title), animated: true) }
        closedLine.addSubview(closedLabel)
        closedLabel.numberOfLines = 0
        closedLabel.textAlignment = .center
        closedLabel.accessibilityIdentifier = "deskwoot.closed"
        startNewWrap.addSubview(startNew)
        startNew.accessibilityIdentifier = "deskwoot.startNewConversation"
        startNew.onTap = { [weak self] in
            Haptics.tap()
            self?.navigator?.startConversation(draft: nil, article: nil)
        }
        footer.axis = .vertical
        footer.alignment = .center
        footer.spacing = 0
        footer.addArrangedSubview(endButton)
        footer.addArrangedSubview(endFailure)
        footer.addArrangedSubview(powered)
        endFailure.numberOfLines = 0
        endFailure.textAlignment = .center
        endButton.onTap = { [weak self] in self?.endConversation() }
        powered.onTap = { [weak self] in if let url = self?.powered.url { self?.navigator?.open(url) } }

        view.addSubview(collectionView)
        view.addSubview(bottomFill)
        view.addSubview(footer)
        view.addSubview(bottomStack)
        bottomFill.translatesAutoresizingMaskIntoConstraints = false
        bottomFill.isUserInteractionEnabled = false
        NSLayoutConstraint.activate([
            bottomFill.topAnchor.constraint(equalTo: bottomStack.topAnchor),
            bottomFill.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            bottomFill.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomFill.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        view.addSubview(chip)
        chip.isHidden = true
        chip.onTap = { [weak self] in
            self?.following = true
            self?.scrollToEnd(animated: true)
        }
        for item in [collectionView!, bottomStack, footer, closedLabel, startNew, chip] { item.translatesAutoresizingMaskIntoConstraints = false }
        let riding = bottomStack.bottomAnchor.constraint(equalTo: footer.topAnchor)
        riding.priority = .defaultHigh
        // The bottom takes only what its content needs; the thread gets the rest.
        let compact = bottomStack.heightAnchor.constraint(equalToConstant: 0)
        compact.priority = .init(150)
        compact.isActive = true
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: header.bottomAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: bottomStack.topAnchor),
            bottomStack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            bottomStack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            // The composer sits on the footer, or on the keyboard when it is higher.
            riding,
            bottomStack.bottomAnchor.constraint(lessThanOrEqualTo: footer.topAnchor),
            bottomStack.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor),
            footer.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -6),
            closedLabel.topAnchor.constraint(equalTo: closedLine.topAnchor, constant: 10),
            closedLabel.bottomAnchor.constraint(equalTo: closedLine.bottomAnchor),
            closedLabel.leadingAnchor.constraint(equalTo: closedLine.leadingAnchor, constant: 12),
            closedLabel.trailingAnchor.constraint(equalTo: closedLine.trailingAnchor, constant: -12),
            startNew.topAnchor.constraint(equalTo: startNewWrap.topAnchor, constant: 12),
            startNew.bottomAnchor.constraint(equalTo: startNewWrap.bottomAnchor),
            startNew.leadingAnchor.constraint(equalTo: startNewWrap.leadingAnchor, constant: 16),
            startNew.trailingAnchor.constraint(equalTo: startNewWrap.trailingAnchor, constant: -16),
            chip.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            chip.bottomAnchor.constraint(equalTo: bottomStack.topAnchor, constant: -12),
        ])
        let closedTopLine = Hairline()
        closedLine.addSubview(closedTopLine)
        NSLayoutConstraint.activate([
            closedTopLine.topAnchor.constraint(equalTo: closedLine.topAnchor),
            closedTopLine.leadingAnchor.constraint(equalTo: closedLine.leadingAnchor),
            closedTopLine.trailingAnchor.constraint(equalTo: closedLine.trailingAnchor),
        ])
        closedTopLine.tag = 7

        setUpComposer()
        afterChat.onChange = { [weak self] in self?.afterChatChanged() }
        afterChat.onStore = { [weak self] in self?.storeMemory() }
        afterChat.submitCsat = { [weak self] rating, comment in self?.context.submitCsat(rating: rating, comment: comment.isEmpty ? nil : comment) }
        afterChat.requestTranscript = { [weak self] email in self?.context.requestTranscript(email: email) }
        picker.presenter = self
        picker.onPick = { [weak self] file in self?.upload(file) }
        conversationId = context.thread.conversationId
        draftKey = DraftStore.key(widgetToken: context.session.widgetToken, conversationId: conversationId)
        composer.text = DraftStore.draft(draftKey)
        restoreMemory()
        startObserving()
    }

    /// The rows on screen (tests).
    var itemsForTesting: [ThreadItem] { items }

    /// Everything the rows are built from.
    private struct RowInputs: Equatable {
        let thread: ThreadState
        let config: WidgetConfig
        let strings: Strings
        let minute: Date
        let lead: LeadItem?
        let greetingInList: Bool
        let fixedBusy: Bool
        let fixedFailed: Bool
        let uploadMessages: [String: String]
    }

    private var lastRowInputs: RowInputs?
    /// How often the rows were built (tests).
    private(set) var rowBuilds = 0

    // MARK: - What the screen keeps per conversation

    /// The reply target, the rating and its comment and the transcript's
    /// email outlive this screen (a rebuild in another look, the messenger
    /// opened again), like the draft.
    private func storeMemory() {
        guard !restoringMemory, !draftKey.isEmpty else { return }
        ThreadMemory.save(ThreadMemory.Entry(
            replyTo: reply?.quote, replyAuthor: reply?.author,
            rating: afterChat.rating, comment: afterChat.comment, transcriptEmail: afterChat.transcriptEmail,
            article: article
        ), for: draftKey)
    }

    private func restoreMemory() {
        restoringMemory = true
        defer { restoringMemory = false }
        let entry = ThreadMemory.entry(draftKey)
        if let quote = entry.replyTo {
            reply = (quote, entry.replyAuthor ?? "", quote.text)
        } else {
            reply = nil
            composer.hideReply()
        }
        article = entry.article
        composer.showArticle(article, context: context)
        afterChat.reset()
        afterChat.rating = entry.rating
        afterChat.comment = entry.comment
        afterChat.transcriptEmail = entry.transcriptEmail
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        syncDraft()
    }

    /// Texts that came back from the step before the chat. The composer
    /// writes every change to the store, so the two differ only when someone
    /// else wrote to it.
    private func syncDraft() {
        let stored = DraftStore.draft(draftKey)
        if stored != composer.text { composer.text = stored }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        visible = !covered
        context.session.setVisible(threadOnScreen: !covered)
        if composer.text.isEmpty == false || context.thread.messages.isEmpty {
            // A new chat or a draft: ready to type.
            if context.thread.canSend && context.thread.conversationId == nil { composer.textView.becomeFirstResponder() }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        visible = false
        context.session.setVisible(threadOnScreen: false)
        context.session.setTyping(false)
        dismissEmoji()
    }

    /// Direkt: a sheet comes over the chat or goes again. Under a sheet the
    /// chat is not what the visitor sees: no seen=1, no read marker.
    func setCovered(_ isCovered: Bool) {
        covered = isCovered
        guard view.window != nil, navigationController?.topViewController === self else { return }
        visible = !isCovered
        context.session.setVisible(threadOnScreen: !isCovered)
        if isCovered { context.session.setTyping(false) }
    }

    /// A new conversation in this same screen (the navigator found it on top).
    func reload() {
        lastRowInputs = nil
        items = []
        itemsById = [:]
        measured = [:]
        firstPaint = true
        following = true
        fixedFailed = false
        endFailed = false
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        dataSource.apply(snapshot, animatingDifferences: false)
        conversationId = context.thread.conversationId
        draftKey = DraftStore.key(widgetToken: context.session.widgetToken, conversationId: conversationId)
        composer.text = DraftStore.draft(draftKey)
        restoreMemory()
        render(context.state)
    }

    // MARK: - Render

    override func render(_ state: SessionState) {
        guard let config = state.config, let models = context.models else { return }
        let thread = state.thread ?? ThreadState()
        let theme = context.theme
        if env.update(traits: traitCollection) {
            // Fonts, appearance or the brand changed: every row draws and measures anew.
            measured = [:]
            var snapshot = dataSource.snapshot()
            if !snapshot.itemIdentifiers.isEmpty {
                snapshot.reconfigureItems(snapshot.itemIdentifiers)
                dataSource.apply(snapshot, animatingDifferences: false)
            }
            layout.invalidateLayout()
        }
        view.backgroundColor = theme[keyPath: context.design.style.canvas]

        trackConversation(thread)
        trackTranscript(thread)
        syncDraft()
        let style = context.design.style
        let model = style.headerNamesBusiness ? models.direktHeader(thread: thread) : models.header(thread: thread)
        header?.configure(HeaderContent(
            title: model.name, subline: model.subline, face: model.face, online: model.online,
            showsBack: !(self is StartScreen),
            badge: ScreenModels.unreadElsewhere(state.conversations, current: thread.conversationId)
        ), context: context)
        bottomFill.backgroundColor = style.bottomBackground.map { theme[keyPath: $0] } ?? .clear

        // Texts held for a step that is gone and could not be sent (the
        // conversation closed meanwhile) go back into the field: no text is
        // ever where the visitor cannot see it.
        if thread.hasHeldMessages && thread.gate == .none {
            context.leaveGate()
            syncDraft()
        }
        // The steps before the chat, when a message waits for them.
        if thread.hasHeldMessages && thread.gate != .none {
            if !gateRequested, navigationController?.topViewController === self {
                gateRequested = true
                navigator?.show(.gate, animated: true)
            }
        } else {
            gateRequested = false
        }

        for upload in thread.uploads { if let id = upload.messageId { uploadMessages[id] = upload.id } }
        // The rows are built again only when what they show changed: most
        // session changes (the unread count of other conversations, the
        // offline line, a poll that brought nothing new) leave them as they are.
        let now = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 60).rounded(.down) * 60)
        let inputs = RowInputs(
            thread: thread, config: config, strings: context.strings, minute: now,
            lead: style.greetingInThread ? nil : models.lead(thread: thread, conversations: state.conversations, formatting: context.formatting, now: now),
            greetingInList: style.greetingInThread, fixedBusy: fixedBusy, fixedFailed: fixedFailed, uploadMessages: uploadMessages
        )
        if inputs != lastRowInputs {
            lastRowInputs = inputs
            rowBuilds += 1
            apply(ThreadRowBuilder.build(.init(
                thread: thread, config: config, strings: context.strings, formatting: context.formatting,
                now: now, greetingInList: style.greetingInThread, lead: inputs.lead,
                fixedBusy: fixedBusy, fixedFailed: fixedFailed, uploadMessages: uploadMessages
            )))
        }
        renderBottom(state: state, thread: thread, config: config)
    }

    private func trackConversation(_ thread: ThreadState) {
        guard thread.conversationId != conversationId else { return }
        let previous = conversationId
        conversationId = thread.conversationId
        let nextKey = DraftStore.key(widgetToken: context.session.widgetToken, conversationId: thread.conversationId)
        if previous == nil {
            // The first message created the conversation: what is typed stays.
            DraftStore.save("", for: draftKey)
            ThreadMemory.save(ThreadMemory.Entry(), for: draftKey)
            draftKey = nextKey
            DraftStore.save(composer.text, for: draftKey)
            storeMemory()
        } else {
            draftKey = nextKey
            composer.text = DraftStore.draft(draftKey)
            restoreMemory()
            fixedFailed = false
        }
    }

    /// "Failed. Retry" shows 3 s, then the offer again (design 2.13.5).
    private func trackTranscript(_ thread: ThreadState) {
        guard thread.transcriptState == .failed else {
            afterChat.transcriptFailedUntil = nil
            return
        }
        guard afterChat.transcriptFailedUntil == nil else { return }
        afterChat.transcriptFailedUntil = Date().addingTimeInterval(3)
        transcriptTimer?.cancel()
        transcriptTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_050_000_000)
            guard let self, !Task.isCancelled else { return }
            let ids = self.items.filter { if case .transcript = $0.content { return true } else { return false } }.map(\.id)
            guard !ids.isEmpty else { return }
            ids.forEach { self.measured[$0] = nil }
            var snapshot = self.dataSource.snapshot()
            snapshot.reconfigureItems(ids)
            self.dataSource.apply(snapshot, animatingDifferences: false, completion: nil)
        }
    }

    private func renderBottom(state: SessionState, thread: ThreadState, config: WidgetConfig) {
        let theme = context.theme
        let strings = context.strings

        if offlineLine.isHidden && state.offline {
            // Said once when the line comes.
            Self.announcer(strings(.noConnection))
        }
        offlineLine.isHidden = !state.offline
        offlineLine.configure(strings(.noConnection), background: theme.bg2, dotColor: theme.ink3, theme: theme, pulse: false)
        let showsQueue = !thread.inEndState && !thread.closed
        if showsQueue, let position = thread.queuePosition {
            queueLine.isHidden = false
            let text = position <= 1 ? strings(.queueNext) : strings(.queuePosition, String(position))
            queueLine.configure(text, background: theme[keyPath: context.design.style.queueBackground], dotColor: theme.brand, theme: theme, pulse: true)
        } else if showsQueue, thread.waitingForTeam, !thread.resolved {
            queueLine.isHidden = false
            queueLine.configure(strings(.waitingNextAgent), background: theme[keyPath: context.design.style.queueBackground], dotColor: theme.brand, theme: theme, pulse: true)
        } else {
            queueLine.isHidden = true
        }
        notices.isHidden = offlineLine.isHidden && queueLine.isHidden

        let closed = thread.closed
        let endState = thread.inEndState && !closed
        closedLine.isHidden = !closed
        closedLine.viewWithTag(7)?.backgroundColor = theme.line
        closedLabel.attributedText = .styled(strings(.conversationClosedReadOnly), font: MessengerFont.font(13, traits: traitCollection), color: theme.ink3, lineHeight: 1.4, alignment: .center)
        closedLabel.accessibilityTraits = .staticText
        startNewWrap.isHidden = !endState
        startNew.title = strings(.startNewConversation)
        startNew.apply(theme)
        composer.isHidden = closed || endState
        if !composer.isHidden {
            composer.apply(
                context: context,
                mode: thread.botThinking ? .waiting : .enabled,
                canSend: thread.canSend,
                attachVisible: config.featureFilePicker,
                emojiVisible: config.featureEmojiPicker,
                placeholder: ScreenModels.isFresh(thread) ? (context.design.style.freshPlaceholder ?? .typeMessage) : .typeMessage,
                look: context.design.style.composer
            )
            picker.allowedTypes = config.allowedFileTypes
            composer.setAttachMenu(thread.canAttach ? picker.menu(strings: strings) : nil)
            if let reply { composer.showReply(author: reply.author, text: reply.text, context: context) }
            composer.showArticle(article, context: context)
            composer.setStatusLines(statusLines(thread: thread, config: config), context: context)
        } else {
            composer.textView.resignFirstResponder()
        }

        let canEnd = thread.canEnd || ending
        endButton.isHidden = !canEnd
        endButton.configure(ending ? strings(.ending) : strings(.endConversation), theme: theme, busy: ending)
        endFailure.isHidden = !endFailed || !canEnd
        endFailure.attributedText = .styled(strings(.endFailed), font: MessengerFont.font(12.5, traits: traitCollection), color: theme.error, alignment: .center)
        endFailure.accessibilityTraits = .staticText
        powered.configure(url: context.models?.poweredBy, strings: strings, theme: theme)
        chip.configure(theme, strings: strings)
    }

    /// Upload refusals stay 6 s over the field, then go (design 2.17).
    private func statusLines(thread: ThreadState, config: WidgetConfig) -> [(text: String, error: Bool)] {
        var lines: [(String, Bool)] = []
        for upload in thread.uploads where upload.phase == .failed {
            let text = uploadErrorText(upload.error ?? .failed, config: config)
            lines.append((text, true))
            if !shownUploadErrors.contains(upload.id) {
                shownUploadErrors.insert(upload.id)
                let id = upload.id
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 6_000_000_000)
                    self?.context.session.dismissUpload(id: id)
                }
            }
        }
        for text in uploadErrorLines.values { lines.append((text, true)) }
        return lines
    }

    private func uploadErrorText(_ code: UploadErrorCode, config: WidgetConfig) -> String {
        let strings = context.strings
        switch code {
        case .fileTooLarge: return strings(.uploadTooLarge, String(Int((Double(config.maxUploadBytes) / 1_048_576).rounded())))
        case .fileTypeNotAllowed: return strings(.uploadTypeNotAllowed)
        case .rateLimited: return strings(.uploadRateLimited)
        case .scanUnavailable: return strings(.uploadScanUnavailable)
        case .fileRejected: return strings(.uploadRejected)
        case .storageUnavailable: return strings(.uploadStorageUnavailable)
        case .uploadsDisabled: return strings(.uploadsDisabled)
        case .conversationClosed: return strings(.uploadConversationClosed)
        case .conversationNotStarted: return strings(.uploadNeedsMessage)
        case .failed: return strings(.uploadFailed)
        }
    }

    // MARK: - The list

    private func apply(_ next: [ThreadItem]) {
        let previous = itemsById
        var reconfigure: [String] = []
        var reload: [String] = []
        var inserted: [ThreadItem] = []
        /// Rows that are news to the visitor: new ones, and the bot's typing
        /// row that became its answer (same id).
        var arrived: [ThreadItem] = []
        for item in next {
            if let old = previous[item.id] {
                if old != item {
                    if kind(old) == kind(item) { reconfigure.append(item.id) } else { reload.append(item.id) }
                    if kind(old) == 2, kind(item) == 0 { arrived.append(item) }
                }
            } else {
                inserted.append(item)
                arrived.append(item)
            }
        }
        let idsChanged = next.map(\.id) != items.map(\.id)
        guard idsChanged || !reconfigure.isEmpty || !reload.isEmpty else { return }
        let nearEnd = isNearEnd
        let wasFirst = firstPaint
        items = next
        itemsById = Dictionary(next.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(next.map(\.id))
        snapshot.reconfigureItems(reconfigure)
        snapshot.reloadItems(reload)
        let insertedIds = Set(inserted.map(\.id))
        layout.animatedInserts = wasFirst ? [] : Set(next.enumerated().filter { insertedIds.contains($0.element.id) }.map { IndexPath(item: $0.offset, section: 0) })
        let visitorWrote = inserted.contains { if case .message(let m) = $0.content { return m.side == .visitor && m.pendingUuid != nil } else { return false } }
        let follow = following || nearEnd || visitorWrote || scrollToEndOnNextUpdate || wasFirst
        scrollToEndOnNextUpdate = false
        let animate = !wasFirst && !UIAccessibility.isReduceMotionEnabled
        dataSource.apply(snapshot, animatingDifferences: animate)
        // A row drawn anew in place may need another height (the transcript
        // banner that asks for an email, a filled answer): measured rows are
        // cached, so asking the layout again stays cheap.
        if !reconfigure.isEmpty { layout.invalidateLayout() }
        firstPaint = false
        if follow {
            following = true
            collectionView.layoutIfNeeded()
            scrollToEnd(animated: animate)
        }
        let incoming = arrived.compactMap { item -> MessageItem? in
            if case .message(let m) = item.content, m.side == .incoming { return m }
            return nil
        }
        if !wasFirst && !incoming.isEmpty {
            if !follow { showChip(true) }
            announce(incoming)
        }
    }

    private func kind(_ item: ThreadItem) -> Int {
        switch item.content {
        case .message: return 0
        case .dayLine, .activity, .divider: return 1
        case .typing: return 2
        case .buttons: return 3
        case .csat: return 4
        case .transcript: return 5
        case .lead: return 6
        }
    }

    /// What VoiceOver says for new replies; tests read it.
    static var announcer: @MainActor (String) -> Void = { text in
        guard UIAccessibility.isVoiceOverRunning else { return }
        Speech.announce(text)
    }

    private func announce(_ messages: [MessageItem]) {
        guard visible else { return }
        for message in messages.suffix(2) {
            Self.announcer(context.strings(.announceMessage, message.authorName, message.plainText))
        }
    }

    private func metrics(at index: Int, width: CGFloat) -> (height: CGFloat, top: CGFloat, bottom: CGFloat) {
        guard items.indices.contains(index), width > 0 else { return (0, 0, 0) }
        let item = items[index]
        if let hit = measured[item.id], hit.item == item, hit.width == width, hit.generation == env.generation {
            return (hit.height, item.top, item.bottom)
        }
        var messageLayout: MessageLayout?
        let height: CGFloat
        switch item.content {
        case .message(let message):
            let result = MessageCell.height(for: message, width: width, env: env)
            height = result.0
            messageLayout = result.1
        case .dayLine, .activity, .divider:
            height = SystemLineCell.height(item.content, width: width, env: env)
        case .typing(let typing):
            height = TypingCell.height(typing, width: width, env: env)
        case .buttons(let buttons):
            height = ButtonsCell.height(buttons, width: width, env: env)
        case .csat:
            height = sizeCsat(width: width)
        case .transcript:
            height = sizeTranscript(width: width)
        case .lead(let lead):
            let sizer = leadSizer ?? LeadCell(frame: CGRect(x: 0, y: 0, width: width, height: 100))
            leadSizer = sizer
            sizer.configure(lead, env: env)
            height = sizer.contentView.systemLayoutSizeFitting(CGSize(width: width, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        }
        measured[item.id] = (item, width, env.generation, height, messageLayout)
        return (height, item.top, item.bottom)
    }

    private func sizeCsat(width: CGFloat) -> CGFloat {
        guard let config = context.config else { return 0 }
        let sizer = csatSizer ?? CsatCell(frame: CGRect(x: 0, y: 0, width: width, height: 100))
        csatSizer = sizer
        sizer.configure(thread: context.thread, config: config, state: afterChat, env: env)
        return sizer.contentView.systemLayoutSizeFitting(CGSize(width: width, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
    }

    private func sizeTranscript(width: CGFloat) -> CGFloat {
        let sizer = transcriptSizer ?? TranscriptCell(frame: CGRect(x: 0, y: 0, width: width, height: 100))
        transcriptSizer = sizer
        sizer.configure(thread: context.thread, state: afterChat, env: env)
        return sizer.contentView.systemLayoutSizeFitting(CGSize(width: width, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
    }

    private func cell(_ collectionView: UICollectionView, indexPath: IndexPath, id: String) -> UICollectionViewCell {
        guard let item = itemsById[id] else { return UICollectionViewCell() }
        switch item.content {
        case .message(let message):
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: MessageCell.reuseId, for: indexPath) as! MessageCell
            cell.delegate = self
            let width = collectionView.bounds.width - layout.insets.left - layout.insets.right
            let messageLayout = measured[id].flatMap { $0.item == item && $0.width == width ? $0.layout : nil }
                ?? MessageLayout.make(message, width: width, env: env)
            cell.configure(message, layout: messageLayout, env: env)
            return cell
        case .dayLine, .activity, .divider:
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: SystemLineCell.reuseId, for: indexPath) as! SystemLineCell
            cell.configure(item.content, env: env)
            return cell
        case .typing(let typing):
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: TypingCell.reuseId, for: indexPath) as! TypingCell
            cell.configure(typing, env: env)
            return cell
        case .buttons(let buttons):
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: ButtonsCell.reuseId, for: indexPath) as! ButtonsCell
            cell.delegate = self
            cell.configure(buttons, env: env)
            return cell
        case .csat:
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: CsatCell.reuseId, for: indexPath) as! CsatCell
            if let config = context.config { cell.configure(thread: context.thread, config: config, state: afterChat, env: env) }
            return cell
        case .transcript:
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: TranscriptCell.reuseId, for: indexPath) as! TranscriptCell
            cell.configure(thread: context.thread, state: afterChat, env: env)
            return cell
        case .lead(let lead):
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: LeadCell.reuseId, for: indexPath) as! LeadCell
            cell.configure(lead, env: env)
            cell.onBanner = { [weak self] id in self?.navigator?.openConversation(id: id) }
            return cell
        }
    }

    // MARK: - Scrolling

    private var isNearEnd: Bool {
        guard let collectionView else { return true }
        let visibleBottom = collectionView.contentOffset.y + collectionView.bounds.height
        return visibleBottom >= collectionView.contentSize.height - 40
    }

    private func scrollToEnd(animated: Bool) {
        guard collectionView.bounds.width > 0, collectionView.bounds.height > 0 else {
            pendingScrollToEnd = true
            return
        }
        pendingScrollToEnd = false
        let maxY = max(0, collectionView.contentSize.height - collectionView.bounds.height)
        collectionView.setContentOffset(CGPoint(x: 0, y: maxY), animated: animated)
        showChip(false)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView.isTracking || scrollView.isDecelerating else { return }
        following = isNearEnd
        if following { showChip(false) }
    }

    private func showChip(_ show: Bool) {
        guard chip.isHidden == show else { return }
        if show {
            chip.isHidden = false
            chip.alpha = 0
            UIView.animate(withDuration: 0.16) { self.chip.alpha = 1 }
        } else {
            UIView.animate(withDuration: 0.16, animations: { self.chip.alpha = 0 }, completion: { _ in self.chip.isHidden = true })
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = collectionView.bounds.size
        defer {
            lastCollectionHeight = size.height
            lastCollectionWidth = size.width
        }
        guard size.width > 0, size.height > 0 else { return }
        if pendingScrollToEnd || size.width != lastCollectionWidth {
            // The first real size, or a rotation: measure, then the end (or stay in range).
            collectionView.layoutIfNeeded()
            if pendingScrollToEnd || following {
                pendingScrollToEnd = false
                collectionView.contentOffset = CGPoint(x: 0, y: max(0, collectionView.contentSize.height - size.height))
            } else {
                clampOffset()
            }
            return
        }
        guard lastCollectionHeight > 0, size.height != lastCollectionHeight else { return }
        // The keyboard or a taller composer changed the thread's height: keep the end in view.
        if following {
            collectionView.layoutIfNeeded()
            collectionView.contentOffset = CGPoint(x: 0, y: max(0, collectionView.contentSize.height - size.height))
        } else {
            collectionView.contentOffset.y += lastCollectionHeight - size.height
            clampOffset()
        }
    }

    /// Keeps the offset inside the content after it shrank.
    private func clampOffset() {
        let maxY = max(0, collectionView.contentSize.height - collectionView.bounds.height)
        collectionView.contentOffset.y = min(maxY, max(0, collectionView.contentOffset.y))
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard let env, env.update(traits: traitCollection) else { return }
        measured = [:]
        var snapshot = dataSource.snapshot()
        snapshot.reconfigureItems(snapshot.itemIdentifiers)
        dataSource.apply(snapshot, animatingDifferences: false)
        layout.invalidateLayout()
        render(context.state)
    }

    @objc private func threadTapped() {
        guard composer.textView.isFirstResponder else { return }
        view.endEditing(true)
    }

    // MARK: - Composer

    private func setUpComposer() {
        composer.onSend = { [weak self] text in self?.send(text) }
        composer.onTextChange = { [weak self] text in
            guard let self else { return }
            DraftStore.save(text, for: self.draftKey)
            self.context.session.setTyping(!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            self.updateTray(text)
            if !self.uploadErrorLines.isEmpty {
                self.uploadErrorLines = [:]
                self.render(self.context.state)
            }
        }
        composer.onCancelReply = { [weak self] in
            self?.reply = nil
            self?.composer.hideReply()
        }
        composer.onRemoveArticle = { [weak self] in
            guard let self else { return }
            self.article = nil
            self.composer.showArticle(nil, context: self.context)
        }
        composer.onEmoji = { [weak self] anchor in self?.toggleEmoji(anchor) }
        composer.onAttachUnavailable = { [weak self] in
            guard let self, self.context.thread.conversationId == nil else { return }
            // An upload never starts a conversation (design 2.17).
            self.uploadErrorLines["needsMessage"] = self.context.strings(.uploadNeedsMessage)
            self.render(self.context.state)
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                self?.uploadErrorLines["needsMessage"] = nil
                if let self { self.render(self.context.state) }
            }
        }
    }

    // MARK: - Direkt's tray (design 2.10.13)

    /// Articles for the last long word the visitor typed: searched 400 ms
    /// after the last key, at least 4 letters, up to 2 shown under the
    /// composer while there is text.
    private func updateTray(_ text: String) {
        guard context.design.style.articleTray, context.config?.helpCenterEnabled == true else { return }
        let query = ScreenModels.trayQuery(text)
        let hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !hasText || query.count < 4 {
            trayTask?.cancel()
            trayQuery = ""
            tray.show([], context: context)
            return
        }
        guard query != trayQuery else { return }
        trayQuery = query
        trayTask?.cancel()
        let help = context.session.help
        trayTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            let result = await help.search(query)
            guard let self, !Task.isCancelled, self.trayQuery == query else { return }
            let hits: [HelpArticleSummary]
            if case .success(let list) = result { hits = Array(list.prefix(2)) } else { hits = [] }
            let stillTyping = !self.composer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            self.tray.show(stillTyping ? hits : [], context: self.context)
        }
    }

    private func send(_ text: String) {
        if case .refused(let refusal) = context.sendMessage(text, replyTo: reply?.quote, article: article) {
            // Nothing was taken: the text stays where it is, with the reason.
            if let reason = context.refusalText(refusal) {
                uploadErrorLines["refused"] = reason
                render(context.state)
            }
            return
        }
        Haptics.tap()
        reply = nil
        composer.hideReply()
        // The article went with this message.
        article = nil
        composer.showArticle(nil, context: context)
        composer.text = ""
        DraftStore.save("", for: draftKey)
        updateTray("")
        following = true
        scrollToEndOnNextUpdate = true
    }

    private func upload(_ file: PickedFile) {
        let id = UUID().uuidString.lowercased()
        if let preview = file.preview {
            context.media.store(preview, key: "up:" + id, maxPixel: ceil(MessageLayout.imageWidth * UIScreen.main.scale))
        }
        following = true
        scrollToEndOnNextUpdate = true
        Haptics.tap()
        context.upload(file.source, fileName: file.name, mimeType: file.mimeType, id: id)
    }

    func toggleEmoji(_ anchor: UIView) {
        if emojiOverlay != nil {
            dismissEmoji()
            return
        }
        // While the panel shows, VoiceOver reaches only the panel; its escape
        // gesture closes it, and focus goes back to the emoji button.
        let overlay = ModalLayer(frame: view.bounds)
        overlay.onEscape = { [weak self] in self?.dismissEmoji() }
        overlay.accessibilityIdentifier = "deskwoot.emojiLayer"
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let tap = UITapGestureRecognizer(target: self, action: #selector(dismissEmojiTap))
        overlay.addGestureRecognizer(tap)
        // Inside the safe area: in landscape with the keyboard up the grid
        // gets the room above the field and scrolls.
        let safe = view.bounds.inset(by: view.safeAreaInsets)
        let anchorFrame = anchor.convert(anchor.bounds, to: view)
        let popover = EmojiPopover(
            theme: context.theme, maxWidth: safe.width - 16,
            maxHeight: anchorFrame.minY - 8 - (safe.minY + 8), language: context.strings.language
        )
        popover.onPick = { [weak self] emoji in
            self?.composer.insert(emoji)
            Haptics.tap()
        }
        var x = context.strings.isRightToLeft ? anchorFrame.minX : anchorFrame.maxX - popover.bounds.width
        x = min(max(safe.minX + 8, x), safe.maxX - popover.bounds.width - 8)
        let y = max(safe.minY + 8, anchorFrame.minY - popover.bounds.height - 8)
        popover.frame.origin = CGPoint(x: x, y: y)
        overlay.addSubview(popover)
        view.addSubview(overlay)
        emojiOverlay = overlay
        if !UIAccessibility.isReduceMotionEnabled {
            popover.transform = CGAffineTransform(scaleX: 0.85, y: 0.85)
            popover.alpha = 0
            UIView.animate(withDuration: 0.14, delay: 0, usingSpringWithDamping: 0.7, initialSpringVelocity: 0) {
                popover.transform = .identity
                popover.alpha = 1
            }
        }
        composer.emojiButton.accessibilityValue = nil
        AccessibilityFocus.moveTo(popover.firstEmoji ?? popover)
    }

    @objc private func dismissEmojiTap(_ tap: UITapGestureRecognizer) {
        guard let overlay = emojiOverlay else { return }
        let point = tap.location(in: overlay)
        if overlay.subviews.first?.frame.contains(point) == true { return }
        dismissEmoji()
    }

    private func dismissEmoji() {
        guard let overlay = emojiOverlay else { return }
        overlay.removeFromSuperview()
        emojiOverlay = nil
        AccessibilityFocus.moveTo(composer.emojiButton)
    }

    private func endConversation() {
        guard !ending else { return }
        Haptics.tap()
        ending = true
        endFailed = false
        render(context.state)
        context.endConversation { [weak self] ok in
            guard let self else { return }
            self.ending = false
            self.endFailed = !ok
            self.render(self.context.state)
        }
    }

    private func afterChatChanged() {
        // The comment grows the rating card: measure it again.
        if let id = items.first(where: { if case .csat = $0.content { return true } else { return false } })?.id {
            measured[id] = nil
            UIView.performWithoutAnimation { layout.invalidateLayout(); collectionView.layoutIfNeeded() }
        }
    }

    // MARK: - ThreadCellDelegate

    func open(_ url: URL) {
        navigator?.open(url)
    }

    func openAttachment(_ attachment: MessageItem.Attachment, from view: UIView) {
        guard let link = attachment.url else { return }
        if attachment.isImage {
            openImage(link: link, key: attachment.id, name: attachment.name, from: view)
            return
        }
        let media = context.media
        Task { @MainActor [weak self] in
            guard let file = await media.localFile(key: attachment.id, link: link, name: attachment.name), let self else { return }
            let preview = QLPreviewController()
            let source = FilePreviewSource(url: file)
            self.previewSource = source
            preview.dataSource = source
            preview.delegate = source
            self.present(preview, animated: true)
        }
    }

    func openImage(link: String, key: String, name: String, from view: UIView) {
        let placeholder = (view as? AttachmentView)?.imageView.image
        let viewer = ImageViewerViewController(media: context.media, key: key, link: link, name: name, placeholder: placeholder, strings: context.strings)
        // Focus comes back to the picture when the viewer closes.
        viewer.returnFocus = view
        present(viewer, animated: true)
    }

    func retry(_ uuid: String) {
        context.retry(uuid)
    }

    func discard(_ uuid: String) {
        context.discard(uuid)
    }

    func reply(to item: MessageItem) {
        guard item.canReply, let id = item.messageId else { return }
        let quote = MessageQuote(messageId: id, text: MessageText.quoted(item.replyText))
        reply = (quote, item.replyAuthor, quote.text)
        composer.showReply(author: item.replyAuthor, text: quote.text, context: context)
        composer.textView.becomeFirstResponder()
    }

    func jump(to itemId: String) {
        guard let index = items.firstIndex(where: { $0.id == itemId }), let frame = layout.frame(at: index) else { return }
        following = false
        let target = min(max(0, frame.midY - collectionView.bounds.height / 2), max(0, collectionView.contentSize.height - collectionView.bounds.height))
        collectionView.setContentOffset(CGPoint(x: 0, y: target), animated: !UIAccessibility.isReduceMotionEnabled)
        // The quoted row lights up 1.8 s (design 2.10.8).
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let self, let cell = self.collectionView.cellForItem(at: IndexPath(item: index, section: 0)) as? MessageCell else { return }
            self.highlight(cell.previewView)
        }
    }

    private func highlight(_ target: UIView) {
        let ring = CAShapeLayer()
        ring.path = UIBezierPath(roundedRect: target.bounds.insetBy(dx: -3, dy: -3), cornerRadius: 20).cgPath
        ring.fillColor = nil
        ring.lineWidth = 3
        ring.strokeColor = context.theme.brand.withAlphaComponent(0.45).resolvedColor(with: traitCollection).cgColor
        target.layer.addSublayer(ring)
        if UIAccessibility.isReduceMotionEnabled {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_800_000_000)
                ring.removeFromSuperlayer()
            }
            return
        }
        let animation = CAKeyframeAnimation(keyPath: "opacity")
        animation.values = [0, 1, 1, 0]
        animation.keyTimes = [0, 0.22, 0.6, 1]
        animation.duration = 1.8
        ring.opacity = 0
        ring.add(animation, forKey: "flash")
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_900_000_000)
            ring.removeFromSuperlayer()
        }
    }

    func mediaSizeChanged(key: String) {
        // Rows with this image are measured again; the visible end stays put.
        let ids = items.compactMap { item -> String? in
            guard case .message(let message) = item.content else { return nil }
            let hit = message.attachments.contains { $0.id == key } || (message.text.map { env.markdown($0, side: message.side).images.contains { $0.absoluteString == key } } ?? false)
            return hit ? item.id : nil
        }
        guard !ids.isEmpty else { return }
        for id in ids { measured[id] = nil }
        let distanceFromEnd = collectionView.contentSize.height - collectionView.contentOffset.y
        var snapshot = dataSource.snapshot()
        snapshot.reconfigureItems(ids)
        dataSource.apply(snapshot, animatingDifferences: false)
        layout.invalidateLayout()
        collectionView.layoutIfNeeded()
        if following {
            scrollToEnd(animated: false)
        } else {
            collectionView.contentOffset.y = max(0, collectionView.contentSize.height - distanceFromEnd)
        }
    }

    func press(_ button: ChatButton) {
        if case .fynnResolved = button {
            fixedBusy = true
            fixedFailed = false
            render(context.state)
            context.markResolved { [weak self] result in
                guard let self else { return }
                self.fixedBusy = false
                self.fixedFailed = result == .failed
                self.render(self.context.state)
            }
            return
        }
        following = true
        scrollToEndOnNextUpdate = true
        if case .refused(let refusal) = context.press(button), let reason = context.refusalText(refusal) {
            uploadErrorLines["refused"] = reason
            render(context.state)
        }
    }

    // MARK: - Context menu (copy and reply)

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard items.indices.contains(indexPath.item), case .message(let message) = items[indexPath.item].content else { return nil }
        let strings = context.strings
        var actions: [UIAction] = []
        let copyText = message.plainText
        if !copyText.isEmpty, message.text != nil || message.readback != nil {
            actions.append(UIAction(title: strings(.copyText), image: UIImage(systemName: "doc.on.doc")) { _ in
                UIPasteboard.general.string = copyText
            })
        }
        if message.canReply {
            actions.append(UIAction(title: strings(.reply), image: UIImage(systemName: "arrowshape.turn.up.left")) { [weak self] _ in
                self?.reply(to: message)
            })
        }
        guard !actions.isEmpty else { return nil }
        return UIContextMenuConfiguration(identifier: indexPath as NSIndexPath, previewProvider: nil) { _ in UIMenu(children: actions) }
    }

    func collectionView(_ collectionView: UICollectionView, previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        targetedPreview(configuration)
    }

    func collectionView(_ collectionView: UICollectionView, previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        targetedPreview(configuration)
    }

    private func targetedPreview(_ configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        guard let indexPath = configuration.identifier as? IndexPath,
              let cell = collectionView.cellForItem(at: indexPath) as? MessageCell
        else { return nil }
        let target = cell.previewView
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = UIBezierPath(roundedRect: target.bounds, cornerRadius: 18)
        return UITargetedPreview(view: target, parameters: parameters)
    }

    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool { false }
    func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool { false }

}
/// Direkt's start: the chat itself (design 2.7 "Direkt has no start page").
final class StartThreadViewController: ThreadViewController, StartScreen {}
#endif
