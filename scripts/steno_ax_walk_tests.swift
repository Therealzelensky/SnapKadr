// swiftc -parse-as-library \
//   Sources/StenoKit/StenoAXWalk.swift \
//   Sources/StenoKit/StenoBitrixCallState.swift \
//   scripts/steno_ax_walk_tests.swift \
//   -framework ApplicationServices \
//   -o /tmp/steno_ax_walk && /tmp/steno_ax_walk
import Foundation

private var failures = 0
private func expect(_ c: @autoclosure () -> Bool, _ m: String) {
    if c() { print("PASS  \(m)") } else { failures += 1; print("FAIL  \(m)") }
}

@main
enum StenoAXWalkTests {
    static func main() {
        let limits = StenoAXWalk.Limits.callChrome
        expect(limits.maxDepth >= 12, "call chrome depth reaches Bitrix return-to-call")
        expect(limits.maxDepth <= 14, "call chrome depth stays bounded")
        expect(limits.maxNodes >= 500, "call chrome node budget covers Bitrix messenger")
        expect(limits.maxNodes <= 600, "call chrome node budget is capped")
        expect(limits.maxChildrenPerNode >= 60, "call chrome children cover Bitrix toolbars")
        expect(limits.maxChildrenPerNode <= 80, "call chrome children per node are capped")

        // ~39k nodes if uncapped; budget must stop well before that.
        let huge = makeBush(depth: 6, branching: 5, label: "leaf")
        let capped = StenoAXWalk.collect(from: huge, limits: limits)
        expect(capped.nodesVisited <= limits.maxNodes, "budget stops before exploding the tree")
        expect(capped.stoppedEarly, "budget marks early stop")

        let needle = StenoAXWalk.Node(
            labels: ["Чат"],
            children: [
                StenoAXWalk.Node(labels: ["ВЕРНУТЬСЯ В ЗВОНОК", "Битрикс 24"]),
                makeBush(depth: 4, branching: 4, label: "noise"),
            ]
        )
        let early = StenoAXWalk.collect(
            from: needle,
            limits: limits,
            shouldStop: { StenoBitrixCallState.confirmsLiveCall(axLabels: $0) }
        )
        expect(early.stoppedEarly, "in-call chrome stops the walk")
        expect(early.nodesVisited < 20, "needle at depth 1 visits few nodes")
        expect(
            StenoBitrixCallState.confirmsLiveCall(axLabels: early.labels),
            "early stop still sees bitrix live-call labels"
        )

        expect(
            StenoBitrixCallState.shouldStopCollecting(
                labels: ["ВЕРНУТЬСЯ В ЗВОНОК", "Битрикс 24"],
                mode: .liveCall
            ),
            "live-call stop when chrome + portal marker present"
        )
        expect(
            !StenoBitrixCallState.shouldStopCollecting(
                labels: ["ВЕРНУТЬСЯ В ЗВОНОК"],
                mode: .liveCall
            ),
            "live-call keeps walking without portal marker"
        )
        expect(
            StenoBitrixCallState.shouldStopCollecting(
                labels: ["Параметры завершения звонка"],
                mode: .inCall
            ),
            "in-call stop on end-call chrome alone"
        )
        expect(
            StenoBitrixCallState.shouldStopCollecting(
                labels: ["Вы демонстрируете"],
                mode: .sharing
            ),
            "sharing stop on share chrome"
        )

        if failures > 0 {
            fputs("\(failures) failed\n", stderr)
            exit(1)
        }
        print("OK")
    }

    private static func makeBush(depth: Int, branching: Int, label: String) -> StenoAXWalk.Node {
        if depth <= 0 {
            return StenoAXWalk.Node(labels: [label])
        }
        let kids = (0..<branching).map { i in
            makeBush(depth: depth - 1, branching: branching, label: "\(label)-\(i)")
        }
        return StenoAXWalk.Node(labels: [label], children: kids)
    }
}
