#if canImport(UIKit)
import HappyCore
import HappyLayout
import HappyStore
import HappyWire
import UIKit

/// Signed in: app/(app)/index.tsx and SessionsListWrapper.tsx. Home stays
/// the navigation root for the whole session and swaps its content as the
/// store changes (`HomeState`):
///   - until the machines are known, no computer, or none reachable with
///     nothing listed: a notice in home (`HomeNoticeViewController`),
///     never an onboarding screen;
///   - "No sessions yet" on a reachable computer with nothing on it;
///   - the session list otherwise.
///
/// Every state has home's bar: the computer filter at the left, its name
/// giving way to the link's status while the account isn't live, and
/// settings at the right. Accounts and servers are chosen in settings.
/// As the iPad's sidebar (`SidebarColumnTrait`) settings and compose are
/// the sidebar's own bar at its foot instead (`SidebarBottomBar`).
///
/// Nothing is typed here: compose in the bar (`compose()`) opens an empty
/// chat, whose first send starts the session (`LegacyComposeStart`). It is
/// offered in every state but Link Your Computer and, where a computer is
/// a home of its own (`Preference`), the offline checklist: with no
/// computer to reach there is nothing to start work on. There, the
/// account's picture leads to the profiles' settings, where a computer is
/// chosen instead.
///
/// Screens pushed over it (settings, server, troubleshoot) stay where they
/// are when a computer arrives, as they do in happy-app.
public final class LegacyHomeViewController: UIViewController, ComposeHosting {
    private let context: AppContext
    private let session: AccountSession
    /// Home's content worked out off the main thread from the account's
    /// home feed (`HomeDerivation`); only what changed is applied here.
    private var pipeline: ApplyPipeline<HomeDerivation.Input, HomeDerivation.Applied, HomeUpdate>?
    private var observation: ApplyObservation?
    /// Derives home again when a stamp or heading can next read differently
    /// (`HomeClockBoundary`), with no store change.
    private let clockWake = ClockWake()
    private var state: HomeContent?
    /// The home filter's choice, as last derived.
    private var grouping: SessionListGrouping = .flat
    private var machines: [HomeMachineOption] = []
    private var selectedMachineId: String?
    private var decisionsOnly = false
    private var content: UIViewController?
    /// The session the main panel beside home shows, on an iPad.
    private var shownSessionId: String?
    private var preparesArchives = false
    private lazy var computerButton: AccountSwitcherButton = {
        let button = AccountSwitcherButton()
        button.title = Strings.ComputerFilter.all
        button.picture = UIImage(systemName: "desktopcomputer")
        button.accessibilityIdentifier = "computer-filter"
        button.accessibilityLabel = Strings.ComputerFilter.title
        button.showsMenuAsPrimaryAction = true
        button.menu = filterMenu()
        button.frame.size = button.sizeThatFits(.zero)
        return button
    }()
    /// The list's room under the bar and above the toolbar, as home last
    /// stood with it (`HomeListRoom`).
    private var room: HomeListRoom?
    /// On top of the stack, neither coming nor going.
    private var standing = false
    /// Settings and compose at the foot, as the iPad's sidebar has them.
    private(set) lazy var bottomBar = SidebarBottomBar(
        composeTitle: Strings.Tablet.newSession,
        onSettings: { [weak self] in self?.openSettings() },
        onCompose: { [weak self] in self?.compose() }
    )
    /// The list whose foot the bottom bar shades.
    private weak var barFollows: UIScrollView?

