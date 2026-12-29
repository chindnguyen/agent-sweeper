import Foundation

// Worktree logic (verified on real data). Commands go through an injectable runner, and each
// worktree can be turned into a CleanItem.

enum WTStatus {
    case safe, missing, hasWork, locked, active, offline, leftover

    var title: String {
        switch self {
        case .safe: return L("Safe to remove")
        case .missing: return L("Folder gone")
        case .hasWork: return L("Has work")
        case .locked: return L("Locked")
        case .active: return L("Recently used")
        case .offline: return L("Drive not connected")
        case .leftover: return L("Left over")
        }
    }
}

struct WorktreeInfo: Identifiable, Hashable {
    var id: String { path }
    let repo: String
    let path: String
    let branch: String
    let idle: Int          // days since last activity
    let changed: Int
    let untracked: Int
    let unpushed: Int
    let merged: Bool
    let locked: Bool
    let isMissing: Bool
    /// The folder could not be checked (its drive is not mounted, or stat failed for another reason
    /// than "no such file"): it may well still exist, so nothing is done to it.
    var isOffline: Bool = false
    /// The folder is there without its `.git` file: a removal that was stopped halfway, or someone deleted
    /// the file. git only has a record left to prune, which says nothing about what is in the folder.
    var isLeftover: Bool = false
    /// Newest activity signal (seconds since 1970), 0 if unknown or missing.
    var lastActivity: TimeInterval = 0
    /// Untracked files a coding agent writes into every worktree (`.claude/settings.local.json`…),
    /// relative to the worktree: not work, removed with it (not counted in `untracked`).
    var agentFiles: [String] = []

    /// Another worktree inside this one's folder (an agent started from a worktree makes its own there).
    /// `git worktree remove` would delete it with everything in it, committed or not.
    var nested: String?

    /// Any other checkout in the folder, found by a full search. Only searched when its work is
    /// done: `.none` on one with work, or locked, says nothing.
    var inner: InnerCheckout = .none

    /// Git-ignored files found nowhere else, which go with it. Only looked for when its work is done.
    var localFiles = WorktreeLocalFiles()

    /// `merged` through a squash commit: main has the work, not the branch's own commits.
    var squashMerged: Bool = false

    var isDetached: Bool { branch.isEmpty || branch.hasPrefix("(") }

    var repoName: String { (repo as NSString).lastPathComponent }
    var name: String { (path as NSString).lastPathComponent }

    /// Merged, nothing changed, untracked or unpushed, not locked: the work is done. Nobody knows that of a leftover folder.
    var isDone: Bool { !isLeftover && !locked && changed == 0 && untracked == 0 && unpushed == 0 && merged && nested == nil && inner == .none }

    /// `mergedIdleDays`: the shorter wait for a worktree whose work is done (nil = `n`).
    func status(idleDays n: Int, mergedIdleDays: Int? = nil) -> WTStatus {
        if isOffline { return .offline }
        // git never prunes a locked worktree: report it as locked, not as something we can prune.
        if isMissing { return locked ? .locked : .missing }
        if idle < threshold(idleDays: n, mergedIdleDays: mergedIdleDays) { return .active }
        if locked { return .locked }
        if changed > 0 || untracked > 0 || unpushed > 0 || !merged || nested != nil || inner != .none { return .hasWork }
        if isLeftover { return .leftover }
        return .safe
    }

    var detail: String {
        if isOffline { return L("Drive not connected, folder may still exist") }
        if isMissing { return L("Registered in git, folder is gone") }
        var parts: [String] = []
        if changed > 0 { parts.append(L("\(changed) modified")) }
        if untracked > 0 { parts.append(L("\(untracked) untracked")) }
        if unpushed > 0 { parts.append(L("\(unpushed) unpushed")) }
        if !merged { parts.append(L("not merged")) }
        if let nested { parts.append(L("contains worktree \(nested)")) }
        switch inner {
        case .none: break
        case .found(let rel): parts.append(L("contains git checkout \(rel)"))
        case .unreadable(let rel): parts.append(L("could not look inside \(rel)"))
        }
        if locked { parts.append("locked") }
        if parts.isEmpty {
            if squashMerged {
                return agentFiles.isEmpty ? L("Clean, squash merged") : L("Clean, squash merged · only agent settings untracked")
            }
            return agentFiles.isEmpty ? L("Clean, merged") : L("Clean, merged · only agent settings untracked")
        }
        return parts.joined(separator: ", ")
    }

    /// SPEC §5.1 mapping of the 1.0 status to a safety tier and action.
    func threshold(idleDays n: Int, mergedIdleDays: Int?) -> Int {
        isDone ? (mergedIdleDays ?? n) : n
    }

