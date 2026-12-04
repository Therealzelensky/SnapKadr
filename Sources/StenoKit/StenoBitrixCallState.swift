import ApplicationServices
import Foundation

/// Bitrix24 Sync keeps the IM tab title during a live call.
/// Older portals say «Чат и звонки»; the current messenger section is «Мессенджер».
/// In-call chrome (return-to-call / end-call options) lives in the page AX tree.
public enum StenoBitrixCallState {
    public enum CollectMode: Sendable {
        case inCall
        case liveCall
        case sharing
    }

    private static let labelCacheTTL: CFAbsoluteTime = 2.0
    private static var labelCache: [String: (at: CFAbsoluteTime, labels: [String])] = [:]

    private static let inCallNeedles = [
        "вернуться в звонок",
        "return to call",
        "завершить звонок",
        "end call",
        "параметры завершения звонка",
        "идёт звонок",
        "идет звонок",
    ]

    /// Visible only while a screen is on the call stage. The toolbar button «Экран» is always there.
    private static let sharingNeedles = [
        "закрепить",
        "открепить",
        "остановить демонстрацию",
        "вы демонстрируете",
        "демонстрирует экран",
        "демонстрация экрана",
        "показывает экран",
        "stop sharing",
        "you are sharing",
        "is sharing",
        "sharing screen",
    ]

    public static func isInCall(axLabels: [String]) -> Bool {
        let hay = normalizedHay(axLabels)
        return inCallNeedles.contains(where: { hay.contains($0) })
    }

    /// Messenger-section tabs («Портал — (N) Мессенджер») have no Bitrix in the window title.
    /// A live call still needs both in-call chrome and a Bitrix marker from the page.
    public static func confirmsLiveCall(axLabels: [String]) -> Bool {
        isInCall(axLabels: axLabels) && hasPortalMarker(axLabels: axLabels)
    }

    public static func confirmsLiveCall(pid: pid_t, windowTitle: String) -> Bool {
        confirmsLiveCall(axLabels: collectLabels(pid: pid, windowTitle: windowTitle, mode: .liveCall))
    }

    /// Stop the AX walk as soon as the requested signal is already proven.
    public static func shouldStopCollecting(labels: [String], mode: CollectMode) -> Bool {
        switch mode {
        case .inCall:
            return isInCall(axLabels: labels)
        case .liveCall:
            return confirmsLiveCall(axLabels: labels)
        case .sharing:
            return isSharing(axLabels: labels)
        }
    }

    public static func hasPortalMarker(axLabels: [String]) -> Bool {
        let hay = normalizedHay(axLabels)
        return hay.contains("bitrix") || hay.contains("битрикс")
    }

    /// Screen share drawn inside the call window (no second OS window).
    public static func isSharing(axLabels: [String]) -> Bool {
        let hay = axLabels.joined(separator: " ").lowercased()
            .replacingOccurrences(of: "\u{00a0}", with: " ")
        return sharingNeedles.contains { hay.contains($0) }
    }

    public static func isSharing(pid: pid_t, windowTitle: String) -> Bool {
        isSharing(axLabels: collectLabels(pid: pid, windowTitle: windowTitle, mode: .sharing))
    }

    public static func isInCall(pid: pid_t, windowTitle: String) -> Bool {
        isInCall(axLabels: collectLabels(pid: pid, windowTitle: windowTitle, mode: .inCall))
    }

    /// Pick the AX window that belongs to this Bitrix tab, not the first «Чат и звонки».
    public static func pickWindowIndex(want: String, axTitles: [String]) -> Int? {
        let nwant = normalize(want)
        if nwant.isEmpty { return nil }
        if let exact = axTitles.firstIndex(where: { normalize($0) == nwant }) {
            return exact
        }
        let wantPortal = bitrixPortal(nwant)
        guard !wantPortal.isEmpty else { return nil }
        return axTitles.firstIndex { title in
            let t = normalize(title)
            guard looksLikeBitrixTab(t) else { return false }
            return bitrixPortal(t) == wantPortal
        }
    }