    public init(context: AppContext, session: AccountSession) {
        self.context = context
        self.session = session
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        // No ground as the iPad's sidebar, where the system's sidebar shows.
        applyGround()
        registerForTraitChanges([SidebarColumnTrait.self]) { (self: Self, _) in
            self.applyGround()
            self.updateNavigation(animated: false)
        }
        bottomBar.isHidden = true
        view.addSubview(bottomBar)
        minimalBackButton()
        let pipeline = ApplyPipeline<HomeDerivation.Input, HomeDerivation.Applied, HomeUpdate>(
            input: HomeDerivation.Input(
                expandedProjects: context.account.localSettings.expandedProjects,
                // In the screens' language; a new one builds home again.
                unknownMachine: Strings.Home.unknownMachine
            ),
            state: HomeDerivation.Applied(),
            derive: { [clockWake] in HomeDerivation.derive($0, applied: $1, wake: clockWake) },
            apply: { [weak self] update in
                // Nothing from an account that is no longer the active one.
                guard let self, self.isCurrentAccount else { return false }
                ApplyPerf.measure(.home) { self.apply(update) }
                return true
            }
        )
        clockWake.onWake { [weak pipeline] in pipeline?.update { _ in } }
        pipeline.follow(session.homeFeed.snapshots()) { $0.snapshot = $1 }
        // FlatSessionRow's draft glyph: one draft appearing or going
        // reconfigures that row alone.
        pipeline.followDrafts(session.homeFeed, into: \.draftSessionIds)
        self.pipeline = pipeline
        observation = pipeline.observation
        // The link as home's title says it, and as this account's chats do.
        linkWatch = LegacyLink.link(for: session).watch { [weak self] in self?.headerState = $0 }
        networkWatch = NetworkPath.shared.watch { [weak self] satisfied in
            MainActor.assumeIsolated {
                guard let self else { return }
                let back = satisfied && !self.networkPath
                self.networkPath = satisfied
                // Back from airplane mode: reconnect, and send what waited, now.
                if back, self.isCurrentAccount { Task { [session = self.session] in await session.networkReturned() } }
            }
        }
        // An archive, leave or delete refused with no screen waiting on it
        // (sent after a relaunch, or once back online): put back already,
        // and said here, once. The stream ends when the session stops.
        let intents = session.sync.intents
        Task { @MainActor [weak self] in
            for await rejection in await intents.rejections() where !rejection.heard {
                guard let self, self.isCurrentAccount, let front = HomeSessionActions.front(of: self.view.window) else { continue }
                Alerts.show(Strings.Common.error, HomeSessionActions.message(SessionActionError(refusal: rejection.reason), rejection.intent.kind), on: front)
            }
        }
        // sync.ts `nativeUpdateSync`: asked at start and whenever the app
        // becomes active.
        checkNativeUpdate()
        NotificationCenter.default.addObserver(self, selector: #selector(appBecameActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        // Midnight, a new time zone, a clock set by hand: the stamps are
        // written again, off the main thread.
        NotificationCenter.default.addObserver(self, selector: #selector(clockChanged), name: UIApplication.significantTimeChangeNotification, object: nil)
    }

    private func applyGround() {
        view.backgroundColor = traitCollection.isSidebarColumn ? .clear : UIColor(Palette.groupedBackground)
    }

    /// Something can be started from compose: a computer is linked and,
    /// where a computer is a home of its own, one is reachable. The bar
    /// shows compose only then.
    var canCompose: Bool {
        if let selectedMachineId, !machines.contains(where: { $0.machineIds.contains(selectedMachineId) }) { return false }
        return switch state {
        case nil, .link?: false
        case .offline?: !Preference(variant: context.variant).isAvailable
        default: true
        }
    }

    deinit {
        clockWake.cancel()
    }

    @objc private func appBecameActive() {
        checkNativeUpdate()
        // A wake that fell due while the app was suspended.
        clockChanged()
    }

    @objc private func clockChanged() {
        pipeline?.update { _ in }
    }

    private func checkNativeUpdate() {
        guard let request = NativeUpdateCheck.Request.current() else { return }
        NativeUpdateCheck.shared.invalidate(api: session.api, request: request)
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        prepareArchivesIfNeeded()
        // The server may have changed on a screen pushed from here.
        updateNavigation(animated: animated)
        HomeToolbar.show(for: self, animated: animated)
    }

    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        standing = true
        // The bar and the toolbar are where home rests: the list's room is
        // read from them again.
        view.setNeedsLayout()
        view.layoutIfNeeded()
    }

    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        standing = false
        HomeToolbar.leave(self, animated: animated)
    }

