import ApplicationServices
import Foundation

/// Панель комнаты («Демонстрация», «Участники», «Выйти из встречи») есть и у одного человека.
/// «Идёт подключение» — окно комнаты ещё не созвон, даже если бейдж уже «2»
/// и в мессенджере висит «Открыть экран звонка» / «Завершить звонок».
/// Звонок начался, когда подключение прошло и в комнате есть кто-то ещё,
/// или на экране кнопки уже идущего разговора 1:1.
public enum StenoLiveCall {
    public static let connectedNeedles = [
        "завершить звонок",
        "end call",
        "открыть экран звонка",
    ]

    struct WindowChrome {
        var labels: [String]
        var participantCount: Int?
        var videoTrackCount: Int
    }

    public static func isConnected(
        labels: [String],
        participantCount: Int?,
        videoTrackCount: Int,
        lobbyNeedles: [String] = []
    ) -> Bool {
        if isConnecting(labels) && !hasRunningTimer(labels) { return false }
        let hay = labels.joined(separator: " ")
            .lowercased()
            .replacingOccurrences(of: "\u{00a0}", with: " ")
        if lobbyNeedles.contains(where: { hay.contains($0) }) { return false }
        if let participantCount, participantCount >= 2 { return true }
        if videoTrackCount >= 2 { return true }
        if connectedNeedles.contains(where: { hay.contains($0) }) { return true }
        return labels.contains { bannerCall($0) }
    }

    /// Комната на «Идёт подключение» глушит баннер того же окна в мессенджере.
    /// Отдельный баннер 1:1 без комнаты по-прежнему звонок.
    static func isInCall(windows: [WindowChrome], lobbyNeedles: [String] = []) -> Bool {
        var conferenceLive = false
        var conferenceConnecting = false
        var bannerLive = false
        for window in windows {
            let connecting = isConnecting(window.labels) && !hasRunningTimer(window.labels)
            let connected = isConnected(
                labels: window.labels,
                participantCount: window.participantCount,
                videoTrackCount: window.videoTrackCount,
                lobbyNeedles: lobbyNeedles
            )
            if isConferenceChrome(window) || connecting {
                if connecting { conferenceConnecting = true }
                if connected && !connecting { conferenceLive = true }
            } else if connected {
                bannerLive = true
            }
        }
        if conferenceLive { return true }
        if conferenceConnecting { return false }
        return bannerLive
    }

