import XCTest

final class ProcessRunnerTests: XCTestCase {
    private func openDescriptors() -> Int {
        (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? -1
    }

    /// Each command's pipes are closed when it returns: the timeout watchdog used to keep the process
    /// and both pipes alive for the whole timeout, so a scan piled up thousands of open pipes and
    /// spawning failed with "Bad file descriptor". 50 commands are enough: a leak of even one
    /// descriptor per command ends far above the allowance (300 took ~45 s on the CI runner).
    func testPipesAreClosedWhenACommandReturns() {
        let runner = ProcessRunner()
        _ = runner.run("/bin/echo", ["warm up"], environment: [:])
        let before = openDescriptors()
        for i in 0..<50 {
            let r = runner.run("/bin/echo", ["\(i)"], environment: [:])
            XCTAssertEqual(r.out, "\(i)")
        }
        XCTAssertLessThanOrEqual(openDescriptors(), before + 4, "pipes leaked")
    }

    func testTimeoutStillStopsAHungCommand() {
        let r = ProcessRunner(timeout: 1).run("/bin/sleep", ["30"], environment: [:])
        XCTAssertEqual(r.code, -2)
    }

    /// It used to wait for good for a command that does not end when asked to.
    func testACommandThatIgnoresTheStopDoesNotHang() {
        let start = Date()
        // Ends by itself after 40 s, so nothing is left behind by the test.
        let r = ProcessRunner(timeout: 1).run("/bin/sh", ["-c", "trap '' TERM; for i in 1 2 3 4 5 6 7 8; do /bin/sleep 5; done"],
                                              environment: [:])
        XCTAssertEqual(r.code, -2)
        XCTAssertLessThan(Date().timeIntervalSince(start), 25)
    }

    /// Nor for a program the command left running, which still holds its pipes.
    func testAProgramLeftHoldingThePipesDoesNotHang() {
        let start = Date()
        let r = ProcessRunner().run("/bin/sh", ["-c", "echo out; echo err >&2; /bin/sleep 40 & exit 3"], environment: [:])
        XCTAssertEqual(r, ShellResult(out: "out", err: "err", code: 3))
        XCTAssertLessThan(Date().timeIntervalSince(start), 25)
    }

    /// Far more than a pipe holds, on both at once.
    func testLongOutputIsReadWhole() {
        let script = "i=0; while [ $i -lt 3000 ]; do echo $i-0123456789012345678901234567890123456789012345678901234567890123456789; "
            + "echo $i-0123456789012345678901234567890123456789012345678901234567890123456789 >&2; i=$((i+1)); done"
        let r = ProcessRunner().run("/bin/sh", ["-c", script], environment: [:])
        XCTAssertEqual(r.code, 0)
        XCTAssertEqual(Shell.lines(r.out).count, 3000)
        XCTAssertEqual(r.out, r.err)
        XCTAssertTrue(Shell.lines(r.out).last?.hasPrefix("2999-") ?? false)
    }

    /// `Process` raises an exception for more than 4096 arguments, which would quit the app.
    func testTooManyArgumentsFailInsteadOfQuitting() {
        let most = ProcessRunner().run("/bin/echo", Array(repeating: "x", count: ProcessRunner.maxArguments), environment: [:])
        XCTAssertEqual(most.code, 0)
        let r = ProcessRunner().run("/bin/echo", Array(repeating: "x", count: 5000), environment: [:])
        XCTAssertEqual(r.code, -1)
        XCTAssertEqual(r.out, "")
    }

    /// Stopped halfway, a removal leaves a folder git no longer knows.
    func testRemovingAWorktreeGetsMoreTime() {
        let git = Shell.safeGitConfig + ["-C", "/r", "worktree"]
        XCTAssertEqual(Shell.timeLimit(Shell.gitPath, git + ["remove", "/w"], usual: 120), 3600)
        XCTAssertEqual(Shell.timeLimit(Shell.gitPath, git + ["list"], usual: 120), 120)
        XCTAssertEqual(Shell.timeLimit("/bin/sleep", ["worktree", "remove"], usual: 120), 120)
    }
}