    func cleanItem(idleDays: Int, mergedIdleDays: Int? = nil) -> CleanItem {
        let s = status(idleDays: idleDays, mergedIdleDays: mergedIdleDays)
        let wait = threshold(idleDays: idleDays, mergedIdleDays: mergedIdleDays)
        let safety: Safety
        let action: CleanAction?
        let reason: String
        switch s {
        case .missing:
            action = .gitWorktreePrune(repo: repo, path: path)
            if isDetached {
                // Commits made on a detached HEAD are only reachable from that worktree's HEAD,
                // which pruning deletes: they would be lost at the next gc.
                safety = .review; reason = L("Folder is gone; detached HEAD may hold commits found nowhere else")
            } else {
                safety = .safe; reason = detail
            }
        case .offline:
            safety = .keep; action = nil; reason = detail
        case .leftover:
            // Nobody can tell what in it is the user's: to the Trash, chosen by hand. The record is pruned once
            // the folder is gone.
            safety = .review; action = .trash([path])
            reason = L("No longer a git worktree, its .git file is gone; the folder goes to the Trash")
        case .safe:
            // Never "safe" with files that would be lost for good: chosen by hand, their names in the reason.
            safety = localFiles.isEmpty ? .safe : .review
            // The branch that may go with it. Never a squash-merged one: main lacks its commits.
            action = .gitWorktreeRemove(repo: repo, path: path, branch: isDetached || squashMerged ? nil : branch)
            reason = localFiles.isEmpty ? detail
                : localFiles.isUnknown ? L("Could not check its git-ignored files")
                : L("Only in this worktree, not in git: \(localFiles.list)")
        case .active:
            // Not "in use": used within the idle threshold (Settings), so it is left alone for now.
            safety = .keep; action = nil
            reason = idle == 0 ? L("Used today; kept for \(wait) days after last use")
                : idle == 1 ? L("Used yesterday; kept for \(wait) days after last use")
                : L("Used \(idle) days ago; kept for \(wait) days after last use")
        case .locked, .hasWork:
            safety = .keep; action = nil; reason = detail
        }
        return CleanItem(id: path, category: .worktrees, title: name, path: path, repoPath: repo, safety: safety,
                         reason: reason, bytes: nil,
                         lastUsed: lastActivity > 0 ? Date(timeIntervalSince1970: lastActivity) : nil,
                         action: action)
    }
}

struct WorktreeInspector {
    struct RawWT { var path = ""; var branch = ""; var locked = false; var prunable = false; var head = "" }

    /// Read once per repo during a full scan so each worktree needs fewer `git` processes
    /// (118 worktrees took 732 processes, ~6 s of a scan).
    struct RepoFacts {
        /// Commit time of each worktree's HEAD, by sha (one `git log --no-walk` for the repo).
        var commitTimes: [String: TimeInterval] = [:]
        /// `main` is a remote-tracking ref: a HEAD merged into it has nothing unpushed.
        var mainIsRemote = false
    }

    var runner: CommandRunning = ProcessRunner()
    /// Longest the check for a squash merge may take for one worktree, in seconds; then it counts as not merged.
    var squashTime: TimeInterval = 60

    private func git(_ args: [String], _ dir: String) -> ShellResult { Shell.git(args, in: dir, runner: runner) }

    func listWorktrees(repo: String) -> [RawWT] { readWorktrees(repo: repo) ?? [] }

    /// nil when git gave no list, which is not "no worktrees".
    func readWorktrees(repo: String) -> [RawWT]? {
        let listing = git(["worktree", "list", "--porcelain"], repo)
        guard listing.code == 0 else { return nil }
        let out = listing.out
        var res: [RawWT] = []
        var cur: RawWT?
        for line in out.components(separatedBy: "\n") {
            if line.hasPrefix("worktree ") {
                if let c = cur { res.append(c) }
                cur = RawWT(path: String(line.dropFirst(9)))
            } else if line.hasPrefix("HEAD ") {
                cur?.head = String(line.dropFirst(5))
            } else if line.hasPrefix("branch ") {
                cur?.branch = String(line.dropFirst(7)).replacingOccurrences(of: "refs/heads/", with: "")
            } else if line == "detached" {
                cur?.branch = "(detached)"
            } else if line.hasPrefix("locked") {
                cur?.locked = true
            } else if line.hasPrefix("prunable") {
                cur?.prunable = true
            }
        }
        if let c = cur { res.append(c) }
        return Array(res.dropFirst())   // first entry is the main checkout
    }

