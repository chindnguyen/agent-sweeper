import SwiftUI

/// First-run setup, screen 16 (DESIGN §6: 912×632, not resizable). Draws its own 44pt title bar
/// (the window uses a hidden title bar, so the system traffic lights sit on top of it).
struct OnboardingView: View {
    @ObservedObject var model: OnboardingModel
    var home: String = ScanContext.resolveHome()
    var onFinish: () -> Void = {}
    @Environment(\.palette) private var p
    @Environment(\.isSnapshot) private var isSnapshot

    static let size = CGSize(width: 912, height: 632)

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            HStack(spacing: 0) {
                sidebar
                Rectangle().fill(p.border).frame(width: 1)
                main
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(p.bg)
        .foregroundColor(p.text)
    }

    private var titleBar: some View {
        ZStack {
            BrandLockup(fontSize: 13, iconSize: 18)
            if isSnapshot { HStack { SnapshotTrafficLights(); Spacer() }.padding(.horizontal, 14) }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 44)
        .background(p.panel)
        .overlay(Rule(color: p.border), alignment: .bottom)
    }

    // MARK: Sidebar

    private var sidebar: some View {
        let titles = [L("Language & look"), L("Folders"), L("Safety", context: "settings")]
        return VStack(alignment: .leading, spacing: 6) {
            Text(L("Setup")).monoLabel(0.85).foregroundColor(p.muted).padding(.bottom, 8)
            ForEach(0..<titles.count, id: \.self) { i in
                let n = i + 1, cur = n == model.step, done = n < model.step
                HStack(spacing: 10) {
                    Text(done ? "✓" : "\(n)")
                        .font(Typo.mono(11))
                        .frame(width: 20, height: 20)
                        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(cur ? p.accent : p.control, lineWidth: 1))
                    Text(titles[i]).font(Typo.body)
                }
                .foregroundColor(cur ? p.accent : (done ? p.body : p.muted))
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 3).fill(cur ? p.accentBg : .clear))
                .accessibilityAddTraits(cur ? .isSelected : [])
            }
            Spacer()
            Text(L("Change any of this later in Settings.")).font(Typo.small).foregroundColor(p.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 28)
        .frame(width: 220)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(p.panel)
    }

    // MARK: Main

    /// The step scrolls when it is taller than the window (step 2 grows with the folders found or
    /// added); the footer stays in place, so Back and Continue are always reachable.
    private var main: some View {
        VStack(spacing: 0) {
            Group {
                if isSnapshot {
                    // ImageRenderer draws no ScrollView content: show the top of the step, clipped.
                    stepContent.frame(minHeight: 0, maxHeight: .infinity, alignment: .top).clipped()
                } else {
                    ScrollView(.vertical) { stepContent }
                        .id(model.step)   // each step starts at its top
                }
            }
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var stepContent: some View {
        Group {
            switch model.step {
            case 1: StepLanguage(model: model.settings)
            case 2: StepFolders(model: model, home: home)
            default: StepSafety(model: model)
            }
        }
        .padding(.horizontal, 40)
        .padding(.top, 32)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text(L("Step \(model.step)/\(OnboardingModel.stepCount)")).font(Typo.mono(11)).textCase(.uppercase).foregroundColor(p.muted)
            Spacer()
            if model.canGoBack {
                Button(L("Back")) { model.back() }.buttonStyle(.sweep(.secondary, large: true))
            }
            Button(model.isLastStep ? L("Start scanning") : L("Continue")) { model.next(onFinish: onFinish) }
                .buttonStyle(.sweep(.primary, large: true))
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 40)
        .padding(.vertical, 16)
        .overlay(Rule(color: p.border), alignment: .top)
    }
}

// MARK: - Shared pieces

