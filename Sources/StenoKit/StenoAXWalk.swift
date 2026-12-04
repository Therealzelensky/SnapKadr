import Foundation

/// Bounded DFS for Accessibility trees. Call chrome lives near the top;
/// uncapped walks freeze the main thread on heavy Bitrix/Telemost windows.
public enum StenoAXWalk {
    public struct Limits: Equatable, Sendable {
        public var maxDepth: Int
        public var maxChildrenPerNode: Int
        public var maxNodes: Int

        public init(maxDepth: Int, maxChildrenPerNode: Int, maxNodes: Int) {
            self.maxDepth = maxDepth
            self.maxChildrenPerNode = maxChildrenPerNode
            self.maxNodes = maxNodes
        }

        /// Bitrix messenger keeps «Вернуться в звонок» deeper than depth 8.
        /// Early-stop still keeps a live hit near ~100 nodes / ~10 ms off the main thread.
        public static let callChrome = Limits(maxDepth: 12, maxChildrenPerNode: 60, maxNodes: 500)
    }

    public struct Node: Sendable {
        public var labels: [String]
        public var children: [Node]

        public init(labels: [String] = [], children: [Node] = []) {
            self.labels = labels
            self.children = children
        }
    }

    public struct Result: Equatable, Sendable {
        public var labels: [String]
        public var nodesVisited: Int
        public var stoppedEarly: Bool
    }

    /// Pure tree walk — same budget rules the AX collectors apply.
    public static func collect(
        from root: Node,
        limits: Limits = .callChrome,
        shouldStop: ([String]) -> Bool = { _ in false }
    ) -> Result {
        var labels: [String] = []
        var visited = 0
        var stopped = false

        func walk(_ node: Node, depth: Int) {
            if stopped { return }
            if depth > limits.maxDepth { return }
            if visited >= limits.maxNodes {
                stopped = true
                return
            }
            visited += 1
            labels.append(contentsOf: node.labels)
            if shouldStop(labels) {
                stopped = true
                return
            }
            for child in node.children.prefix(limits.maxChildrenPerNode) {
                walk(child, depth: depth + 1)
                if stopped { return }
            }
        }

        walk(root, depth: 0)
        return Result(labels: labels, nodesVisited: visited, stoppedEarly: stopped)
    }
}