    public override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        // UIKit doesn't always lay home out after the toolbar's return.
        view.setNeedsLayout()
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let bar = navigationController?.navigationBar {
            computerButton.maximumWidth = AccountSwitcherLayout.availableWidth(
                barWidth: bar.bounds.width, safeArea: LayoutInsets(bar.safeAreaInsets),
                trailingItems: navigationItem.rightBarButtonItems?.count ?? 0)
        }
        var control: CGRect?
        if !bottomBar.isHidden {
            let bar = bottomBar.layout(size: view.bounds.size, safeArea: LayoutInsets(view.safeAreaInsets))
            bottomBar.apply(bar, in: view.bounds)
            control = bar.bar
        }
        followList()
        let room = HomeListRoom(size: view.bounds.size, safeArea: LayoutInsets(view.safeAreaInsets), control: control, standing: standing, kept: room)
        self.room = room
        applyInsets(room.insets)
    }

    private var isCurrentAccount: Bool {
        context.account.session === session
    }

    /// Returns how many rows it touched.
    private func apply(_ update: HomeUpdate) -> Int {
        grouping = update.grouping
        let machinesChanged = machines != update.machines || selectedMachineId != update.selectedMachineId || decisionsOnly != update.decisionsOnly
        machines = update.machines
        selectedMachineId = update.selectedMachineId
        decisionsOnly = update.decisionsOnly
        let touched = update.contentChanged ? show(update) : 0
        if machinesChanged {
            let selected = machines.first { $0.machineIds.contains(selectedMachineId ?? "") }
            let machineTitle = selected?.name ?? (selectedMachineId == nil ? Strings.ComputerFilter.all : Strings.ComputerFilter.unavailable)
            computerButton.title = decisionsOnly ? "\(Strings.ComputerFilter.decisions) · \(machineTitle)" : machineTitle
            computerButton.frame.size = computerButton.sizeThatFits(.zero)
            navigationController?.navigationBar.setNeedsLayout()
            updateComputerStatus()
            updateNavigation(animated: false)
        }
        (content as? SessionListViewController)?.setArchiveModels(update.archiveModels, settings: update.archiveSettings)
        prepareArchivesIfNeeded()
        return touched
    }

    private func prepareArchivesIfNeeded() {
        let wanted = state?.kind == .list
        guard wanted != preparesArchives else { return }
        preparesArchives = wanted
        pipeline?.update { $0.preparesArchives = wanted }
    }

    /// The list's projects were opened or closed: derive the rows again.
    private func expandedProjectsChanged() {
        let expanded = context.account.localSettings.expandedProjects
        pipeline?.update { $0.expandedProjects = expanded }
    }

    /// The list pads itself under the header; every other state sees the
    /// padding as safe area, as SessionsListWrapper pads them.
    private func applyInsets(_ insets: HomeContentInsets) {
        guard let content else { return }
        let floating = true
        if let list = content as? SessionListViewController {
            list.contentInsets = insets
            setAdditionalSafeArea(.zero, on: list)
        } else {
            let extra = floating ? UIEdgeInsets(insets.additionalSafeArea(over: LayoutInsets(view.safeAreaInsets))) : .zero
            setAdditionalSafeArea(extra, on: content)
        }
    }

    private func setAdditionalSafeArea(_ insets: UIEdgeInsets, on child: UIViewController) {
        if child.additionalSafeAreaInsets != insets { child.additionalSafeAreaInsets = insets }
    }

    private func show(_ update: HomeUpdate) -> Int {
        let state = update.content
        let previous = self.state
        self.state = state
        var rows = 0
        switch (previous, state) {
        case (.loading?, .loading), (.link?, .link), (.offline?, .offline), (.loading?, .link), (.link?, .loading),
             (.loading?, .offline), (.offline?, .loading), (.link?, .offline), (.offline?, .link):
            // One notice in place, its words changed.
            (content as? HomeNoticeViewController)?.kind = Self.notice(state)
        case (.list?, .list(let model)):
            rows = (content as? SessionListViewController)?.apply(model, changeset: update.changeset, animated: view.window != nil) ?? 0
        default:
            embed(makeContent(for: update), animated: previous != nil)
            rows = state.list?.rows.count ?? 0
        }
        if update.kindChanged { updateNavigation(animated: previous != nil) }
        return rows
    }

    private func makeContent(for update: HomeUpdate) -> UIViewController {
        switch update.content {
        case .loading, .link, .offline:
            HomeNoticeViewController(context: context, session: session, kind: Self.notice(update.content))
        case .noSessions:
            makeNoSessions()
        case .list(let model):
            makeList(model, changeset: update.changeset)
        }
    }

    private func makeNoSessions() -> UIViewController {
        let controller = NoSessionsViewController(context: context, session: session)
        if decisionsOnly {
            controller.showEmptyDecisions { [weak self] in self?.pipeline?.update { $0.decisionsOnly = false } }
        } else {
            controller.onStartNewSession = { [weak self] in self?.compose() }
        }
        return controller
    }

    /// What home says in place of the list, under its own bar.
    private static func notice(_ content: HomeContent) -> HomeNoticeViewController.Kind {
        switch content {
        case .link: .noComputer
        case .offline(let choices, let hasArchived): .offline(choices, hasArchived: hasArchived)
        default: .connecting
        }
    }

    private func makeList(_ model: HomeListModel, changeset: RowChangeset) -> SessionListViewController {
        let controller = SessionListViewController(context: context, session: session)
        controller.selectedSessionId = shownSessionId
        // ProjectRow's `+` (ProjectHomeList.tsx `createWorkspace`): the
        // draft moves to the project, asking for a new workspace, and an
        // empty chat opens on it.
        controller.onCreateWorkspace = { [weak self] origin in
            guard let self, canCompose else { return false }
            NewSessionDraftStore.shared(for: context.account.localSettings).prepareWorkspace(origin)
            compose()
            return true
        }
        controller.onExpandedProjectsChange = { [weak self] in self?.expandedProjectsChanged() }
        controller.apply(model, changeset: changeset, animated: false)
        return controller
    }

    private func embed(_ next: UIViewController, animated: Bool) {
        let previous = content
        (previous as? SessionListViewController)?.deactivate()
        content = next
        previous?.willMove(toParent: nil)
        addChild(next)
        next.view.frame = view.bounds
        next.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let swap = {
            previous?.view.removeFromSuperview()
            self.view.insertSubview(next.view, at: 0)
        }
        if animated {
            UIView.transition(with: view, duration: 0.25, options: .transitionCrossDissolve, animations: swap)
        } else {
            swap()
        }
        previous?.removeFromParent()
        next.didMove(toParent: self)
        view.setNeedsLayout()
    }

    /// Home's own title and buttons in the bar, whatever it shows.
    private func updateNavigation(animated: Bool) {
        guard let state else { return }
        let floating = true
        if floating {
            let sidebar = traitCollection.isSidebarColumn
            navigationItem.leftBarButtonItem = filterItem
            let items: [HeaderBar.Trailing: UIBarButtonItem] = sidebar ? [:] : [.settings: settingsItem]
            bottomBar.isHidden = !sidebar
            bottomBar.showsCompose = canCompose
            // The same items each time: a button rebuilt under a finger
            // drops its tap, and home updates with every connection change.
            let toolbar = canCompose && !sidebar ? composeItems : nil
            if toolbarItems != toolbar { toolbarItems = toolbar }
            navigationItem.rightBarButtonItems = HeaderBar.trailing(items)
            if navigationController?.topViewController === self { HomeToolbar.show(for: self, animated: animated) }
        }
        view.setNeedsLayout()
    }

    /// The bottom bar shades the foot of the list on show, the first
    /// scroll view in it (UltraList's own, which a toolbar finds too).
    private func followList() {
        let list = bottomBar.isHidden ? nil : content.flatMap { Self.firstScrollView(in: $0.view) }
        guard list !== barFollows else { return }
        barFollows = list
        bottomBar.follow(list)
    }

    private static func firstScrollView(in view: UIView) -> UIScrollView? {
        var queue = [view]
        while !queue.isEmpty {
            let next = queue.removeFirst()
            if let scroll = next as? UIScrollView { return scroll }
            queue.append(contentsOf: next.subviews)
        }
        return nil
    }

    /// MainView.tsx `HeaderRight`: the grouping choice and a way to the
    /// appearance settings. happy-app draws it as a native SwiftUI menu with
    /// SF Symbols, so this one uses the same symbols.
    private func filterMenu() -> UIMenu {
        UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] completion in
                completion(self?.filterMenuElements() ?? [])
            },
        ])
    }

    func filterMenuElements() -> [UIMenuElement] {
        let all = UIAction(title: Strings.ComputerFilter.all, state: selectedMachineId == nil ? .on : .off) { [weak self] _ in
            self?.selectMachine(nil)
        }
        let computerChoices = machines.map { machine in
            let action = UIAction(title: machine.name, subtitle: Strings.Home.connectionStatus(machine.online ? .connected : .disconnected), identifier: UIAction.Identifier("computer-filter-\(machine.id)"), state: machine.machineIds.contains(selectedMachineId ?? "") ? .on : .off) { [weak self] _ in
                self?.selectMachine(machine.id)
            }
            return action
        }
        let computers = UIMenu(title: Strings.ComputerFilter.title, options: .displayInline, children: [all] + computerChoices)
        let current = grouping
        let options: [(SessionListGrouping, String)] = [
            (.flat, Strings.SessionsFilter.flatList),
            (.project, Strings.SessionsFilter.groupByProject),
        ]
        let choices: [UIMenuElement] = options.map { mode, title in
            UIAction(title: title, state: current == mode ? .on : .off) { [weak self] _ in
                self?.session.updateSettings(["sessionListGrouping": .string(mode.rawValue)])
            }
        }
        let grouping = UIMenu(
            title: Strings.SessionsFilter.groupingTitle,
            image: UIImage(systemName: "rectangle.grid.1x2"),
            options: .displayInline,
            children: choices
        )
        let appearance = UIAction(title: Strings.Home.appearanceSettings, image: UIImage(systemName: "paintpalette")) { [weak self] _ in
            guard let self else { return }
            push(.settingsAppearance, context: context)
        }
        let decisions = UIAction(title: Strings.ComputerFilter.decisions, image: UIImage(systemName: "checklist"),
                                 identifier: UIAction.Identifier("decisions-only"), state: decisionsOnly ? .on : .off) { [weak self] _ in
            self?.pipeline?.update { $0.decisionsOnly.toggle() }
        }
        return [computers, grouping, UIMenu(options: .displayInline, children: [decisions, appearance])]
    }

    func selectMachine(_ id: String?) {
        pipeline?.update { $0.selectedMachineId = id }
    }

    /// The relay's link remains visible even though account switching
    /// lives in settings. The selected computer is kept for VoiceOver.
    /// Not private, so a test can flip it.
    var headerState: Strings.HeaderStatus.State = .online {
        didSet {
            guard headerState != oldValue else { return }
            updateComputerStatus()
            linkAnnouncement?.cancel()
            let announcement = DispatchWorkItem { [weak self] in
                guard let self, headerState != announcedLink, viewIfLoaded?.window != nil else { return }
                announcedLink = headerState
                guard let words = AccountSwitcher.announcement(for: headerState) else { return }
                UIAccessibility.post(notification: .announcement, argument: words)
            }
            linkAnnouncement = announcement
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: announcement)
        }
    }
    private var announcedLink: Strings.HeaderStatus.State = .online
    private var linkAnnouncement: DispatchWorkItem?
    private func updateComputerStatus() {
        let status = Strings.HeaderStatus.title(headerState)
        computerButton.setStatus(status, animated: true, bar: navigationController?.navigationBar)
        computerButton.accessibilityValue = [status, computerButton.title].compactMap { $0 }.joined(separator: ", ")
    }
    private var linkWatch: Watch?

    /// Whether the phone has a way out at all (`NetworkPath`): its return
    /// reconnects at once.
    private var networkPath = NetworkPath.shared.isSatisfied
    private var networkWatch: NetworkPathWatch?

    private lazy var settingsItem = HeaderBar.settingsItem { [weak self] in self?.openSettings() }

    private lazy var composeItems: [UIBarButtonItem] = {
        let item = HeaderBar.composeItem { [weak self] in self?.compose() }
        item.sharesBackground = false
        return [.flexibleSpace(), item]
    }()

    private lazy var filterItem: UIBarButtonItem = {
        let item = UIBarButtonItem(customView: computerButton)
        item.accessibilityLabel = Strings.ComputerFilter.title
        // As `HeaderBar`'s own items are named, so a test finds it without
        // depending on the label's language.
        item.accessibilityIdentifier = "computer-filter"
        item.preferredMenuElementOrder = .fixed
        return item
    }()

    private func openSettings() {
        push(.settings, context: context)
    }

    /// A filtered computer is the destination. From All computers the
    /// person chooses one explicitly before opening an empty chat.
    func compose() {
        guard canCompose, let navigation = navigationController, navigation.topViewController === self,
              navigation.transitionCoordinator == nil else { return }
        if let selectedMachineId {
            guard let machine = machines.first(where: { $0.machineIds.contains(selectedMachineId) }) else { return }
            compose(on: machine)
        } else {
            let picker = UIAlertController(title: Strings.Home.selectMachine, message: nil, preferredStyle: .actionSheet)
            for machine in machines {
                picker.addAction(UIAlertAction(title: machine.name, style: .default) { [weak self] _ in
                    self?.compose(on: machine)
                })
            }
            picker.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
            picker.popoverPresentationController?.barButtonItem = toolbarItems?.last
            picker.popoverPresentationController?.sourceView = bottomBar
            picker.popoverPresentationController?.sourceRect = bottomBar.bounds
            present(picker, animated: true)
        }
    }

    func compose(on machine: HomeMachineOption) {
        guard let navigation = navigationController, navigation.topViewController === self,
              machines.contains(where: { $0.id == machine.id }) else { return }
        let drafts = NewSessionDraftStore.shared(for: context.account.localSettings)
        // This explicit computer starts a session. A kept Bot/Task
        // draft would otherwise reroute it to another capable computer.
        drafts.setCreatesBot(false)
        drafts.setCreatesTask(false)
        if !machine.machineIds.contains(drafts.draft.selectedMachineId ?? "") {
            drafts.setMachineId(machine.id)
        }
        let chat = LegacyChatViewController(context: context, session: session, sessionId: ComposeChat.makeId())
        // The keyboard first, then the push in its frame (`KeyboardPush`).
        KeyboardPush.push(chat, on: navigation)
    }
}