    private static func collectLabels(pid: pid_t, windowTitle: String, mode: CollectMode) -> [String] {
        let key = "\(pid)#\(windowTitle)#\(mode)"
        let now = CFAbsoluteTimeGetCurrent()
        if let hit = labelCache[key], now - hit.at < labelCacheTTL {
            return hit.labels
        }
        let app = AXUIElementCreateApplication(pid)
        var labels: [String] = []
        guard let windows = copyAttr(app, kAXWindowsAttribute as String) as? [AXUIElement] else {
            return labels
        }
        let titles = windows.map { stringAttr($0, kAXTitleAttribute as String) ?? "" }
        guard let idx = pickWindowIndex(want: windowTitle, axTitles: titles), windows.indices.contains(idx) else {
            return labels
        }
        let limits = StenoAXWalk.Limits.callChrome
        var visited = 0
        var stop = false
        collect(
            from: windows[idx],
            depth: 0,
            limits: limits,
            visited: &visited,
            stop: &stop,
            mode: mode,
            into: &labels
        )
        labelCache[key] = (at: now, labels: labels)
        return labels
    }

    private static func looksLikeBitrixTab(_ s: String) -> Bool {
        if s.contains("яндекс мессенджер") || s.contains("yandex messenger") { return false }
        return s.contains("чат и звонки")
            || s.contains("chat and calls")
            || s.contains("видеозвонок")
            || s.contains("video call")
            || s.contains("bitrix24")
            || s.contains("битрикс24")
            || s.contains("мессенджер")
            || s.contains("messenger")
    }

    private static func bitrixPortal(_ s: String) -> String {
        var t = s
        for cut in ["чат и звонки", "chat and calls", "видеозвонок", "video call", "bitrix24", "битрикс24", "мессенджер", "messenger"] {
            if let r = t.range(of: cut) {
                t = String(t[..<r.lowerBound])
            }
        }
        return t.split { !$0.isLetter && !$0.isNumber }.first.map(String.init) ?? ""
    }

    private static func normalizedHay(_ labels: [String]) -> String {
        labels.joined(separator: " ").lowercased()
            .replacingOccurrences(of: "\u{00a0}", with: " ")
    }

    private static func normalize(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "\u{00a0}", with: " ")
    }

    private static func collect(
        from el: AXUIElement,
        depth: Int,
        limits: StenoAXWalk.Limits,
        visited: inout Int,
        stop: inout Bool,
        mode: CollectMode,
        into labels: inout [String]
    ) {
        if stop { return }
        if depth > limits.maxDepth { return }
        if visited >= limits.maxNodes {
            stop = true
            return
        }
        if let role = stringAttr(el, kAXRoleAttribute as String),
           role == (kAXMenuBarRole as String) || role == (kAXMenuBarItemRole as String) || role == (kAXMenuRole as String) {
            return
        }
        visited += 1
        if let title = stringAttr(el, kAXTitleAttribute as String), !title.isEmpty {
            labels.append(title)
        }
        if let desc = stringAttr(el, kAXDescriptionAttribute as String), !desc.isEmpty {
            labels.append(desc)
        }
        if let value = stringAttr(el, kAXValueAttribute as String), !value.isEmpty, value.count < 80 {
            labels.append(value)
        }
        if shouldStopCollecting(labels: labels, mode: mode) {
            stop = true
            return
        }
        guard let kids = copyAttr(el, kAXChildrenAttribute as String) as? [AXUIElement] else { return }
        for kid in kids.prefix(limits.maxChildrenPerNode) {
            collect(
                from: kid,
                depth: depth + 1,
                limits: limits,
                visited: &visited,
                stop: &stop,
                mode: mode,
                into: &labels
            )
            if stop { return }
        }
    }

    private static func stringAttr(_ el: AXUIElement, _ name: String) -> String? {
        guard let v = copyAttr(el, name) else { return nil }
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

    private static func copyAttr(_ el: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        let err = AXUIElementCopyAttributeValue(el, name as CFString, &value)
        return err == .success ? value : nil
    }
}
