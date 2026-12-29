import XCTest

/// Your files: Installers and Screenshots (SPEC §5.7, §5.8, §4.8, §9). Everything runs in a fake HOME under
/// the temp folder with fake Spotlight metadata; file operations are recorded, never performed.
final class FakeMetadata: FileMetadataProviding {
    var screenCapture: [String: Bool] = [:]
    var lastUsed: [String: Date] = [:]
    var created: [String: Date] = [:]
    var added: [String: Date] = [:]
    var tags: [String: [String]] = [:]
    var dataless: Set<String> = []
    var cloudItems: Set<String> = []

    func isScreenCapture(_ path: String) -> Bool? { screenCapture[path] }
    func lastUsedDate(_ path: String) -> Date? { lastUsed[path] }
    func creationDate(_ path: String) -> Date? { created[path] }
    func addedDate(_ path: String) -> Date? { added[path] }
    func finderTags(_ path: String) -> [String] { tags[path] ?? [] }
    func isDataless(_ path: String) -> Bool { dataless.contains(path) }
    func isCloudItem(_ path: String) -> Bool { cloudItems.contains(path) }
}

final class FakeImages: DiskImageInspecting {
    var mounted: Set<String> = []
    var contents: [String: DiskImageContent] = [:]
    private(set) var inspected: [String] = []
    func mountedImages() -> Set<String> { mounted }
    func inspect(_ path: String) -> DiskImageContent { inspected.append(path); return contents[path] ?? .unreadable }
}

final class UserFilesTests: XCTestCase {
    private var env: TestEnv!
    private var meta: FakeMetadata!
    private var images: FakeImages!
    private let now = Date()
    private let production = AppEnvironment(bundleID: AppEnvironment.productionBundleID, info: [:], environment: [:])

    override func setUpWithError() throws {
        env = try TestEnv()
        meta = FakeMetadata()
        images = FakeImages()
        L10n.override = .en   // reasons are compared in English
    }

    override func tearDown() {
        L10n.override = nil
        env.cleanup()
    }

    private var downloads: String { env.home + "/Downloads" }
    private var desktop: String { env.home + "/Desktop" }
    private var apps: String { env.base + "/Applications" }

    private func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    /// A `defaults` runner: no custom screenshot location unless given.
    private func runner(location: String? = nil) -> RecordingRunner {
        let r = RecordingRunner()
        r.fake = { args in
            if args.first == "read" { return location.map { ShellResult(out: $0, err: "", code: 0) } ?? ShellResult(out: "", err: "does not exist", code: 1) }
            return ShellResult(out: "", err: "", code: 0)
        }
        return r
    }

    private func ctx(_ files: UserFileOptions = UserFileOptions(), location: String? = nil) -> ScanContext {
        let r = runner(location: location)
        return ScanContext(home: env.home, projectFolders: [], now: now, runner: r, runningApps: FakeRunningApps(),
                           repoIndex: RepoIndex.build(projectFolders: [], runner: r), files: files)
    }

    private var installerScanner: InstallerScanner {
        InstallerScanner(metadata: meta, images: images, appFolders: [apps])
    }

    private var screenshotScanner: ScreenshotScanner { ScreenshotScanner(metadata: meta) }

