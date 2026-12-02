import Foundation

private var failures = 0
private func expect(_ c: @autoclosure () -> Bool, _ m: String) {
    if c() { print("PASS  \(m)") } else { failures += 1; print("FAIL  \(m)") }
}

@main
enum StenoLeaveHoldTests {
    static func main() {
        let hold = CallLeaveHold()
        let t0 = Date(timeIntervalSince1970: 2_000)
        expect(!hold.shouldClear(key: "c", present: true, now: t0), "present keeps the call")
        expect(!hold.shouldClear(key: "c", present: false, now: t0), "first miss only arms leave")
        expect(!hold.shouldClear(key: "c", present: false, now: t0.addingTimeInterval(2)), "two seconds still holds the prompt")
        expect(hold.shouldClear(key: "c", present: false, now: t0.addingTimeInterval(3)), "three seconds clears the call")
        expect(!hold.shouldClear(key: "c", present: true, now: t0.addingTimeInterval(4)), "return resets leave timer")
        expect(!hold.shouldClear(key: "c", present: false, now: t0.addingTimeInterval(5)), "miss after return arms again")
        expect(
            hold.shouldClear(key: "c", present: false, now: t0.addingTimeInterval(8)),
            "full leave hold after return clears again"
        )

        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let detector = try! String(
            contentsOf: root.appendingPathComponent("Sources/StenoKit/StenoDetector.swift"),
            encoding: .utf8
        )
        expect(detector.contains("CallLeaveHold"), "detector uses leave hold")
        expect(detector.contains("shouldClear"), "detector waits before clearing activeCall")

        exit(failures == 0 ? 0 : 1)
    }
}