private struct Heading: View {
    @Environment(\.palette) private var p
    let title: String
    let lead: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(Typo.sans(24, .semibold)).foregroundColor(p.text)
            Text(lead).font(Typo.sans(14)).foregroundColor(p.secondary).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct MonoCaption: View {
    @Environment(\.palette) private var p
    let text: String
    var body: some View { Text(text).monoLabel(0.85).foregroundColor(p.muted) }
}

// MARK: - Step 1: language & appearance

private struct StepLanguage: View {
    @ObservedObject var model: SettingsModel
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Heading(title: L("Welcome to Agent Sweeper"),
                    lead: L("Find and clean up what AI coding agents leave on your Mac: worktrees, simulators, caches, transcripts. Nothing is deleted without your OK."))
            MonoCaption(text: L("Interface language"))
            VStack(spacing: 8) {
                ForEach(SettingsModel.languageOrder, id: \.self) { l in languageOption(l) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L("Interface language"))
            Text(L("Language and appearance follow macOS by default.")).font(Typo.small).foregroundColor(p.muted)
            MonoCaption(text: L("Appearance")).padding(.top, 4)
            HStack(spacing: 8) {
                ForEach(AppAppearance.allCases, id: \.self) { a in themeCard(a) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L("Appearance"))
        }
    }

    private func languageOption(_ l: AppLanguage) -> some View {
        let on = model.language == l
        let title: String
        let sub: String
        switch l {
        case .system: title = L("Match system"); sub = L("macOS is set to \(model.languageName(model.systemLanguage()))")
        case .vi: title = "Tiếng Việt"; sub = L("Vietnamese interface")
        case .en: title = "English"; sub = L("English interface")
        }
        return Button { model.language = l } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle().strokeBorder(on ? p.accent : p.control, lineWidth: 1.5).frame(width: 16, height: 16)
                    if on { Circle().fill(p.accent).frame(width: 8, height: 8) }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Typo.sans(14, .medium)).foregroundColor(p.text)
                    Text(sub).font(Typo.small).foregroundColor(p.secondary)
                }
                Spacer()
                if l == .system { Text(L("Default")).monoLabel(0.55).foregroundColor(p.accent) }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 4).fill(on ? p.accentBg : p.surface))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(on ? p.accent : p.control, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    private func themeCard(_ a: AppAppearance) -> some View {
        let on = model.appearance == a
        let sysDark = model.systemIsDark()
        let title: String, sub: String
        let left: Palette, right: Palette
        switch a {
        case .system: title = L("Match system"); sub = L("macOS is \(sysDark ? L("Dark") : L("Light"))"); left = .dark; right = .light
        case .dark: title = L("Dark"); sub = L("Console, dark"); left = .dark; right = .dark
        case .light: title = L("Light"); sub = L("Console, light"); left = .light; right = .light
        }
        func half(_ q: Palette) -> some View {
            VStack(alignment: .leading, spacing: 4) {
                RoundedRectangle(cornerRadius: 2).fill(q.control).frame(height: 4).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, 18)
                RoundedRectangle(cornerRadius: 2).fill(q.accentFill).frame(height: 4).padding(.trailing, 34)
                Spacer(minLength: 0)
            }
            .padding(6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(q.bg)
        }
        return Button { model.appearance = a } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 0) { half(left); half(right) }
                    .frame(height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(p.border, lineWidth: 1))
                HStack {
                    Text(title).font(Typo.sans(13, .medium)).foregroundColor(p.text)
                    Spacer()
                    if a == .system { Text(L("Default")).font(Typo.mono(10)).tracking(0.5).textCase(.uppercase).foregroundColor(p.accent) }
                }
                Text(sub).font(Typo.sans(11.5)).foregroundColor(p.secondary).padding(.top, -6)
            }
            .padding(8)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 4).fill(on ? p.accentBg : p.surface))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(on ? p.accent : p.control, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }
}

// MARK: - Step 2: project folders