    @discardableResult
    private func installApp(_ name: String, id: String, version: String, in folder: String? = nil) throws -> String {
        let path = (folder ?? apps) + "/\(name).app"
        let plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version, "CFBundleName": name]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try env.mkdir(path + "/Contents")
        try data.write(to: URL(fileURLWithPath: path + "/Contents/Info.plist"))
        return path
    }

    /// A downloaded installer, added `days` ago and never opened.
    @discardableResult
    private func download(_ name: String, days: Double = 30) throws -> String {
        let p = try env.write(downloads + "/" + name, String(repeating: "d", count: 2048))
        meta.added[p] = ago(days)
        return p
    }

    private func byTitle(_ items: [CleanItem]) -> [String: CleanItem] {
        Dictionary(uniqueKeysWithValues: items.map { ($0.title, $0) })
    }

    // MARK: §5.7 Installers

    func testInstallerTiers() throws {
        try installApp("Figma", id: "com.figma.Desktop", version: "124.3")
        try installApp("Docker", id: "com.docker.docker", version: "4.36.0")
        let figma = try download("Figma-124.1.dmg")
        images.contents[figma] = .app(name: "Figma", bundleID: "com.figma.Desktop", version: "124.1")
        let same = try download("Figma-124.3.dmg")
        images.contents[same] = .app(name: "Figma", bundleID: "com.figma.Desktop", version: "124.3")
        let docker = try download("Docker.dmg")
        images.contents[docker] = .app(name: "Docker", bundleID: "com.docker.docker", version: "4.38.0")
        let postman = try download("Postman.dmg")
        images.contents[postman] = .app(name: "Postman", bundleID: "com.postmanlabs.mac", version: "11.2")
        let recent = try download("Figma-old.dmg")
        images.contents[recent] = .app(name: "Figma", bundleID: "com.figma.Desktop", version: "120.0")
        meta.lastUsed[recent] = ago(2)
        let sla = try download("Licensed.dmg"); images.contents[sla] = .licenseAgreement
        let enc = try download("Secret.dmg"); images.contents[enc] = .encrypted
        try download("Broken.dmg")
        let empty = try download("Docs.dmg"); images.contents[empty] = .noApp
        try download("zoom.pkg")
        try download("Suite.mpkg")
        try download("notes.zip")

        let items = installerScanner.items(ctx())
        let t = byTitle(items)
        XCTAssertNil(t["notes.zip"], "only .dmg, .pkg, .mpkg")
        XCTAssertEqual(t["Figma-124.1.dmg"]?.safety, .safe)
        XCTAssertEqual(t["Figma-124.1.dmg"]?.reason, "Figma 124.3 installed (DMG has 124.1)")
        XCTAssertEqual(t["Figma-124.3.dmg"]?.safety, .safe, "same version counts as installed")
        XCTAssertEqual(t["Docker.dmg"]?.safety, .review, "installed version is older")
        XCTAssertEqual(t["Postman.dmg"]?.safety, .review, "not installed")
        XCTAssertEqual(t["Figma-old.dmg"]?.safety, .review, "opened 2 days ago")
        for name in ["Licensed.dmg", "Secret.dmg", "Broken.dmg", "Docs.dmg", "zoom.pkg", "Suite.mpkg"] {
            XCTAssertEqual(t[name]?.safety, .review, name)
        }
        XCTAssertTrue(images.inspected.allSatisfy { $0.hasSuffix(".dmg") }, "packages are never attached")
        for i in items {
            XCTAssertEqual(i.action, i.safety == .keep ? nil : .trash([i.path]), "trash only")
            XCTAssertEqual(i.category, .installers)
        }
        XCTAssertEqual(t["Figma-124.1.dmg"]?.file?.installedPath, apps + "/Figma.app")
    }

    func testInstallersKeptWhenMountedTaggedFreshOrDownloading() throws {
        try installApp("Figma", id: "com.figma.Desktop", version: "124.3")
        func dmg(_ name: String, days: Double = 30) throws -> String {
            let p = try download(name, days: days)
            images.contents[p] = .app(name: "Figma", bundleID: "com.figma.Desktop", version: "124.1")
            return p
        }
        let mounted = try dmg("Mounted.dmg")
        images.mounted = [FS.resolvedOrSelf(mounted)]
        let tagged = try dmg("Tagged.dmg")
        meta.tags[tagged] = ["Red"]
        try dmg("Fresh.dmg", days: 0.5)
        try dmg("Partial.dmg")
        try env.write(downloads + "/Partial.dmg.crdownload")
        try dmg("Safari.dmg")
        try env.mkdir(downloads + "/Safari (1).dmg.download")

        let t = byTitle(installerScanner.items(ctx()))
        for name in ["Mounted.dmg", "Tagged.dmg", "Fresh.dmg", "Partial.dmg", "Safari.dmg"] {
            XCTAssertEqual(t[name]?.safety, .keep, name)
            XCTAssertEqual(t[name]?.isSelectable, false, name)
        }
    }

    func testInstallersReadTopLevelRegularFilesOnly() throws {
        try installApp("Figma", id: "com.figma.Desktop", version: "124.3")
        let nested = try env.write(downloads + "/old/Figma.dmg")
        images.contents[nested] = .app(name: "Figma", bundleID: "com.figma.Desktop", version: "1")
        let target = try env.write(env.outside + "/Real.dmg")
        try FileManager.default.createSymbolicLink(atPath: downloads + "/Link.dmg", withDestinationPath: target)
        try env.mkdir(downloads + "/Folder.dmg")
        let cloud = try download("Cloud.dmg")
        meta.dataless = [cloud]
        let pkg = try download("tool.pkg")

        XCTAssertEqual(installerScanner.items(ctx()).map(\.path), [pkg], "no recursion, no symlink, no folder, no dataless file")
        var o = UserFileOptions(); o.includePackages = false
        XCTAssertTrue(installerScanner.items(ctx(o)).isEmpty, ".pkg hidden by the setting")
    }

    func testInstalledAppsAndVersionOrder() throws {
        try installApp("Old", id: "x.app", version: "1.9")
        try installApp("New", id: "x.app", version: "1.10", in: apps + "/Utilities")
        XCTAssertEqual(InstalledApps(folders: [apps]).app("x.app")?.version, "1.10", "one folder down, newest copy wins")
        XCTAssertEqual(InstalledApps.compare("124.10", "124.9"), .orderedDescending)
        XCTAssertEqual(InstalledApps.compare("4.36", "4.36.0"), .orderedSame)
        XCTAssertEqual(InstalledApps.compare("4.36.0", "4.38.0"), .orderedAscending)
    }

    /// A real disk image built with `hdiutil create`, attached read-only, read and detached.
    func testHdiutilInspectorReadsARealDiskImageAndDetaches() throws {
        let src = try env.mkdir(env.base + "/dmgsrc")
        let appPath = try installApp("Foo", id: "com.example.foo", version: "2.5", in: src)
        XCTAssertTrue(FS.isDirectory(appPath))
        let dmg = env.base + "/Foo.dmg"
        let create = ProcessRunner().run("/usr/bin/hdiutil", ["create", "-quiet", "-srcfolder", src, "-volname", "Foo",
                                                              "-format", "UDZO", dmg], environment: [:])
        try XCTSkipIf(create.code != 0, "hdiutil create unavailable: \(create.err)")
        let emptySrc = try env.mkdir(env.base + "/emptysrc")
        try env.write(emptySrc + "/README.txt")
        let emptyDmg = env.base + "/Docs.dmg"
        _ = ProcessRunner().run("/usr/bin/hdiutil", ["create", "-quiet", "-srcfolder", emptySrc, "-volname", "Docs",
                                                     "-format", "UDZO", emptyDmg], environment: [:])

        let cacheURL = URL(fileURLWithPath: env.base + "/data/installer-cache.json")
        let mountRoot = try env.mkdir(env.base + "/mnt")
        let inspector = HdiutilInspector(runner: TimedProcessRunner(timeout: 60), cache: DiskImageCache(url: cacheURL), mountRoot: mountRoot)
        XCTAssertEqual(inspector.inspect(dmg), .app(name: "Foo", bundleID: "com.example.foo", version: "2.5"))
        XCTAssertEqual(inspector.inspect(emptyDmg), .noApp)
        XCTAssertFalse(inspector.mountedImages().contains(FS.resolvedOrSelf(dmg)), "detached right after reading")
        XCTAssertEqual(ScanUtil.list(mountRoot).filter { FS.isDirectory(mountRoot + "/" + $0) && !ScanUtil.list(mountRoot + "/" + $0).isEmpty }, [],
                       "nothing left mounted under the mount root")

        // Cached by path + size + mtime: no hdiutil call the second time.
        let rec = RecordingRunner()
        rec.fake = { _ in ShellResult(out: "", err: "should not run", code: 1) }
        let cached = HdiutilInspector(runner: rec, cache: DiskImageCache(url: cacheURL), mountRoot: mountRoot)
        XCTAssertEqual(cached.inspect(dmg), .app(name: "Foo", bundleID: "com.example.foo", version: "2.5"))
        XCTAssertTrue(rec.calls.isEmpty)
        // Attach flags: read-only, hidden, no auto-open, no verify.
        let recording = RecordingRunner()
        _ = HdiutilInspector(runner: recording, cache: nil, mountRoot: mountRoot).inspect(emptyDmg)
        let attach = try XCTUnwrap(recording.calls.first { $0.args.first == "attach" }).args
        for flag in ["-readonly", "-nobrowse", "-noautoopen", "-noverify"] { XCTAssertTrue(attach.contains(flag), flag) }
    }

    /// An `attach` stopped at its time limit may still attach the image, even after it returned.
    func testAnImageAttachedAfterTheTimeLimitIsDetached() throws {
        let dmg = try env.write(env.base + "/Slow.dmg", "x")
        let mine = try env.mkdir(env.base + "/Volumes/Slow")   // the same image, opened by the user
        let mountRoot = try env.mkdir(env.base + "/mnt")
        func info(_ mounts: [String]) -> ShellResult {
            let images: [[String: Any]] = mounts.isEmpty ? [] : [["image-path": dmg, "system-entities": mounts.map { ["mount-point": $0] }]]
            let d = try! PropertyListSerialization.data(fromPropertyList: ["images": images], format: .xml, options: 0)
            return ShellResult(out: String(decoding: d, as: UTF8.self), err: "", code: 0)
        }
        let runner = RecordingRunner()
        var mounted: String?, looks = 0, detached: [String] = []
        runner.fake = { args in
            switch args.first {
            case "attach":
                let folder = args[args.firstIndex(of: "-mountrandom")! + 1]
                mounted = folder + "/dmg.abc"
                return ShellResult(out: "", err: "timed out after 30 s", code: -2)
            case "info":
                looks += 1
                return info(looks < 3 ? [] : [mine] + (mounted.map { [$0] } ?? []))
            case "detach":
                detached.append(args[1])
                mounted = nil
                return ShellResult(out: "", err: "", code: 0)
            default: return ShellResult(out: "", err: "", code: 1)
            }
        }
        let inspector = HdiutilInspector(runner: runner, cache: nil, mountRoot: mountRoot)
        inspector.settle = 0
        XCTAssertEqual(inspector.inspect(dmg), .unreadable)
        XCTAssertEqual(detached.count, 1)
        XCTAssertTrue(detached.first?.hasSuffix("/dmg.abc") ?? false, "never the user's own mount")
        XCTAssertEqual(ScanUtil.list(mountRoot), [], "its folder is gone")
    }

    /// Opened by the user after the scan began: `attach` succeeds and returns their mount, which stays.
    func testAnImageTheUserHasOpenIsReadButNotDetached() throws {
        let dmg = try env.write(env.base + "/Open.dmg", "x")
        let volume = try env.mkdir(env.base + "/Volumes/Open")
        try installApp("Foo", id: "com.example.foo", version: "1.0", in: volume)
        let mountRoot = try env.mkdir(env.base + "/mnt")
        let plist = try PropertyListSerialization.data(fromPropertyList: ["system-entities": [["mount-point": volume]]], format: .xml, options: 0)
        let runner = RecordingRunner()
        runner.fake = { args in
            args.first == "attach" ? ShellResult(out: String(decoding: plist, as: UTF8.self), err: "", code: 0) : ShellResult(out: "", err: "", code: 1)
        }
        let found = HdiutilInspector(runner: runner, cache: nil, mountRoot: mountRoot).inspect(dmg)
        XCTAssertEqual(found, .app(name: "Foo", bundleID: "com.example.foo", version: "1.0"))
        XCTAssertFalse(runner.calls.contains { $0.args.first == "detach" })
        XCTAssertEqual(ScanUtil.list(mountRoot), [])
    }

    /// Still nothing when the looks are over: its folder stays, so that a later scan finds a late mount.
    func testTheFolderStaysWhileTheImageMayStillCome() throws {
        let dmg = try env.write(env.base + "/Late.dmg", "x")
        let mountRoot = try env.mkdir(env.base + "/mnt")
        let runner = RecordingRunner()
        runner.fake = { ShellResult(out: "", err: "", code: $0.first == "attach" ? -2 : 1) }
        let inspector = HdiutilInspector(runner: runner, cache: nil, mountRoot: mountRoot)
        inspector.settle = 0
        XCTAssertEqual(inspector.inspect(dmg), .unreadable)
        XCTAssertEqual(ScanUtil.list(mountRoot).count, 1)
    }

    /// A mount left by a run that quit halfway goes at the next scan; one being read right now stays.
    func testAnOldMountOfOursIsDetached() throws {
        let mountRoot = try env.mkdir(env.base + "/mnt")
        let old = try env.mkdir(mountRoot + "/" + HdiutilInspector.mountFolderPrefix + "old/dmg.a")
        let new = try env.mkdir(mountRoot + "/" + HdiutilInspector.mountFolderPrefix + "new/dmg.b")
        let other = try env.mkdir(mountRoot + "/else/dmg.c")
        for p in [old, other] {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)],
                                                  ofItemAtPath: (p as NSString).deletingLastPathComponent)
        }
        let images = [old, new, other].map { ["image-path": "/x" + $0, "system-entities": [["mount-point": $0]]] as [String: Any] }
        let xml = String(decoding: try PropertyListSerialization.data(fromPropertyList: ["images": images], format: .xml, options: 0), as: UTF8.self)
        let runner = RecordingRunner()
        runner.fake = { $0.first == "info" ? ShellResult(out: xml, err: "", code: 0) : ShellResult(out: "", err: "", code: 0) }
        _ = HdiutilInspector(runner: runner, cache: nil, mountRoot: mountRoot).mountedImages()
        XCTAssertEqual(runner.calls.filter { $0.args.first == "detach" }.map { $0.args[1] }, [FS.resolvedOrSelf(old)])
    }

    // MARK: §5.8 Screenshots

    @discardableResult
    private func shot(_ name: String, in folder: String? = nil, takenDaysAgo: Double, opened: Double? = nil) throws -> String {
        let p = try env.write((folder ?? desktop) + "/" + name, "png")
        meta.created[p] = ago(takenDaysAgo)
        if let opened { meta.lastUsed[p] = ago(opened) }
        return p
    }

    func testDefaultNamePatterns() {
        for n in ["Screenshot 2026-11-03 at 10.22.31.png", "Screen Shot 2020-01-02 at 1.02.03 PM.png",
                  "Ảnh màn hình 2026-11-03 lúc 10.22.31.png", "Ảnh chụp màn hình 2026-11-03 lúc 10.22.31.png",
                  "Screen Recording 2026-11-01 at 09.41.07.mov", "Bản ghi màn hình 2026-11-01 lúc 09.41.07.mov",
                  "Ảnh màn hình 2026-11-03 lúc 10.22.31.png".decomposedStringWithCanonicalMapping] {
            XCTAssertTrue(ScreenshotScanner.hasDefaultName(n), n)
        }
        for n in ["Screenshot of login.png", "invoice.png", "Screenshot.png", "My Screenshot 2026-11-03.png"] {
            XCTAssertFalse(ScreenshotScanner.hasDefaultName(n), n)
        }
    }

    func testScreenshotTiers() throws {
        try shot("Screenshot 2026-12-10 at 09.00.00.png", takenDaysAgo: 5)
        try shot("Screenshot 2026-11-03 at 10.22.31.png", takenDaysAgo: 45)
        try shot("Screenshot 2026-11-02 at 10.22.31.png", takenDaysAgo: 46, opened: 30)
        try shot("Screenshot 2026-11-01 at 10.22.31.png", takenDaysAgo: 47, opened: 2)
        let opening = try shot("Ảnh màn hình 2026-10-01 lúc 10.00.00.png", takenDaysAgo: 78)
        meta.lastUsed[opening] = ago(78).addingTimeInterval(30)   // the preview right after taking it
        let renamed = try shot("login page bug.png", takenDaysAgo: 40)
        meta.screenCapture[renamed] = true
        let tagged = try shot("Screenshot 2026-10-02 at 10.00.00.png", takenDaysAgo: 77)
        meta.tags[tagged] = ["Work"]
        try shot("holiday.png", takenDaysAgo: 100)
        try shot("Screen Recording 2026-10-03 at 10.00.00.mov", takenDaysAgo: 76)
        try shot("Screenshot 2026-10-04 at 10.00.00.pdf", takenDaysAgo: 76)

        let t = byTitle(screenshotScanner.items(ctx()))
        XCTAssertNil(t["Screenshot 2026-12-10 at 09.00.00.png"], "newer than 14 days: not listed")
        XCTAssertEqual(t["Screenshot 2026-11-03 at 10.22.31.png"]?.safety, .safe)
        XCTAssertEqual(t["Screenshot 2026-11-02 at 10.22.31.png"]?.safety, .review)
        XCTAssertEqual(t["Screenshot 2026-11-01 at 10.22.31.png"]?.safety, .keep)
        XCTAssertEqual(t["Ảnh màn hình 2026-10-01 lúc 10.00.00.png"]?.safety, .safe, "opened only when it was taken")
        XCTAssertEqual(t["login page bug.png"]?.safety, .keep, "renamed")
        XCTAssertEqual(t["Screenshot 2026-10-02 at 10.00.00.png"]?.safety, .keep, "Finder tag")
        XCTAssertNil(t["holiday.png"], "not a screenshot")
        XCTAssertNil(t["Screenshot 2026-10-04 at 10.00.00.pdf"])
        XCTAssertEqual(t["Screen Recording 2026-10-03 at 10.00.00.mov"]?.file?.kind, .recording)
        XCTAssertEqual(t["Screen Recording 2026-10-03 at 10.00.00.mov"]?.safety, .safe)

        var o = UserFileOptions(); o.includeRecordings = false; o.screenshotMinAgeDays = 50
        let t2 = byTitle(screenshotScanner.items(ctx(o)))
        XCTAssertNil(t2["Screen Recording 2026-10-03 at 10.00.00.mov"], "recordings excluded by the setting")
        XCTAssertNil(t2["Screenshot 2026-11-03 at 10.22.31.png"], "N days follows the setting")
        XCTAssertNotNil(t2["Ảnh màn hình 2026-10-01 lúc 10.00.00.png"])
    }

    func testScreenshotLocationAndICloudDesktop() throws {
        let custom = try env.mkdir(env.outside + "/Screenshots")
        try shot("Screenshot 2026-10-01 at 10.00.00.png", in: custom, takenDaysAgo: 70)
        let onDesktop = try shot("Screenshot 2026-10-02 at 10.00.00.png", takenDaysAgo: 70)
        try env.write(custom + "/sub/Screenshot 2026-10-03 at 10.00.00.png")
        meta.cloudItems = [desktop]

        let items = screenshotScanner.items(ctx(location: custom))
        XCTAssertEqual(Set(items.map(\.path)), [custom + "/Screenshot 2026-10-01 at 10.00.00.png", onDesktop],
                       "the saved location and always the Desktop; no subfolders")
        let d = try XCTUnwrap(items.first { $0.path == onDesktop })
        XCTAssertEqual(d.safety, .review, "iCloud Desktop: never safe")
        XCTAssertTrue(d.file?.cloudSynced == true)
        XCTAssertTrue(d.reason.contains("iCloud"))
        XCTAssertEqual(items.first { $0.path != onDesktop }?.safety, .safe)

        XCTAssertEqual(UserFileFolders.screenshots(home: env.home, runner: runner(location: "~/Desktop/")), [desktop],
                       "the Desktop is listed once")
        XCTAssertEqual(UserFileFolders.screenshotLocation(home: env.home, runner: runner(location: "~/Pictures/Shots")),
                       env.home + "/Pictures/Shots")
    }

    private var cloudDocs: String { env.home + "/Library/Mobile Documents/com~apple~CloudDocs" }

    func testDesktopFolderInICloudDriveIsNotASyncedDesktop() throws {
        // Desktop & Documents is off, but iCloud Drive holds a folder named Desktop.
        try env.write(cloudDocs + "/Desktop/note.txt")
        let path = try shot("Screenshot 2026-10-02 at 10.00.00.png", takenDaysAgo: 70)

        XCTAssertFalse(meta.isCloudSynced(folder: desktop, home: env.home))
        XCTAssertFalse(SystemFileMetadata().isCloudSynced(folder: desktop, home: env.home))
        let item = try XCTUnwrap(screenshotScanner.items(ctx()).first { $0.path == path })
        XCTAssertEqual(item.safety, .safe)
        XCTAssertFalse(item.file?.cloudSynced == true)
        XCTAssertFalse(item.reason.contains("iCloud"))
    }

    func testSyncedDesktopIsRecognized() throws {
        let fm = FileManager.default
        try env.mkdir(desktop)
        try env.mkdir(cloudDocs)
        try env.mkdir(env.home + "/Documents/Shots")
        try env.mkdir(env.home + "/Pictures/Shots")
        XCTAssertFalse(meta.isCloudSynced(folder: desktop, home: env.home))

        // Desktop & Documents on: iCloud Drive links to the folders in the home folder.
        try fm.createSymbolicLink(atPath: cloudDocs + "/Desktop", withDestinationPath: desktop)
        try fm.createSymbolicLink(atPath: cloudDocs + "/Documents", withDestinationPath: env.home + "/Documents")
        XCTAssertTrue(meta.isCloudSynced(folder: desktop, home: env.home))
        XCTAssertTrue(meta.isCloudSynced(folder: env.home + "/Documents/Shots", home: env.home))
        XCTAssertFalse(meta.isCloudSynced(folder: env.home + "/Pictures/Shots", home: env.home))
        let path = try shot("Screenshot 2026-10-02 at 10.00.00.png", takenDaysAgo: 70)
        XCTAssertEqual(screenshotScanner.items(ctx()).first { $0.path == path }?.safety, .review)

        // One link is enough: macOS may leave out the one to the Desktop.
        try fm.removeItem(atPath: cloudDocs + "/Desktop")
        XCTAssertTrue(meta.isCloudSynced(folder: desktop, home: env.home))
        try fm.removeItem(atPath: cloudDocs + "/Documents")
        XCTAssertFalse(meta.isCloudSynced(folder: desktop, home: env.home))

        // No link at all, only the attribute macOS puts on the folders.
        XCTAssertEqual(setxattr(desktop, ICloudFolders.syncAttribute, "1", 1, 0, 0), 0)
        XCTAssertTrue(meta.isCloudSynced(folder: desktop, home: env.home))
        XCTAssertTrue(SystemFileMetadata().isCloudSynced(folder: desktop, home: env.home))
        XCTAssertTrue(meta.isCloudSynced(folder: env.home + "/Documents/Shots", home: env.home))
        XCTAssertFalse(meta.isCloudSynced(folder: env.home + "/Pictures/Shots", home: env.home))
        XCTAssertEqual(removexattr(desktop, ICloudFolders.syncAttribute, 0), 0)

        // A folder that is itself a link into iCloud Drive.
        try env.mkdir(cloudDocs + "/Shots")
        try fm.createSymbolicLink(atPath: env.home + "/Shots", withDestinationPath: cloudDocs + "/Shots")
        XCTAssertTrue(meta.isCloudSynced(folder: env.home + "/Shots", home: env.home))
    }

    func testScreenshotInICloudIsNeverSafeEvenWhenItsFolderIsNotSynced() throws {
        let synced = try shot("Screenshot 2026-10-02 at 10.00.00.png", takenDaysAgo: 70)
        let local = try shot("Screenshot 2026-10-03 at 10.00.00.png", takenDaysAgo: 70)
        let scanned = screenshotScanner.items(ctx())
        XCTAssertEqual(scanned.first { $0.path == synced }?.safety, .safe)

        meta.cloudItems = [synced]
        let items = screenshotScanner.items(ctx())
        XCTAssertEqual(items.first { $0.path == synced }?.safety, .review)
        XCTAssertTrue(items.first { $0.path == synced }?.file?.cloudSynced == true)
        XCTAssertEqual(items.first { $0.path == local }?.safety, .safe)
        // Synced since the scan: the check before acting sees it.
        let before = try XCTUnwrap(scanned.first { $0.path == synced })
        guard case .current(let now) = screenshotScanner.recheck(before, ctx()) else { return XCTFail("not rechecked") }
        XCTAssertEqual(now.safety, .review)
    }

    // MARK: §4.8 Executor

    private func executor(fileFolders: [Category: [String]], ops: RecordingFileOps, context: ScanContext? = nil,
                          autoCategories: Set<Category> = [.caches, .build], environment: AppEnvironment? = nil) -> Executor {
        let c = context ?? ctx()
        let rechecker = DefaultRechecker(idleDays: 7, runner: c.runner)
        ScanEngine(scanners: [installerScanner, screenshotScanner]).installRechecks(on: rechecker) { c }
        return Executor(policy: ExecutorPolicy(home: env.home, autoCleanCategories: autoCategories, fileFolders: fileFolders),
                        rechecker: rechecker, runningApps: FakeRunningApps(), history: env.history,
                        runner: RecordingRunner(), fileOps: ops, isRoot: { false }, environment: environment ?? production)
    }

    private func safeShot(in folder: String? = nil) throws -> CleanItem {
        let p = try shot("Screenshot 2026-10-01 at 10.00.00.png", in: folder, takenDaysAgo: 70)
        let item = try XCTUnwrap(screenshotScanner.items(ctx(location: folder)).first { $0.path == p })
        XCTAssertEqual(item.safety, .safe)
        return item
    }

    func testExecutorTrashesATopLevelScannedFile() throws {
        let item = try safeShot()
        let ops = RecordingFileOps()
        let out = executor(fileFolders: [.screenshots: [desktop]], ops: ops).execute([item], trigger: .manual)
        XCTAssertEqual(out.first?.result, .done, out.first?.reason ?? "")
        XCTAssertEqual(ops.trashed, [item.path])
        XCTAssertTrue(ops.removed.isEmpty)
    }

    func testAllowlistOpensOnlyTopLevelRegularFilesOfFileFolders() throws {
        let item = try safeShot()
        let ex = executor(fileFolders: [.screenshots: [desktop]], ops: RecordingFileOps())
        XCTAssertTrue(ex.allowlist.check(item.path).isAllowed)
        XCTAssertFalse(ex.allowlist.check(desktop).isAllowed, "never the folder itself")
        // Outside HOME, a file folder only opens its top-level regular files, and never in a system
        // location (the test's temp folder is under /private/var, so it stays closed).
        let custom = try env.mkdir(env.outside + "/Shots")
        let file = try env.write(custom + "/Screenshot 2026-10-01 at 10.00.00.png")
        let list = PathAllowlist(home: env.home, allowTmp: false, fileFolders: [custom, "/Library/Screenshots", "/"])
        XCTAssertEqual(list.fileFolders, [], "system locations are ignored")
        XCTAssertFalse(list.check(file).isAllowed)
        let inHome = PathAllowlist(home: env.home, allowTmp: false, fileFolders: [desktop])
        let nested = try env.write(desktop + "/sub/x.png")
        XCTAssertTrue(inHome.check(item.path).isAllowed)
        XCTAssertTrue(inHome.check(nested).isAllowed, "under HOME the usual allowlist applies; the Executor's own check refuses it")
    }

    func testExecutorRefusesFilesOutsideTheirFolderLinksAndOtherActions() throws {
        let item = try safeShot()
        let ops = RecordingFileOps()
        // Category off (no folder for it) → refused.
        let off = executor(fileFolders: [:], ops: ops).execute([item], trigger: .manual).first
        XCTAssertEqual(off?.result, .skipped)
        XCTAssertEqual(off?.reason, "Not directly in a scanned folder")
        // Folder of the other category does not count.
        XCTAssertEqual(executor(fileFolders: [.installers: [desktop]], ops: ops).execute([item], trigger: .manual).first?.result, .skipped)
        // A file in a subfolder, even with a scanned folder above it.
        let nestedPath = try env.write(desktop + "/old/Screenshot 2026-10-01 at 10.00.00.png")
        var nested = item; nested.id = nestedPath; nested.path = nestedPath; nested.action = .trash([nestedPath])
        let r1 = executor(fileFolders: [.screenshots: [desktop]], ops: ops).execute([nested], trigger: .manual).first
        XCTAssertEqual(r1?.result, .skipped)
        XCTAssertEqual(r1?.reason, "Not directly in a scanned folder")
        // A symlink in the folder.
        let target = try env.write(env.outside + "/target.png")
        let link = desktop + "/Screenshot 2026-10-05 at 10.00.00.png"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target)
        var linked = item; linked.id = link; linked.path = link; linked.action = .trash([link])
        XCTAssertEqual(executor(fileFolders: [.screenshots: [desktop]], ops: ops).execute([linked], trigger: .manual).first?.result, .skipped)
        // delete (not trash), or several paths.
        var deleting = item; deleting.action = .delete([item.path])
        XCTAssertEqual(executor(fileFolders: [.screenshots: [desktop]], ops: ops).execute([deleting], trigger: .manual).first?.reason,
                       "Your files only go to the Trash")
        var several = item; several.action = .trash([item.path, target])
        XCTAssertEqual(executor(fileFolders: [.screenshots: [desktop]], ops: ops).execute([several], trigger: .manual).first?.result, .skipped)
        XCTAssertTrue(ops.touched.isEmpty)
        XCTAssertTrue(FS.exists(target))
    }

    func testExecutorSkipsAFileThatChangedOrWasOpenedSinceTheScan() throws {
        let ops = RecordingFileOps()
        let ex = { self.executor(fileFolders: [.screenshots: [self.desktop], .installers: [self.downloads]], ops: ops) }

        // Size changed.
        let a = try safeShot()
        try "much bigger content".write(toFile: a.path, atomically: false, encoding: .utf8)
        XCTAssertEqual(ex().execute([a], trigger: .manual).first?.reason, "State changed since the scan: Changed since the scan")

        // Opened after the scan.
        try FileManager.default.removeItem(atPath: a.path)
        let b = try safeShot()
        meta.lastUsed[b.path] = now
        let rb = ex().execute([b], trigger: .manual).first
        XCTAssertEqual(rb?.result, .skipped)

        // mtime changed, same size.
        meta.lastUsed[b.path] = nil
        try FileManager.default.removeItem(atPath: b.path)
        let c = try safeShot()
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-10)], ofItemAtPath: c.path)
        XCTAssertEqual(ex().execute([c], trigger: .manual).first?.reason, "State changed since the scan: Changed since the scan")

        // Installer mounted after the scan.
        try installApp("Figma", id: "com.figma.Desktop", version: "124.3")
        let dmg = try download("Figma.dmg")
        images.contents[dmg] = .app(name: "Figma", bundleID: "com.figma.Desktop", version: "124.1")
        let d = try XCTUnwrap(installerScanner.items(ctx()).first)
        XCTAssertEqual(d.safety, .safe)
        images.mounted = [FS.resolvedOrSelf(dmg)]
        XCTAssertEqual(ex().execute([d], trigger: .manual).first?.reason, "State changed since the scan: Mounted right now")
        images.mounted = []
        XCTAssertEqual(ex().execute([d], trigger: .manual).first?.result, .done)
        XCTAssertEqual(ops.trashed, [dmg])
    }

    // MARK: §9 automatic: installers never; screenshots only with their own switch, only to the Trash

    private func safeInstaller() throws -> CleanItem {
        try installApp("Figma", id: "com.figma.Desktop", version: "124.3")
        let dmg = try download("Figma.dmg")
        images.contents[dmg] = .app(name: "Figma", bundleID: "com.figma.Desktop", version: "124.1")
        let d = try XCTUnwrap(installerScanner.items(ctx()).first)
        XCTAssertEqual(d.safety, .safe)
        return d
    }

    private func settings() throws -> (AppSettings, () -> Void) {
        let suite = "AgentSweeperTests.files." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        return (AppSettings(defaults: defaults), { defaults.removePersistentDomain(forName: suite) })
    }

    func testInstallersAreNeverCleanedAutomatically() throws {
        let item = try safeInstaller()
        let ops = RecordingFileOps()
        let ex = executor(fileFolders: [.installers: [downloads]], ops: ops, autoCategories: Set(Category.allCases))
        let out = ex.execute([item], trigger: .auto).first
        XCTAssertEqual(out?.result, .skipped)
        XCTAssertEqual(out?.reason, "Your files are never cleaned automatically")
        XCTAssertTrue(ops.touched.isEmpty)
        XCTAssertNotNil(AutoCleanSelector.refusal(item, categories: Set(Category.allCases)))
        XCTAssertTrue(AutoCleanSelector.select([item], categories: Set(Category.allCases)).isEmpty)
        XCTAssertFalse(AutoCleanConfig(enabled: true, categories: Set(Category.allCases)).categories.contains(.installers))

        let (s, done) = try settings(); defer { done() }
        s.autoCleanCategories = Set(Category.allCases)
        s.enabledCategories = Set(Category.allCases)
        s.screenshotsAutoTrash = true
        XCTAssertFalse(s.autoCleanCategories.contains(.installers))
        XCTAssertFalse(s.effectiveAutoCleanCategories.contains(.installers))
        XCTAssertFalse(AutoCleanConfig(settings: s).categories.contains(.installers))
    }

    func testScreenshotAutoTrashSwitchIsOffByDefaultAndOnlyAddsScreenshots() throws {
        let (s, done) = try settings(); defer { done() }
        XCTAssertFalse(s.screenshotsAutoTrash, "off by default")
        // The category list never stores screenshots: only the switch can add them.
        s.autoCleanCategories = Set(Category.allCases)
        XCTAssertFalse(s.autoCleanCategories.contains(.screenshots))
        s.enabledCategories = Set(Category.allCases)
        XCTAssertFalse(s.effectiveAutoCleanCategories.contains(.screenshots), "switch off → never auto")
        XCTAssertFalse(AutoCleanConfig(settings: s).categories.contains(.screenshots))

        s.screenshotsAutoTrash = true
        XCTAssertTrue(s.effectiveAutoCleanCategories.contains(.screenshots))
        XCTAssertTrue(AutoCleanConfig(settings: s).categories.contains(.screenshots))
        XCTAssertFalse(s.autoCleanCategories.contains(.screenshots), "kept out of autoClean.categories")
        XCTAssertFalse(s.defaults.stringArray(forKey: SettingsKey.autoCleanCategories)?.contains("screenshots") ?? false)

        // Screenshots not scanned: the switch has no effect.
        s.enabledCategories = Set(Category.agentCategories)
        XCTAssertFalse(s.effectiveAutoCleanCategories.contains(.screenshots))
    }

    func testSwitchOffNeverAutoTrashesScreenshots() throws {
        let item = try safeShot()
        let ops = RecordingFileOps()
        // Every other category on, but not the screenshots switch (policy built from settings).
        let off = executor(fileFolders: [.screenshots: [desktop]], ops: ops,
                           autoCategories: Set(Category.allCases).subtracting([.screenshots]))
        let out = off.execute([item], trigger: .auto).first
        XCTAssertEqual(out?.result, .skipped)
        XCTAssertEqual(out?.reason, "Automatic Trash for screenshots is off")
        XCTAssertTrue(ops.touched.isEmpty)
        XCTAssertTrue(FS.exists(item.path))
        XCTAssertTrue(AutoCleanSelector.select([item], categories: [.caches, .build, .worktrees, .simulators]).isEmpty)
    }

    func testSwitchOnTrashesOnlySafeScreenshotsAndNeverDeletes() throws {
        let item = try safeShot()
        let ops = RecordingFileOps()
        let on = { self.executor(fileFolders: [.screenshots: [self.desktop]], ops: ops, autoCategories: [.caches, .screenshots]) }
        XCTAssertEqual(AutoCleanSelector.select([item], categories: [.screenshots]).map(\.id), [item.id])

        // delete instead of trash: refused, even when safe and switched on.
        var deleting = item; deleting.action = .delete([item.path])
        XCTAssertNotNil(AutoCleanSelector.refusal(deleting, categories: [.screenshots]))
        XCTAssertEqual(on().execute([deleting], trigger: .auto).first?.result, .skipped)
        // review (opened again, older than N days): never automatic, still trashable by hand.
        var review = item; review.safety = .review
        XCTAssertEqual(AutoCleanSelector.refusal(review, categories: [.screenshots]), "Auto clean only touches safe items")
        XCTAssertEqual(on().execute([review], trigger: .auto).first?.result, .skipped)
        XCTAssertTrue(ops.touched.isEmpty)

        let out = on().execute([item], trigger: .auto).first
        XCTAssertEqual(out?.result, .done, out?.reason ?? "")
        XCTAssertEqual(ops.trashed, [item.path], "to the Trash")
        XCTAssertTrue(ops.removed.isEmpty, "never deleted outright")
        let last = try XCTUnwrap(env.history.load().last)
        XCTAssertEqual(last.trigger, .auto)
        XCTAssertEqual(last.action, .trash)
        XCTAssertEqual(last.category, .screenshots)
    }

    func testReviewScreenshotsFromTheScannerAreNeverAutoTrashed() throws {
        // Opened again long ago → review; Desktop synced by iCloud → review; tagged → keep.
        let opened = try shot("Screenshot 2026-10-01 at 10.00.00.png", takenDaysAgo: 70)
        meta.lastUsed[opened] = ago(30)
        let tagged = try shot("Screenshot 2026-10-02 at 10.00.00.png", takenDaysAgo: 70)
        meta.tags[tagged] = ["Red"]
        let custom = try env.mkdir(env.outside + "/Screenshots")
        let fine = try shot("Screenshot 2026-10-03 at 10.00.00.png", in: custom, takenDaysAgo: 70)
        let synced = try shot("Screenshot 2026-10-04 at 10.00.00.png", takenDaysAgo: 70)
        meta.cloudItems = [desktop]
        let items = screenshotScanner.items(ctx(location: custom))
        XCTAssertEqual(items.filter { $0.safety == .safe }.map(\.path), [fine])
        XCTAssertEqual(AutoCleanSelector.select(items, categories: [.screenshots]).map(\.path), [fine],
                       "only safe screenshots: never opened again, not iCloud-synced, not tagged/renamed")

        // The Executor refuses the review ones on its own too (the Desktop ones: a folder outside HOME
        // under the temp dir stays closed to the allowlist).
        let ops = RecordingFileOps()
        let ex = executor(fileFolders: [.screenshots: [desktop]], ops: ops, context: ctx(location: custom),
                          autoCategories: [.screenshots])
        let review = items.filter { $0.safety == .review }
        XCTAssertEqual(Set(review.map(\.path)), [opened, synced])
        let outs = ex.execute(review, trigger: .auto)
        XCTAssertEqual(outs.map(\.result), [.skipped, .skipped])
        XCTAssertTrue(outs.allSatisfy { $0.reason == "Auto clean only touches safe items" }, "\(outs.map(\.reason))")
        XCTAssertTrue(ops.touched.isEmpty)
    }

    func testAutoTrashSkipsAScreenshotOpenedOrChangedSinceTheScan() throws {
        let ops = RecordingFileOps()
        let ex = { self.executor(fileFolders: [.screenshots: [self.desktop]], ops: ops, autoCategories: [.screenshots]) }
        let a = try safeShot()
        meta.lastUsed[a.path] = now
        XCTAssertEqual(ex().execute([a], trigger: .auto).first?.result, .skipped, "opened since the scan")
        meta.lastUsed[a.path] = nil
        try "much bigger content".write(toFile: a.path, atomically: false, encoding: .utf8)
        XCTAssertEqual(ex().execute([a], trigger: .auto).first?.result, .skipped, "changed since the scan")
        XCTAssertTrue(ops.touched.isEmpty)
    }

    func testDevBuildNeverAutoTrashesScreenshots() throws {
        let item = try safeShot()
        let ops = RecordingFileOps()
        let dev = AppEnvironment(bundleID: AppEnvironment.productionBundleID + ".dev", info: [:], environment: [:])
        let out = executor(fileFolders: [.screenshots: [desktop]], ops: ops, autoCategories: [.screenshots], environment: dev)
            .execute([item], trigger: .auto).first
        XCTAssertEqual(out?.result, .skipped)
        XCTAssertEqual(out?.reason, "Auto clean is off in the dev build")
        XCTAssertTrue(ops.touched.isEmpty)
    }

    func testFileCategoriesAreOffByDefault() throws {
        let suite = "AgentSweeperTests.files." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let s = AppSettings(defaults: defaults)
        XCTAssertEqual(s.enabledCategories, Set(Category.agentCategories))
        XCTAssertEqual(s.userFileOptions, UserFileOptions())
        XCTAssertEqual(ScanJSON.parse([]).categories, Set(Category.agentCategories), "--scan-json skips them unless named")
        XCTAssertEqual(ScanJSON.parse(["--categories", "installers"]).categories, [.installers])
    }

    /// A live provider with the categories off never reads Downloads or the Desktop.
    func testOffCategoriesAreNotScanned() async throws {
        try download("Figma.dmg")
        try shot("Screenshot 2026-10-01 at 10.00.00.png", takenDaysAgo: 70)
        let suite = "AgentSweeperTests.files." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let probe = ProbeScanner()
        let provider = LiveScanProvider(env: LiveScanEnvironment(home: env.home, settings: AppSettings(defaults: defaults),
                                                                 runner: runner(), runningApps: FakeRunningApps(), history: env.history,
                                                                 fileOps: RecordingFileOps(), disk: { nil }, scanners: [probe]))
        var finished: [Category] = []
        for await e in provider.scan(categories: Category.allCases) {
            if case .finished(let s) = e { finished.append(s.category) }
        }
        XCTAssertFalse(finished.contains(.installers))
        XCTAssertEqual(probe.calls, 0)
        XCTAssertNil(provider.fileFolders()[.installers])
        provider.setEnabled(.installers, true)
        XCTAssertEqual(provider.fileFolders()[.installers], [downloads])
    }
}

/// Counts scans of the installers category.
final class ProbeScanner: Scanner, @unchecked Sendable {
    let category = Category.installers
    private(set) var calls = 0
    func scan(_ ctx: ScanContext) async -> [CleanItem] { calls += 1; return [] }
    func recheck(_ item: CleanItem, _ ctx: ScanContext) -> RecheckResult { .gone }
}
