import Foundation

/// State of the first-run setup (screen 16, SPEC §11). Language and appearance are written to
/// settings as soon as they are picked, so the onboarding itself switches at once. Everything else is
/// written when the user presses "Start scanning".
@MainActor
final class OnboardingModel: ObservableObject {
    let settings: SettingsModel
    @Published var step = 1
    /// nil while the suggester runs.
    @Published private(set) var result: FolderSuggester.Result?
    /// Folders ticked (suggested or added by hand), by path.
    @Published var selected: Set<String> = []
    /// Folders added with "Add folder…" (not from the suggester).
    @Published private(set) var manual: [String] = []
    @Published var categories: Set<Category> = Set(Category.diskCategories)
    @Published var launchAtLogin = true
    @Published var showMenuBarIcon = true

    static let stepCount = 3

    init(settings: SettingsModel) {
        self.settings = settings
        // Folders already in settings (from a previous run) start ticked.
        for f in settings.folders {
            manual.append(f.path)
            selected.insert(f.path)
        }
        categories = settings.settings.enabledCategories
        launchAtLogin = settings.settings.launchAtLogin
        showMenuBarIcon = settings.settings.showMenuBarIcon
    }

    // MARK: Step 2

    /// Runs the suggester (SPEC §7) off the main thread. Reads agent history only, plus each
    /// suggested parent folder to count its repos.
    func loadSuggestions(home: String = ScanContext.resolveHome()) {
        guard result == nil else { return }
        Task.detached(priority: .userInitiated) {
            let r = FolderSuggester(home: home).suggest()
            await MainActor.run { self.setResult(r) }
        }
    }

    /// The suggester's answer: the recommended folder starts ticked.
    func setResult(_ r: FolderSuggester.Result) {
        result = r
        // A folder already listed by hand that the suggester also found shows once, as a suggestion.
        let suggested = Set(r.suggestions.map { FS.resolvedOrSelf($0.path) })
        for m in manual where suggested.contains(FS.resolvedOrSelf(m)) {
            if let s = r.suggestions.first(where: { FS.resolvedOrSelf($0.path) == FS.resolvedOrSelf(m) }) { selected.insert(s.path) }
        }
        manual.removeAll { suggested.contains(FS.resolvedOrSelf($0)) }
        for s in r.suggestions where s.recommended { selected.insert(s.path) }
    }

    var suggestions: [FolderSuggester.Suggestion] { result?.suggestions ?? [] }

    func addManual(_ path: String) {
        let resolved = FS.resolvedOrSelf(path)
        if let s = suggestions.first(where: { FS.resolvedOrSelf($0.path) == resolved }) {
            selected.insert(s.path)
            return
        }
        if !manual.contains(where: { FS.resolvedOrSelf($0) == resolved }) { manual.append(path) }
        selected.insert(path)
    }

    func toggle(_ path: String) {
        if selected.contains(path) { selected.remove(path) } else { selected.insert(path) }
    }

    func toggle(_ c: Category) {
        if categories.contains(c) { categories.remove(c) } else { categories.insert(c) }
    }

    /// Ticked folders in display order (suggestions first, then manual ones), unreachable ones left out.
    var chosenFolders: [ProjectFolder] {
        let auto = suggestions.filter { selected.contains($0.path) && $0.accessible }
            .map { ProjectFolder(path: $0.path, source: .auto, bookmark: nil) }
        let hand = manual.filter { selected.contains($0) }.map { ProjectFolder(path: $0, source: .manual, bookmark: nil) }
        return auto + hand
    }

    /// Volume names of external drives among the ticked folders ("External"), for the access note.
    var externalVolumes: [String] {
        var out: [String] = []
        for f in chosenFolders {
            let m = SettingsModel.mountPoint(of: f.path)
            guard m != "/" else { continue }
            let name = (m as NSString).lastPathComponent
            if !out.contains(name) { out.append(name) }
        }
        return out
    }

    // MARK: Navigation

    var canGoBack: Bool { step > 1 }
    var isLastStep: Bool { step == Self.stepCount }

    func back() { step = max(1, step - 1) }

    /// Continue, or on the last step save everything and finish.
    func next(onFinish: () -> Void) {
        if step < Self.stepCount {
            step += 1
            if step == 2 { loadSuggestions() }
        } else {
            finish()
            onFinish()
        }
    }

    /// Writes the choices to settings (SPEC §11, §13). Auto clean is never part of onboarding.
    func finish() {
        let s = settings.settings
        s.projectFolders = chosenFolders
        s.enabledCategories = categories
        s.showMenuBarIcon = showMenuBarIcon
        settings.setLaunchAtLogin(launchAtLogin)
        s.onboardingCompleted = true
    }
}

/// Strings of the onboarding that depend on data.
enum OnboardingCopy {
    /// "45 repos · Claude Code 321 · Cursor 57 · Windsurf 3"
    static func suggestionMeta(_ s: FolderSuggester.Suggestion) -> String {
        guard s.accessible else { return L("not reachable") }
        let order = FolderSuggester.Tool.allCases.map(\.displayName)
        let tools = order.compactMap { name in s.sessions[name].map { "\(name) \(L10n.number($0, L10n.current))" } }
        return ([L("\(s.repoCount) repos")] + tools).joined(separator: " · ")
    }

    /// "~/Sites exists but holds no git repos, so it is not suggested."
    static func skippedNote(_ path: String, home: String) -> String {
        L("\(Fmt.abbreviate(path, home: home)) exists but holds no git repos, so it is not suggested.")
    }
}