    /// The ref a worktree must already be contained in to count as merged.
    func mainRef(repo: String) -> String {
        let r = git(["symbolic-ref", "--short", "refs/remotes/origin/HEAD"], repo)
        if r.code == 0, !r.out.isEmpty { return r.out }
        for c in ["origin/main", "origin/master", "main", "master"]
        where git(["rev-parse", "--verify", "--quiet", c], repo).code == 0 { return c }
        return git(["rev-parse", "HEAD"], repo).out
    }

    /// Files coding agents write into every worktree they open; never the user's work.
    static let agentNoise: Set<String> = [".claude/settings.local.json", ".claude/launch.json", ".DS_Store", ".claude/.DS_Store"]

    /// Untracked entries (`git status`, folders end in "/") split into the user's and agent noise.
    /// A folder counts as noise only when every file in it is (at most 20 files are looked at).
    static func splitAgentNoise(_ untracked: [String], in wt: String) -> (real: [String], noise: [String]) {
        var real: [String] = [], noise: [String] = []
        for u in untracked {
            if agentNoise.contains(u) { noise.append(u); continue }
            guard u.hasSuffix("/"), FS.isDirectory(wt + "/" + u),
                  let e = FileManager.default.enumerator(atPath: wt + "/" + u) else { real.append(u); continue }
            var files: [String] = [], ok = true
            while let f = e.nextObject() as? String {
                let rel = u + f
                if FS.kind(wt + "/" + rel) == .directory { continue }
                if !agentNoise.contains(rel) || files.count >= 20 { ok = false; break }
                files.append(rel)
            }
            if ok { noise += files } else { real.append(u) }
        }
        return (real, noise)
    }

    /// Tracked files git was told not to look at (`git update-index --skip-worktree` or `--assume-unchanged`,
    /// used for local settings). `status` never shows their edits and `git worktree remove` deletes them, so
    /// they count as changed. One that is not on disk (sparse checkout) has nothing to lose.
    func hiddenFiles(in wt: String) -> [String] {
        let r = git(["ls-files", "-v", "-z"], wt)
        guard r.code == 0 else { return ["."] }   // nobody knows: keep it
        return Self.parseHidden(r.out).filter { FS.exists(wt + "/" + $0) }
    }

    /// `git ls-files -v -z`: "<tag> <path>"; S = skip-worktree, lowercase = assume-unchanged.
    static func parseHidden(_ out: String) -> [String] {
        out.split(separator: "\0").compactMap { e in
            guard let tag = e.first, tag == "S" || tag.isLowercase else { return nil }
            return String(e.dropFirst(2))
        }
    }

    /// `git status --porcelain=v1 -z`: (changed vs HEAD, untracked). Renames carry their old path as
    /// an extra entry, which is skipped.
    static func parseStatus(_ out: String) -> (changed: [String], untracked: [String]) {
        var changed: [String] = [], untracked: [String] = []
        var it = out.split(separator: "\0", omittingEmptySubsequences: true).makeIterator()
        while let e = it.next() {
            // The runner trims the output, so the first entry may have lost the leading space of
            // its code (" M a" → "M a").
            let chars = Array(e)
            guard chars.count > 2 else { continue }
            let codeLen = chars[2] == " " ? 2 : (chars[1] == " " ? 1 : 2)
            let code = String(chars.prefix(codeLen)), path = String(chars.dropFirst(codeLen + 1))
            guard !path.isEmpty else { continue }
            if code == "??" { untracked.append(path); continue }
            if code == "!!" { continue }
            changed.append(path)
            if code.contains("R") || code.contains("C") { _ = it.next() }
        }
        return (changed, untracked)
    }

    typealias Presence = FS.Presence
    static func presence(_ path: String) -> Presence { FS.presence(path) }