private struct StepFolders: View {
    @ObservedObject var model: OnboardingModel
    let home: String
    @Environment(\.palette) private var p
    @Environment(\.isSnapshot) private var isSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Heading(title: L("Choose project folders"),
                    lead: L("Suggested from where coding agents have worked on this Mac. Pick as many as you like; the app looks for repos in each one and one level down."))
            if model.result == nil {
                Text(L("Looking at agent history…")).font(Typo.small).foregroundColor(p.muted)
            } else {
                if !model.suggestions.isEmpty {
                    MonoCaption(text: L("Found from agent history"))
                    ForEach(model.suggestions.prefix(3), id: \.path) { s in folderOption(s.path, meta: OnboardingCopy.suggestionMeta(s),
                                                                                       recommended: s.recommended, enabled: s.accessible) }
                } else if model.manual.isEmpty {
                    Text(L("No agent history found. Choose the folder that holds your git projects."))
                        .font(Typo.small).foregroundColor(p.secondary)
                }
                ForEach(model.manual, id: \.self) { m in folderOption(m, meta: L("added manually"), recommended: false, enabled: true) }
                ForEach((model.result?.skipped ?? [:]).keys.sorted(), id: \.self) { path in
                    Text(OnboardingCopy.skippedNote(path, home: home)).font(Typo.small).foregroundColor(p.muted)
                }
            }
            Button("+ " + L("Add folder…")) {
                guard !isSnapshot, let path = FolderPicker.choose() else { return }
                model.addManual(path)
            }
            .buttonStyle(.sweep(.secondary))
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "info.circle").font(.system(size: 13)).foregroundColor(p.accent).padding(.top, 1)
                Text(privacyNote).font(Typo.small).foregroundColor(p.secondary).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 4).fill(p.panel))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(p.border, lineWidth: 1))
            MonoCaption(text: L("What to scan"))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(CategoryCopy.settingsOrder) { c in
                    CheckRow(title: CategoryCopy.title(c), isOn: model.categories.contains(c)) { _ in model.toggle(c) }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 3).fill(p.surface))
                        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(p.border, lineWidth: 1))
                }
            }
            // DESIGN §8: the user's files, optional and not ticked.
            HStack(spacing: 8) {
                ForEach(Category.fileCategories) { c in
                    CheckRow(title: CategoryCopy.title(c), isOn: model.categories.contains(c)) { _ in model.toggle(c) }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 3).fill(p.surface))
                        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(p.border, lineWidth: 1))
                        .fixedSize()
                }
                Text(L("Your files · optional. macOS asks for access to Downloads and the Desktop when they are scanned."))
                    .font(Typo.small).foregroundColor(p.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var privacyNote: String {
        let drives = model.externalVolumes
        if drives.isEmpty {
            return L("No folder has been opened yet. When you press Continue, macOS may ask for access to the folders you chose.")
        }
        return L("No folder has been opened yet. When you press Continue, macOS may ask for access to the \(drives.joined(separator: ", ")) drive.")
    }

    private func folderOption(_ path: String, meta: String, recommended: Bool, enabled: Bool) -> some View {
        let on = model.selected.contains(path)
        return Button { if enabled { model.toggle(path) } } label: {
            HStack(spacing: 12) {
                CheckBox(state: on ? .on : .off, disabled: !enabled, label: path) { model.toggle(path) }
                VStack(alignment: .leading, spacing: 4) {
                    Text(path).font(Typo.mono(13)).foregroundColor(p.text).lineLimit(1).truncationMode(.middle)
                    Text(meta).font(Typo.mono(11)).foregroundColor(p.secondary).lineLimit(1)
                }
                Spacer()
                if recommended { Text(L("Suggested")).monoLabel(0.55).foregroundColor(p.accent) }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 4).fill(on ? p.accentBg : p.surface))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(on ? p.accentBorder : p.border, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Step 3: safety

private struct StepSafety: View {
    @ObservedObject var model: OnboardingModel
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Heading(title: L("Our safety promise"),
                    lead: L("Agent Sweeper only scans when you open it or on schedule, and always asks before deleting."))
            VStack(alignment: .leading, spacing: 10) {
                ForEach([L("Nothing is deleted until you confirm."),
                         L("Your data goes to the Trash, so you can restore it."),
                         L("Only caches that rebuild themselves are deleted outright."),
                         L("Simulators and anything you cannot restore need an extra checkbox.")], id: \.self) { rule in
                    HStack(alignment: .top, spacing: 10) {
                        Text("✓").font(Typo.mono(13)).foregroundColor(p.safe)
                        Text(rule).font(Typo.body).foregroundColor(p.body).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
            option(L("Open at login"), isOn: model.launchAtLogin) { model.launchAtLogin.toggle() }
            option(L("Show icon in the menu bar"), isOn: model.showMenuBarIcon) { model.showMenuBarIcon.toggle() }
        }
    }

    private func option(_ title: String, isOn: Bool, _ toggle: @escaping () -> Void) -> some View {
        CheckRow(title: title, isOn: isOn) { _ in toggle() }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .card()
    }
}