extension LegacyHomeViewController: MainPanelFollowing {
    /// Beside the main panel, the chat it shows keeps its row selected
    /// (SessionsList.tsx `selectedSessionId`).
    func mainPanelDidShow(_ root: UIViewController?) {
        shownSessionId = root.flatMap(TabletRoutes.route(of:))?.sessionId
        (content as? SessionListViewController)?.selectedSessionId = shownSessionId
    }
}

@MainActor
enum ComputerRow {
    /// A computer as troubleshoot.tsx lists it; a tap opens its machine
    /// screen.
    static func make(_ computer: TroubleshootComputer, onTap: @escaping () -> Void) -> ItemRowView {
        ItemRowView(
            title: computer.name,
            subtitle: computer.online ? nil : Strings.Troubleshoot.machineOffline,
            icon: ItemIcon(.ionicons("desktop-outline"), tint: Palette.textSecondary, size: 28),
            onTap: onTap
        )
    }
}

/// app/(app)/troubleshoot.tsx: what to check when every linked computer is
/// offline, the computers, and an AI prompt pointed at the local logs.
final class TroubleshootViewController: UIViewController {
    private let context: AppContext
    private let session: AccountSession
    private let list = GroupedListView()
    private let guide = TroubleshootGuideView()
    private let prompt = CopyPromptView()
    private var aiPrompt = ""
    private var copiedReset: Task<Void, Never>?