    /// Живой созвон. Голое «12 участников» — размер группового чата, не звонок.
    private static func bannerCall(_ raw: String) -> Bool {
        let label = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "\u{00a0}", with: " ")
        guard !label.isEmpty, label.count <= 80 else { return false }
        if label == "звонок в яндекс телемосте" || label == "звонок в телемосте" { return true }
        if label == "на встрече" || label == "вернуться к звонку" { return true }
        if label == "идёт групповой звонок" || label == "идет групповой звонок" { return true }
        guard label.count <= 40 else { return false }
        return label.range(
            of: #"\d{1,2}:\d{2}\s*[·•]\s*\d{1,3}\s*участник"#,
            options: .regularExpression
        ) != nil
    }

    /// Любое окно процесса. Текст лобби в одном окне не отменяет живой звонок в другом.
    public static func isInCall(pid: pid_t, lobbyNeedles: [String] = []) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        guard let windows = copyAttr(app, kAXWindowsAttribute as String) as? [AXUIElement], !windows.isEmpty else {
            return false
        }
        let limits = StenoAXWalk.Limits.callChrome
        var chrome: [WindowChrome] = []
        for window in windows {
            var labels: [String] = []
            var participantCount: Int?
            var tracks = Set<String>()
            var visited = 0
            var stop = false
            collect(
                from: window,
                depth: 0,
                limits: limits,
                visited: &visited,
                stop: &stop,
                labels: &labels,
                participantCount: &participantCount,
                tracks: &tracks,
                ancestors: [],
                lobbyNeedles: lobbyNeedles
            )
            chrome.append(WindowChrome(
                labels: labels,
                participantCount: participantCount,
                videoTrackCount: tracks.count
            ))
        }
        return isInCall(windows: chrome, lobbyNeedles: lobbyNeedles)
    }

    /// Короткий статус комнаты. Фраза в длинном сообщении чата сюда не попадает.
    static func isConnecting(_ labels: [String]) -> Bool {
        labels.contains { raw in
            let label = normalized(raw)
            guard !label.isEmpty, label.count <= 48 else { return false }
            return label == "идёт подключение"
                || label == "идет подключение"
                || label == "connecting"
                || label.hasPrefix("идёт подключение")
                || label.hasPrefix("идет подключение")
        }
    }

    /// «00:00» на баннере подключения — ещё не пошедший созвон.
    static func hasRunningTimer(_ labels: [String]) -> Bool {
        labels.contains { raw in
            let label = normalized(raw)
            guard !label.isEmpty, label.count <= 40 else { return false }
            if label == "00:00" || label == "0:00" || label.hasPrefix("00:00") || label.hasPrefix("0:00 ") {
                return false
            }
            if label.range(of: #"^\d{1,2}:\d{2}$"#, options: .regularExpression) != nil { return true }
            return label.range(
                of: #"\d{1,2}:\d{2}\s*[·•]"#,
                options: .regularExpression
            ) != nil
        }
    }

    private static func isConferenceChrome(_ window: WindowChrome) -> Bool {
        if window.videoTrackCount > 0 { return true }
        if window.participantCount != nil { return true }
        return window.labels.contains { leaveControl($0) }
    }

    private static func leaveControl(_ raw: String) -> Bool {
        let label = normalized(raw)
        return label == "выйти из встречи" || label == "leave meeting" || label == "leave the meeting"
    }

    private static func normalized(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "\u{00a0}", with: " ")
    }

    private static func collect(
        from el: AXUIElement,
        depth: Int,
        limits: StenoAXWalk.Limits,
        visited: inout Int,
        stop: inout Bool,
        labels: inout [String],
        participantCount: inout Int?,
        tracks: inout Set<String>,
        ancestors: [String],
        lobbyNeedles: [String]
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
        let ident = stringAttr(el, kAXIdentifierAttribute as String) ?? ""
        if let key = videoTrackKey(ident) {
            tracks.insert(key)
        }
        if ident.contains("participantsButton.BadgeLabel") {
            let title = stringAttr(el, kAXTitleAttribute as String) ?? ""
            let value = stringAttr(el, kAXValueAttribute as String) ?? ""
            if let n = intToken(title) ?? intToken(value) {
                participantCount = max(participantCount ?? n, n)
            }
        }
        let title = stringAttr(el, kAXTitleAttribute as String) ?? ""
        let desc = stringAttr(el, kAXDescriptionAttribute as String) ?? ""
        let value = stringAttr(el, kAXValueAttribute as String) ?? ""
        if !title.isEmpty { appendCallLabel(title, ancestors: ancestors, labels: &labels) }
        if !desc.isEmpty { appendCallLabel(desc, ancestors: ancestors, labels: &labels) }
        if !value.isEmpty, value.count < 80 { appendCallLabel(value, ancestors: ancestors, labels: &labels) }
        // Не обрывать обход на бейдже участников: «Идёт подключение» часто стоит ниже по дереву.
        let childAncestors = ancestors + [title, desc, value].filter { !$0.isEmpty }
        guard let kids = copyAttr(el, kAXChildrenAttribute as String) as? [AXUIElement] else { return }
        for kid in kids.prefix(limits.maxChildrenPerNode) {
            collect(
                from: kid,
                depth: depth + 1,
                limits: limits,
                visited: &visited,
                stop: &stop,
                labels: &labels,
                participantCount: &participantCount,
                tracks: &tracks,
                ancestors: childAncestors,
                lobbyNeedles: lobbyNeedles
            )
            if stop { return }
        }
    }

    /// «На встрече» в шапке чата — статус («На встрече• был 2 минуты назад»), не баннер созвона.
    private static func appendCallLabel(_ raw: String, ancestors: [String], labels: inout [String]) {
        let label = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "\u{00a0}", with: " ")
        if label == "на встрече", ancestors.contains(where: isPresenceStatus) {
            return
        }
        labels.append(raw)
    }

    private static func isPresenceStatus(_ raw: String) -> Bool {
        let label = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "\u{00a0}", with: " ")
        return label.range(of: #"на встрече\s*[•·∙]"#, options: .regularExpression) != nil
    }

    /// Один локальный превью и его дочерние виджеты — это один трек.
    private static func videoTrackKey(_ ident: String) -> String? {
        guard let range = ident.range(of: "VideoTrackWidget") else { return nil }
        return String(ident[..<range.upperBound])
    }

    private static func intToken(_ raw: String) -> Int? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        return Int(t)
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
