import Foundation

/// Which installed Playwright packages still need a downloaded browser (SPEC §5.3).
///
/// `playwright install` leaves one file per package in `ms-playwright/.links`; its content is the path of the
/// `playwright-core` folder, whose `browsers.json` names the browser revisions that version starts. Playwright
/// itself decides from these files which browsers it may remove.
struct PlaywrightLinks {
    struct User { var package: String; var browsers: [String: Set<Int>] }

    var users: [User] = []
    /// A package is there, or may be (its drive is not mounted), but what it needs could not be read.
    var unreadable = false

    init(cache: String) {
        let dir = cache + "/.links"
        guard FS.presence(dir) != .gone else { return }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { unreadable = true; return }
        for name in names.sorted() where !name.hasPrefix(".") {
            guard let data = FileManager.default.contents(atPath: dir + "/" + name) else { unreadable = true; continue }
            let package = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard package.hasPrefix("/") else { continue }
            let list = package + "/browsers.json"
            switch FS.presence(list) {
            case .gone: continue
            case .unknown: unreadable = true
            case .present:
                guard let browsers = Self.browsers(ScanUtil.json(list)) else { unreadable = true; continue }
                users.append(User(package: package, browsers: browsers))
            }
        }
    }

    /// Folder prefix → revisions, from a `browsers.json`. nil when it is not one.
    static func browsers(_ json: Any?) -> [String: Set<Int>]? {
        guard let list = (json as? [String: Any])?["browsers"] as? [[String: Any]] else { return nil }
        var out: [String: Set<Int>] = [:]
        for b in list {
            guard let name = b["name"] as? String, let text = b["revision"] as? String, let rev = Int(text) else { continue }
            let prefix = name.replacingOccurrences(of: "-", with: "_")
            out[prefix, default: []].insert(rev)
            // The headless shell is downloaded with Chromium, and not always listed.
            if prefix == "chromium" { out["chromium_headless_shell", default: []].insert(rev) }
        }
        return out
    }

    func user(of browser: String, _ revision: Int) -> User? {
        users.first { $0.browsers[browser]?.contains(revision) == true }
    }

    /// Playwright for Python brings its own copy (`…/lib/python3.12/site-packages/playwright/driver/package`),
    /// and `npx` would download the browsers of another version.
    static func isPython(_ package: String) -> Bool { package.contains("/site-packages/") }

    /// What to call a package's owner: the npx packages it came with, else the folder that holds `node_modules`
    /// or the Python environment.
    static func ownerName(_ package: String) -> String {
        if isPython(package) {
            let env = package.components(separatedBy: "/lib/python")[0] as NSString
            let isPlainName = env.lastPathComponent.hasPrefix(".") || ["venv", "env"].contains(env.lastPathComponent)
            return isPlainName ? (env.deletingLastPathComponent as NSString).lastPathComponent : env.lastPathComponent
        }
        let parts = package.components(separatedBy: "/node_modules/")
        guard parts.count > 1 else { return (package as NSString).lastPathComponent }
        let folder = parts[0]
        let name = (folder as NSString).lastPathComponent
        return folder.contains("/_npx/") ? "npx " + CacheScanner.npxName(folder, hash: name) : name
    }
}