    init(context: AppContext, session: AccountSession) {
        self.context = context
        self.session = session
        super.init(nibName: nil, bundle: nil)
        followsTextSize()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        view = list
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = Strings.Troubleshoot.title
        guide.onOpenWebsite = { [weak self] in
            self?.openBrowser(Strings.Onboarding.desktopURL)
        }
        prompt.button.onTap = { [weak self] in self?.copyPrompt() }
    }

    /// The computers and the prompt, worked out off the main thread by the
    /// account's troubleshooting feed, and read only while this screen is
    /// on screen.
    private lazy var feed = VisibleFeed<TroubleshootState> { [weak self] state in
        guard let self, self.context.account.session === self.session else { return false }
        ApplyPerf.measure(.screen) {
            self.update(state)
            return state.computers.count
        }
        return true
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        feed.start { session.troubleshootingFeed.snapshots() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        feed.stop()
    }

    private func update(_ state: TroubleshootState) {
        aiPrompt = state.aiPrompt
        var sections: [UIView] = [guide]
        if !state.computers.isEmpty {
            sections.append(ItemGroupView(title: Strings.Troubleshoot.machines, rows: state.computers.map { computer in
                ComputerRow.make(computer) { [weak self] in
                    guard let self else { return }
                    push(.machine(id: computer.id), context: context)
                }
            }))
        }
        sections.append(prompt)
        list.sections = sections
    }

    private func copyPrompt() {
        UIPasteboard.general.string = aiPrompt
        prompt.button.title = Strings.Troubleshoot.copied
        copiedReset?.cancel()
        copiedReset = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.prompt.button.title = Strings.Troubleshoot.copyAiPrompt
        }
    }
}
#endif
