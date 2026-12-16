import Foundation

private var failures = 0
private func expect(_ c: @autoclosure () -> Bool, _ m: String) {
    if c() { print("PASS  \(m)") } else { failures += 1; print("FAIL  \(m)") }
}

@main
enum StenoMatcherTests {
    static func main() {
        let all = Set(StenoSource.allCases)
        let zoom = StenoWindowSnapshot(windowID: 1, bundleID: "us.zoom.xos", title: "Zoom Meeting", ownerName: "zoom.us")
        expect(StenoMatcher.match(zoom, enabled: all) == .zoom, "zoom bundle")
        expect(StenoMatcher.match(zoom, enabled: [.telegram]) == nil, "zoom disabled")

        let chat = StenoWindowSnapshot(windowID: 2, bundleID: "ru.keepcoder.Telegram", title: "Saved Messages", ownerName: "Telegram")
        expect(StenoMatcher.match(chat, enabled: all) == nil, "telegram chat ignored")
        let tgCall = StenoWindowSnapshot(windowID: 3, bundleID: "ru.keepcoder.Telegram", title: "Anna (звонок)", ownerName: "Telegram")
        expect(StenoMatcher.match(tgCall, enabled: all) == .telegram, "telegram call")

        let meet = StenoWindowSnapshot(windowID: 4, bundleID: "com.google.Chrome", title: "Standup - Google Meet", ownerName: "Chrome")
        expect(StenoMatcher.match(meet, enabled: all) == .googleMeet, "meet chrome")
        let chromeNews = StenoWindowSnapshot(windowID: 5, bundleID: "com.google.Chrome", title: "Hacker News", ownerName: "Chrome")
        expect(StenoMatcher.match(chromeNews, enabled: all) == nil, "chrome without meet")

        let tm = StenoWindowSnapshot(windowID: 6, bundleID: "com.apple.Safari", title: "Планерка — Телемост", ownerName: "Safari")
        expect(StenoMatcher.match(tm, enabled: all) == .telemost, "telemost safari")

        let tmAppLobby = StenoWindowSnapshot(
            windowID: 11,
            bundleID: "ru.yandex.desktop.telemost",
            title: "Яндекс Телемост",
            ownerName: "Яндекс Телемост",
            ownerPID: 1
        )
        // Without live AX call chrome (or with lobby), open app is not a call.
        expect(StenoMatcher.match(tmAppLobby, enabled: all) == nil, "telemost desktop lobby ignored")
        let tmAppBlank = StenoWindowSnapshot(
            windowID: 12,
            bundleID: "ru.yandex.desktop.telemost",
            title: "",
            ownerName: "Яндекс Телемост",
            ownerPID: 1
        )
        expect(StenoMatcher.match(tmAppBlank, enabled: all) == nil, "telemost desktop empty title ignored")

        expect(
            !StenoTelemostCallState.isInCall(axLabels: [
                "Новая видеовстреча", "Подключиться", "Запланировать", "Яндекс Телемост"
            ]),
            "ax lobby labels are not in-call"
        )
        expect(
            !StenoTelemostCallState.isInCall(axLabels: [
                "Демонстрация", "Участники", "Чат", "Выйти из встречи", "Яндекс Телемост"
            ], participantCount: 1, videoTrackCount: 1),
            "solo conference toolbar is not a call"
        )
        expect(
            StenoTelemostCallState.isInCall(axLabels: [
                "Демонстрация", "Участники", "Выйти из встречи"
            ], participantCount: 2, videoTrackCount: 1),
            "second participant starts telemost call"
        )
        expect(
            StenoTelemostCallState.isInCall(axLabels: ["Выйти из встречи"], videoTrackCount: 2),
            "remote video track starts telemost call"
        )
        expect(
            !StenoTelemostCallState.isInCall(axLabels: ["Выйти из встречи"], videoTrackCount: 1),
            "local preview alone is not a call"
        )
        expect(
            !StenoTelemostCallState.isInCall(axLabels: [
                "Новая видеовстреча", "Демонстрация"
            ], participantCount: 2),
            "lobby wins over mixed labels"
        )
        expect(
            !StenoTelemostCallState.isInCall(axLabels: [
                "Демонстрация", "Участники", "Выйти из встречи", "Идёт подключение"
            ], participantCount: 2, videoTrackCount: 1),
            "connecting room is not a call"
        )
        expect(
            !StenoLiveCall.isInCall(windows: [
                .init(
                    labels: ["Выйти из встречи", "Идёт подключение", "Включить микрофон"],
                    participantCount: 2,
                    videoTrackCount: 1
                ),
                .init(
                    labels: ["Открыть экран звонка", "Завершить звонок", "2 участника", "00:00"],
                    participantCount: nil,
                    videoTrackCount: 0
                ),
            ], lobbyNeedles: [
                "новая видеовстреча", "подключиться", "запланировать", "новая трансляция",
            ]),
            "messenger banner during connecting is not a call"
        )
        expect(
            StenoLiveCall.isInCall(windows: [
                .init(
                    labels: ["Выйти из встречи", "Демонстрация"],
                    participantCount: 2,
                    videoTrackCount: 1
                ),
                .init(
                    labels: ["Открыть экран звонка", "Завершить звонок", "01:12"],
                    participantCount: nil,
                    videoTrackCount: 0
                ),
            ]),
            "connected room is still a call"
        )
        expect(
            StenoYandexMessengerCallState.isInCall(axLabels: ["Завершить звонок", "Открыть экран звонка"]),
            "messenger banner without a room is a call"
        )

        let b24 = StenoWindowSnapshot(windowID: 7, bundleID: "com.bitrixsoft.Bitrix24", title: "Видеозвонок", ownerName: "Bitrix24")
        expect(StenoMatcher.match(b24, enabled: all) == .bitrixSync, "bitrix desktop in-call")

        let b24BrowserCall = StenoWindowSnapshot(
            windowID: 28,
            bundleID: "com.apple.Safari",
            title: "Гекса — Видеозвонок — Bitrix24",
            ownerName: "Safari"
        )
        expect(StenoMatcher.match(b24BrowserCall, enabled: all) == .bitrixSync, "bitrix safari in-call")

        let safariSync = StenoWindowSnapshot(
            windowID: 8,
            bundleID: "com.apple.Safari",
            title: "Гекса — (16) Чат и звонки",
            ownerName: "Safari"
        )
        expect(StenoMatcher.match(safariSync, enabled: all) == nil, "bitrix chat tab is not a live call")
        expect(StenoMatcher.match(safariSync, enabled: [.zoom]) == nil, "bitrix safari disabled")

        let gorMessenger = StenoWindowSnapshot(
            windowID: 37,
            bundleID: "com.apple.Safari",
            title: "ГорСтрой — (13) Мессенджер",
            ownerName: "Safari",
            ownerPID: 0
        )
        expect(StenoMatcher.match(gorMessenger, enabled: all) == nil, "bitrix messenger tab without ax is not a live call")
        expect(
            StenoBitrixCallState.confirmsLiveCall(axLabels: [
                "ВЕРНУТЬСЯ В ЗВОНОК",
                "Параметры завершения звонка",
                "Групповой звонок: Демо Трекер и 1С",
                "Битрикс 24",
                "ГорСтрой — (13) Мессенджер"
            ]),
            "bitrix messenger tab ax is a live call"
        )
        expect(
            StenoBitrixCallState.isInCall(axLabels: [
                "Параметры завершения звонка", "Участники: 3", "Битрикс 24"
            ]),
            "bitrix end-call options are in-call chrome"
        )
        expect(
            !StenoBitrixCallState.confirmsLiveCall(axLabels: [
                "ВЕРНУТЬСЯ В ЗВОНОК", "Мессенджер"
            ]),
            "return-to-call without a bitrix marker is not bitrix"
        )
        expect(
            StenoBitrixCallState.pickWindowIndex(
                want: "ГорСтрой — (13) Мессенджер",
                axTitles: ["Гекса — (16) Чат и звонки", "ГорСтрой — (14) Мессенджер"]
            ) == 1,
            "bitrix ax pins the messenger section of the same portal"
        )

        expect(
            StenoBitrixCallState.isInCall(axLabels: [
                "ВЕРНУТЬСЯ В ЗВОНОК", "BitrixGPT Follow-Up", "Ортобум — (23) Чат и звонки"
            ]),
            "bitrix ax return-to-call is in-call"
        )
        expect(
            !StenoBitrixCallState.isInCall(axLabels: [
                "BitrixGPT", "BitrixGPT Follow-Up", "Гекса — (99+) Чат и звонки", "Микрофон"
            ]),
            "bitrixgpt chrome alone is not a live call"
        )
        expect(
            StenoBitrixCallState.isInCall(axLabels: [
                "Return to call", "Mute", "Chat and Calls"
            ]),
            "bitrix ax english return-to-call"
        )
        expect(
            !StenoBitrixCallState.isInCall(axLabels: [
                "Звонок завершён (37 сек)", "Начат звонок №183", "Чат и звонки", "Микрофон"
            ]),
            "bitrix chat history is not in-call"
        )
        expect(
            StenoBitrixCallState.pickWindowIndex(
                want: "Ортобум — (23) Чат и звонки",
                axTitles: ["Гекса — (16) Чат и звонки", "Ортобум — (24) Чат и звонки"]
            ) == 1,
            "bitrix ax pins the session portal, not the first chat tab"
        )
        expect(
            StenoBitrixCallState.pickWindowIndex(
                want: "Ортобум — (23) Чат и звонки",
                axTitles: ["Гекса — (16) Чат и звонки", "ГорСтрой — прототипы"]
            ) == nil,
            "bitrix ax does not fall back to an unrelated chat tab"
        )

        let safariCRM = StenoWindowSnapshot(
            windowID: 9,
            bundleID: "com.apple.Safari",
            title: "Гекса — тестовая Первый вход в ЛПУ",
            ownerName: "Safari"
        )
        expect(StenoMatcher.match(safariCRM, enabled: all) == nil, "bitrix crm tab ignored")

        let chromeEN = StenoWindowSnapshot(
            windowID: 10,
            bundleID: "com.google.Chrome",
            title: "Acme — (3) Chat and Calls",
            ownerName: "Chrome"
        )
        expect(StenoMatcher.match(chromeEN, enabled: all) == nil, "bitrix chrome english im is not a live call")

        let zoomBlank = StenoWindowSnapshot(windowID: 13, bundleID: "us.zoom.xos", title: "", ownerName: "zoom.us")
        expect(StenoMatcher.match(zoomBlank, enabled: all) == nil, "zoom empty title is not a call")
        let zoomMain = StenoWindowSnapshot(windowID: 27, bundleID: "us.zoom.xos", title: "Zoom", ownerName: "zoom.us")
        expect(StenoMatcher.match(zoomMain, enabled: all) == nil, "zoom main window ignored")
        let zoomClips = StenoWindowSnapshot(windowID: 14, bundleID: "us.zoom.ZoomPresence", title: "", ownerName: "Zoom")
        expect(StenoMatcher.match(zoomClips, enabled: all) == nil, "zoom presence empty title")

        let tgVideo = StenoWindowSnapshot(
            windowID: 15,
            bundleID: "ru.keepcoder.Telegram",
            title: "Маша (видеозвонок)",
            ownerName: "Telegram"
        )
        expect(StenoMatcher.match(tgVideo, enabled: all) == .telegram, "telegram video call")
        let tgDesktop = StenoWindowSnapshot(
            windowID: 16,
            bundleID: "org.telegram.desktop",
            title: "Group call",
            ownerName: "Telegram"
        )
        expect(StenoMatcher.match(tgDesktop, enabled: all) == .telegram, "telegram desktop fork")
        let tgBlank = StenoWindowSnapshot(
            windowID: 17,
            bundleID: "ru.keepcoder.Telegram",
            title: "",
            ownerName: "Telegram"
        )
        expect(StenoMatcher.match(tgBlank, enabled: all) == nil, "telegram empty title is chat")

        let meetEmDash = StenoWindowSnapshot(
            windowID: 18,
            bundleID: "com.google.Chrome",
            title: "Meet – Weekly standup",
            ownerName: "Google Chrome"
        )
        expect(StenoMatcher.match(meetEmDash, enabled: all) == .googleMeet, "meet en-dash in-call title")
        let meetYandex = StenoWindowSnapshot(
            windowID: 19,
            bundleID: "ru.yandex.desktop.yandex-browser",
            title: "Встреча – Google Meet",
            ownerName: "Yandex"
        )
        expect(StenoMatcher.match(meetYandex, enabled: all) == .googleMeet, "meet in real Yandex Browser bundle")
        let meetPWA = StenoWindowSnapshot(
            windowID: 20,
            bundleID: "com.google.Chrome.app.kjeghcllcfmcjgembblinckiojfklkkb",
            title: "Meet – abc-defg-hij",
            ownerName: "Google Meet"
        )
        expect(StenoMatcher.match(meetPWA, enabled: all) == .googleMeet, "meet chrome pwa")
        let meetEdge = StenoWindowSnapshot(
            windowID: 21,
            bundleID: "com.microsoft.edgemac",
            title: "Google Meet",
            ownerName: "Microsoft Edge"
        )
        expect(StenoMatcher.match(meetEdge, enabled: all) == .googleMeet, "meet edge")

        let tmYandex = StenoWindowSnapshot(
            windowID: 22,
            bundleID: "ru.yandex.desktop.yandex-browser",
            title: "Совещание — telemost.yandex.ru",
            ownerName: "Yandex"
        )
        expect(StenoMatcher.match(tmYandex, enabled: all) == .telemost, "telemost in Yandex Browser")
        let tmLive = StenoWindowSnapshot(
            windowID: 35,
            bundleID: "com.apple.Safari",
            title: "Идёт звонок · Яндекс Телемост",
            ownerName: "Safari"
        )
        expect(
            StenoMatcher.match(tmLive, enabled: all, media: { _, _ in false }) == .telemost,
            "browser telemost in progress without udp"
        )
        let tmLobby = StenoWindowSnapshot(
            windowID: 36,
            bundleID: "com.apple.Safari",
            title: "Яндекс Телемост",
            ownerName: "Safari"
        )
        expect(
            StenoMatcher.match(tmLobby, enabled: all, media: { _, _ in false }) == nil,
            "browser telemost lobby without udp is not a call"
        )

        let b24WebApp = StenoWindowSnapshot(
            windowID: 23,
            bundleID: "com.apple.Safari.WebApp.927C1839-8229-476C-99F6-6AEB5FEAC285",
            title: "Б24 Гекса — (16) Чат и звонки",
            ownerName: "Б24 Гекса [ prod ]"
        )
        expect(StenoMatcher.match(b24WebApp, enabled: all) == nil, "bitrix safari web app chat is not a live call")
        let b24Gost = StenoWindowSnapshot(
            windowID: 24,
            bundleID: "ru.cryptopro.chromium-gost",
            title: "ГорСтрой — (6) Чат и звонки",
            ownerName: "Chromium-Gost"
        )
        expect(StenoMatcher.match(b24Gost, enabled: all) == nil, "bitrix chromium-gost chat is not a live call")
        let b24DesktopBlank = StenoWindowSnapshot(
            windowID: 25,
            bundleID: "com.bitrixsoft.Bitrix24",
            title: "",
            ownerName: "Bitrix24"
        )
        expect(StenoMatcher.match(b24DesktopBlank, enabled: all) == nil, "bitrix desktop empty title is not a call")
        let b24WebAppCRM = StenoWindowSnapshot(
            windowID: 26,
            bundleID: "com.apple.Safari.WebApp.927C1839-8229-476C-99F6-6AEB5FEAC285",
            title: "Сделка 2019",
            ownerName: "Б24 Гекса [ prod ]"
        )
        expect(StenoMatcher.match(b24WebAppCRM, enabled: all) == nil, "bitrix web app crm not a call")

        // Yandex Messenger (ru.yandex.yamb): open chat is not a call — need in-call AX chrome.
        let ymChat = StenoWindowSnapshot(
            windowID: 30,
            bundleID: "ru.yandex.yamb",
            title: "Яндекс Мессенджер",
            ownerName: "Yandex Messenger",
            ownerPID: 1
        )
        expect(StenoMatcher.match(ymChat, enabled: all) == nil, "yandex messenger chat ignored")
        let ymBlank = StenoWindowSnapshot(
            windowID: 31,
            bundleID: "ru.yandex.yamb",
            title: "",
            ownerName: "Yandex Messenger",
            ownerPID: 1
        )
        expect(StenoMatcher.match(ymBlank, enabled: all) == nil, "yandex messenger empty title ignored")
        expect(
            !StenoYandexMessengerCallState.isInCall(axLabels: [
                "Яндекс Мессенджер", "Чаты", "Поиск", "Yandex Messenger"
            ]),
            "ym chat ax labels are not in-call"
        )
        expect(
            StenoYandexMessengerCallState.isInCall(axLabels: [
                "Завершить звонок", "Микрофон", "Яндекс Мессенджер"
            ]),
            "ym ax end-call chrome"
        )
        expect(
            !StenoYandexMessengerCallState.isInCall(axLabels: [
                "Демонстрация", "Участники", "Чат"
            ], participantCount: 1, videoTrackCount: 1),
            "ym conference toolbar alone is not a call"
        )
        expect(
            StenoYandexMessengerCallState.isInCall(axLabels: [
                "Демонстрация", "Участники", "Чат"
            ], participantCount: 2),
            "ym embedded telemost with a second participant"
        )
        expect(
            !StenoYandexMessengerCallState.isInCall(axLabels: [
                "Video call", "Voice call", "Яндекс Мессенджер"
            ]),
            "ym menu call actions alone are not in-call"
        )
        expect(
            !StenoYandexMessengerCallState.isInCall(axLabels: [
                "Завершить сеанс Дмитрий Зеленский", "Видеоповтор iPhone.app", "Яндекс Мессенджер"
            ]),
            "ym menubar recents are not in-call"
        )
        expect(
            StenoYandexMessengerCallState.isInCall(axLabels: [
                "Открыть экран звонка", "Мальцева Елизавета Михайловна", "2 участника"
            ]),
            "ym ax open-call-screen banner"
        )
        expect(
            !StenoYandexMessengerCallState.isInCall(axLabels: [
                "Звонок в Яндекс Телемосте", "Яндекс Мессенджер"
            ]),
            "ym telemost banner without a second participant"
        )
        expect(
            StenoYandexMessengerCallState.isInCall(
                axLabels: ["Звонок в Яндекс Телемосте", "Яндекс Мессенджер"],
                participantCount: 2
            ),
            "ym telemost banner with a second participant"
        )

        let ymBrowserCall = StenoWindowSnapshot(
            windowID: 32,
            bundleID: "com.google.Chrome",
            title: "Входящий видеозвонок — Яндекс Мессенджер",
            ownerName: "Google Chrome"
        )
        expect(StenoMatcher.match(ymBrowserCall, enabled: all) == .yandexMessenger, "ym chrome in-call title")
        let ymBrowserChat = StenoWindowSnapshot(
            windowID: 33,
            bundleID: "com.apple.Safari",
            title: "Яндекс Мессенджер",
            ownerName: "Safari"
        )
        expect(StenoMatcher.match(ymBrowserChat, enabled: all) == nil, "ym safari chat tab ignored")
        let ymBrowserURL = StenoWindowSnapshot(
            windowID: 34,
            bundleID: "ru.yandex.desktop.yandex-browser",
            title: "Групповой звонок — yandex.ru/chat",
            ownerName: "Yandex"
        )
        expect(StenoMatcher.match(ymBrowserURL, enabled: all) == .yandexMessenger, "ym yandex browser group call")
        expect(StenoMatcher.match(ymChat, enabled: [.zoom]) == nil, "ym disabled")
        expect(
            StenoMatcher.match(zoom, enabled: all, media: { _, _ in false }) == nil,
            "zoom title without media udp is not a call"
        )
        expect(
            StenoMatcher.match(meet, enabled: all, media: { _, _ in false }) == nil,
            "meet title without media udp is not a call"
        )
        expect(
            StenoMatcher.match(zoom, enabled: all, media: { _, _ in true }) == .zoom,
            "zoom title with media udp"
        )

        exit(failures == 0 ? 0 : 1)
    }
}