    static func mtime(_ path: String) -> TimeInterval? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path),
              let d = a[.modificationDate] as? Date else { return nil }
        return d.timeIntervalSince1970
    }

    func inspect(repo: String, raw: RawWT, main: String, now: TimeInterval, facts: RepoFacts? = nil,
                 nested: String? = nil) -> WorktreeInfo {
        switch Self.presence(raw.path) {
        case .present where !raw.prunable:
            break
        case .unknown:
            return WorktreeInfo(repo: repo, path: raw.path, branch: raw.branch, idle: 0, changed: 0, untracked: 0,
                                unpushed: 0, merged: false, locked: raw.locked, isMissing: false, isOffline: true)
        case .present:
            let last = FS.newestMtimeInTree(raw.path)?.timeIntervalSince1970 ?? 0   // git cannot say what changed
            let inside = nested ?? Self.checkoutInside(raw.path)
            return WorktreeInfo(repo: repo, path: raw.path, branch: raw.branch, idle: last > 0 ? Int((now - last) / 86400) : 9999,
                                changed: 0, untracked: 0, unpushed: 0, merged: true, locked: raw.locked, isMissing: false,
                                isLeftover: true, lastActivity: last, nested: inside,
                                inner: inside == nil ? innerCheckout(in: raw.path) : .none)
        case .gone:
            return WorktreeInfo(repo: repo, path: raw.path, branch: raw.branch, idle: 0, changed: 0, untracked: 0,
                                unpushed: 0, merged: true, locked: raw.locked, isMissing: true)
        }
        let wt = raw.path
        var last: TimeInterval = 0
        // last commit
        if let ct = facts?.commitTimes[raw.head] ?? TimeInterval(git(["log", "-1", "--format=%ct"], wt).out) {
            last = max(last, ct)
        }
        // last checkout/commit/reset recorded in this worktree's reflog
        let gd = Self.gitDir(ofWorktree: wt) ?? git(["rev-parse", "--absolute-git-dir"], wt).out
        if !gd.isEmpty, let log = try? String(contentsOfFile: gd + "/logs/HEAD", encoding: .utf8),
           let lastLine = log.split(separator: "\n").last, let r = lastLine.range(of: "> ") {
            if let tok = lastLine[r.upperBound...].split(separator: " ").first, let t = TimeInterval(tok) { last = max(last, t) }
        }
        // newest edit among changed / untracked files
        // One walk of the worktree instead of two (`diff --name-only HEAD` + `ls-files --others`).
        let status = git(["status", "--porcelain=v1", "-z", "--untracked-files=normal"], wt)
        // No answer (it ran out of time) is not "nothing changed": keep it.
        let (statusChanged, allUntracked) = status.code == 0 ? Self.parseStatus(status.out) : (["."], [])
        let (untrackedFiles, agentFiles) = Self.splitAgentNoise(allUntracked, in: wt)
        // Only when nothing else keeps it.
        let changedFiles = statusChanged.isEmpty && untrackedFiles.isEmpty && !raw.locked ? hiddenFiles(in: wt) : statusChanged
        // Agent settings are rewritten whenever the agent opens the folder: not activity.
        for f in (changedFiles + untrackedFiles).prefix(500) {
            if let m = Self.mtime(wt + "/" + f) { last = max(last, m) }
        }
        var merged = git(["merge-base", "--is-ancestor", "HEAD", main], wt).code == 0
        // Merged into a remote-tracking ref: every commit of HEAD is on a remote, so nothing is unpushed.
        var unpushed = 0, isPushed = true
        if !(merged && facts?.mainIsRemote == true) {
            let r = git(["rev-list", "--count", "HEAD", "--not", "--remotes"], wt)
            unpushed = r.code == 0 ? Int(r.out) ?? 1 : 1   // a failed count is not "nothing unpushed"
            isPushed = unpushed == 0
        }
        let inside = nested ?? Self.checkoutInside(wt)
        // Only when nothing else keeps it: this takes several more commands. A detached HEAD must be on a
        // remote, since no branch keeps its commits once the worktree is gone.
        var squashMerged = false
        if !merged, changedFiles.isEmpty, untrackedFiles.isEmpty, !raw.locked, inside == nil,
           isPushed || !(raw.branch.isEmpty || raw.branch.hasPrefix("(")),
           facts?.mainIsRemote ?? isRemoteRef(main, repo: repo), isSquashMerged(wt, into: main) {
            squashMerged = true
            merged = true
            unpushed = 0   // their content is on the remote's main, and the branch keeps the commits
        }
        // Last, and only for one whose work is done: it reads every folder of the worktree.
        var inner = InnerCheckout.none
        if merged, changedFiles.isEmpty, untrackedFiles.isEmpty, unpushed == 0, !raw.locked, inside == nil {
            inner = innerCheckout(in: wt)
        }
        let local = merged && changedFiles.isEmpty && untrackedFiles.isEmpty && unpushed == 0 && !raw.locked && inside == nil && inner == .none
            ? localFiles(in: wt, repo: repo) : WorktreeLocalFiles()
        let idle = last > 0 ? Int((now - last) / 86400) : 9999
        return WorktreeInfo(repo: repo, path: wt, branch: raw.branch, idle: idle, changed: changedFiles.count,
                            untracked: untrackedFiles.count, unpushed: unpushed, merged: merged,
                            locked: raw.locked, isMissing: false, lastActivity: last, agentFiles: agentFiles, nested: inside,
                            inner: inner, localFiles: local, squashMerged: squashMerged)
    }

    /// A checkout where agents make theirs (`.claude/worktrees/<name>`), also one this repo does not list
    /// there: it belongs to another repo, or the outer worktree was moved and git still has its old path.
    /// A quick look that names it on a worktree kept for other reasons too; `innerCheckout` is the full search.
    static func checkoutInside(_ wt: String) -> String? {
        let folder = wt + "/.claude/worktrees"
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted()
            .first { FS.exists(folder + "/" + $0 + "/.git") }
    }

    /// For each worktree, one that lies inside its folder and may still exist, by name.
    static func nestedNames(_ raws: [RawWT]) -> [String?] {
        // The disk ignores case; a name that only differs by it must not hide a worktree.
        let paths = raws.map { FS.resolvedOrSelf($0.path).lowercased() }
        return paths.map { outer in
            raws.indices.first { paths[$0].hasPrefix(outer + "/") && presence(raws[$0].path) != .gone }
                .map { (raws[$0].path as NSString).lastPathComponent }
        }
    }

    /// Re-inspects one worktree (used by the Executor right before acting). nil if git no longer lists it.
    func inspectOne(repo: String, path: String, now: TimeInterval = Date().timeIntervalSince1970) -> WorktreeInfo? {
        let target = FS.resolvedOrSelf(path)
        let raws = listWorktrees(repo: repo)
        guard let n = raws.firstIndex(where: { $0.path == path || FS.resolvedOrSelf($0.path) == target }) else { return nil }
        return inspect(repo: repo, raw: raws[n], main: mainRef(repo: repo), now: now, nested: Self.nestedNames(raws)[n])
    }

    /// `only`: resolved paths of the worktrees to look at; nil = all.
    func scan(repos: [String], only: Set<String>? = nil) -> [WorktreeInfo] {
        let now = Date().timeIntervalSince1970
        let perRepo = Parallel.map(repos) { repo -> [(repo: String, raw: RawWT, main: String, facts: RepoFacts, nested: String?)] in
            let raws = listWorktrees(repo: repo)
            guard !raws.isEmpty else { return [] }
            let main = mainRef(repo: repo)
            let facts = repoFacts(repo: repo, main: main, heads: raws.map(\.head))
            return zip(raws, Self.nestedNames(raws)).filter { raw, _ in only?.contains(FS.resolvedOrSelf(raw.path)) ?? true }
                .map { (repo, $0, main, facts, $1) }
        }
        let jobs = perRepo.flatMap { $0 }
        return Parallel.map(jobs) { j in inspect(repo: j.repo, raw: j.raw, main: j.main, now: now, facts: j.facts, nested: j.nested) }
    }

    func repoFacts(repo: String, main: String, heads: [String]) -> RepoFacts {
        var f = RepoFacts()
        // An unborn branch lists HEAD as all zeros; --ignore-missing keeps one bad sha from failing them all.
        let shas = Array(Set(heads.filter { $0.count == 40 && $0.allSatisfy(\.isHexDigit) && $0.contains { $0 != "0" } })).sorted()
        if !shas.isEmpty {
            let r = git(["log", "--no-walk=unsorted", "--ignore-missing", "--format=%H %ct"] + shas, repo)
            if r.code == 0 {
                for line in r.out.split(separator: "\n") {
                    let parts = line.split(separator: " ")
                    if parts.count == 2, let t = TimeInterval(parts[1]) { f.commitTimes[String(parts[0])] = t }
                }
            }
        }
        f.mainIsRemote = isRemoteRef(main, repo: repo)
        return f
    }

    private func isRemoteRef(_ ref: String, repo: String) -> Bool {
        git(["rev-parse", "--symbolic-full-name", ref], repo).out.hasPrefix("refs/remotes/")
    }

    /// A linked worktree's git dir from its `.git` file ("gitdir: …"), without running git.
    static func gitDir(ofWorktree wt: String) -> String? {
        guard let s = try? String(contentsOfFile: wt + "/.git", encoding: .utf8),
              let line = s.split(separator: "\n").first, line.hasPrefix("gitdir: ") else { return nil }
        let p = String(line.dropFirst(8)).trimmingCharacters(in: .whitespaces)
        let full = p.hasPrefix("/") ? p : (wt as NSString).appendingPathComponent(p)
        return FS.isDirectory(full) ? (full as NSString).standardizingPath : nil
    }

    /// 1.0 entry point: every worktree of every repo under `root`.
    func scan(root: String) -> [WorktreeInfo] { scan(repos: RepoIndex.findRepos(root: root)) }
}
