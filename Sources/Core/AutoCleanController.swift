import Foundation

/// Glue between the scheduler, the timers and one `AutoCleanRun` at a time.
///
/// - `evaluate(free:reclaimable:)` is called after each disk check (every 15 min and on wake) and
///   when the schedule timer fires. It starts a run when the scheduler says one is due.
/// - The dev build (`autoCleanAllowed == false`) never arms a timer and never starts a run.
@MainActor
final class AutoCleanController: ObservableObject {
    let settings: AppSettings
    let environment: AppEnvironment
    var scheduler: AutoCleanScheduler
    let stateStore: AutoCleanStateStore?
    /// Builds the dependencies of a run (scan, Executor, notifier, clock).
    let makeDependencies: () -> AutoCleanDependencies
    var now: () -> Date
    /// Called when a run ends (the app rescans so the window and menu show what is left).
    var onFinished: (AutoCleanResult) -> Void = { _ in }

    @Published private(set) var phase: AutoCleanPhase = .idle
    @Published private(set) var lastResult: AutoCleanResult?
    /// When the schedule timer will fire next (nil = no timer armed).
    @Published private(set) var nextScheduled: Date?
    private(set) var state: AutoCleanState
    private var current: AutoCleanRun?
    /// The state before the current run was marked as started, put back when it could not run.
    private var stateBeforeRun: AutoCleanState?
    private var timer: Timer?

    init(settings: AppSettings, environment: AppEnvironment = .current,
         scheduler: AutoCleanScheduler = AutoCleanScheduler(),
         stateStore: AutoCleanStateStore? = AutoCleanStateStore(),
         now: @escaping () -> Date = Date.init,
         makeDependencies: @escaping () -> AutoCleanDependencies) {
        self.settings = settings
        self.environment = environment
        self.scheduler = scheduler
        self.stateStore = stateStore
        self.now = now
        self.makeDependencies = makeDependencies
        state = stateStore?.load() ?? AutoCleanState()
    }

    var config: AutoCleanConfig { AutoCleanConfig(settings: settings) }
    var isAllowed: Bool { environment.autoCleanAllowed }
    var isScheduled: Bool { timer != nil }
    var isRunning: Bool { current != nil }

    // MARK: Timer

    /// Arms (or re-arms) the timer for the next schedule slot. Never in the dev build.
    func reschedule() {
        timer?.invalidate()
        timer = nil
        nextScheduled = nil
        // Turning automatic cleaning off also stops a run waiting out its notice.
        if !config.enabled { current?.cancel() }
        guard isAllowed else { return }
        // Record the current settings so a newly set schedule never fires a slot already past.
        var s = state
        _ = scheduler.evaluate(config, state: &s, now: now(), allowed: false, freeBytes: nil, reclaimableBytes: nil)
        save(s)
        guard let next = scheduler.nextScheduledDate(config, after: now(), allowed: isAllowed) else { return }
        nextScheduled = next
        let t = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.evaluate(freeBytes: nil, reclaimableBytes: nil)
                self?.reschedule()
            }
        }
        t.tolerance = 30
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        nextScheduled = nil
        current?.cancel()
    }

    // MARK: Runs

    /// Starts a run if one is due. Returns the reason when it started one.
    @discardableResult
    func evaluate(freeBytes: Int64?, reclaimableBytes: Int64?) -> AutoCleanReason? {
        guard isAllowed, current == nil else { return nil }
        var s = state
        let before = state
        let reason = scheduler.evaluate(config, state: &s, now: now(), allowed: isAllowed,
                                        freeBytes: freeBytes, reclaimableBytes: reclaimableBytes)
        if let reason {
            s.markAttempt(now())
            save(s)
            stateBeforeRun = before
            start(reason)
        } else {
            save(s)
        }
        return reason
    }

    /// Runs now for `reason` (also used by tests). Returns the run so callers can await it.
    @discardableResult
    func start(_ reason: AutoCleanReason) -> Task<AutoCleanResult, Never>? {
        guard isAllowed, current == nil else { return nil }
        var deps = makeDependencies()
        deps.stillEnabled = { [weak self] in self?.config.enabled ?? false }
        let run = AutoCleanRun(config: config, reason: reason, deps: deps)
        run.onPhase = { [weak self] p in self?.phase = p }
        current = run
        return Task { @MainActor in
            let result = await run.run()
            self.current = nil
            self.phase = .idle
            self.lastResult = result
            // The slot is not used up: the next disk check starts it again.
            if result == .busy, let before = self.stateBeforeRun { self.save(before) }
            self.stateBeforeRun = nil
            self.onFinished(result)
            return result
        }
    }

    /// "Cancel this time" (notification button or menu): cancels the pending run.
    func cancelPending() {
        current?.cancel()
    }

    /// Items the pending run would clean ("Preview").
    var pendingPlan: AutoCleanPlan? { current?.plan }

    private func save(_ s: AutoCleanState) {
        guard s != state else { return }
        state = s
        stateStore?.save(s)
    }
}
