import AppKit
import Combine
import Foundation

public struct StenoDetectedCall: Equatable, Sendable {
    public var source: StenoSource
    public var windowID: UInt32
    public var title: String

    public init(source: StenoSource, windowID: UInt32, title: String) {
        self.source = source
        self.windowID = windowID
        self.title = title
    }
}

@MainActor
public final class StenoDetector: ObservableObject {
    @Published public private(set) var activeCall: StenoDetectedCall?

    private let probe: () -> [StenoWindowSnapshot]
    private var snooze = StenoSnoozeState()
    private let mediaHold = CallMediaHold()
    private let leaveHold = CallLeaveHold()
    private var timer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []
    /// While Snap/Kadr capture UI owns the main thread, skip AX ticks.
    private var paused = false
    private var tickInFlight = false

    public init(probe: @escaping () -> [StenoWindowSnapshot] = {
        StenoWindowProbe.snapshots(matchingPIDs: StenoWindowProbe.sourcePIDs())
    }) {
        self.probe = probe
    }

    public func setPaused(_ value: Bool) {
        paused = value
    }

    public func start() {
        stop()
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tick()
            }
        }
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            },
            center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            },
        ]
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        workspaceObservers = []
        _ = leaveHold.shouldClear(key: "active", present: true)
        activeCall = nil
    }

    public func snooze(windowID: UInt32) {
        snooze.snooze(windowID)
        if activeCall?.windowID == windowID {
            _ = leaveHold.shouldClear(key: "active", present: true)
            activeCall = nil
        }
        tick()
    }

    public func tick() {
        guard !paused else { return }
        guard !tickInFlight else { return }
        tickInFlight = true

        let snaps = probe()
        let present = Set(snaps.map(\.windowID))
        snooze.reap(presentIDs: present)
        let enabled = StenoSettings.enabledSources
        let candidates = snaps.filter { !snooze.isSnoozed($0.windowID) }

        // AX walks for Bitrix/Telemost must not freeze area selection on the main thread.
        Task.detached(priority: .utility) { [weak self] in
            var found: (StenoWindowSnapshot, StenoSource)?
            for snap in candidates {
                if let source = StenoMatcher.match(snap, enabled: enabled, media: { snap, source in
                    guard snap.ownerPID > 0 else { return false }
                    return CallSocketProbe.hasMedia(pid: snap.ownerPID, service: CallService(steno: source))
                }) {
                    found = (snap, source)
                    break
                }
            }
            await self?.applyTick(found: found, present: present)
        }
    }

    private func applyTick(found: (StenoWindowSnapshot, StenoSource)?, present: Set<UInt32>) {
        defer { tickInFlight = false }
        guard !paused else { return }

        if let (snap, source) = found {
            if Self.usesMediaHold(source) {
                let hit = snap.ownerPID > 0
                    && CallSocketProbe.hasMedia(pid: snap.ownerPID, service: CallService(steno: source))
                if !mediaHold.confirm(key: "\(source.rawValue)#\(snap.ownerPID)", hit: hit) {
                    return
                }
            }
            _ = leaveHold.shouldClear(key: "active", present: true)
            let next = StenoDetectedCall(source: source, windowID: snap.windowID, title: snap.title)
            if activeCall != next {
                activeCall = next
            }
            return
        }

        if activeCall != nil {
            if leaveHold.shouldClear(key: "active", present: false) {
                activeCall = nil
            }
        } else {
            _ = leaveHold.shouldClear(key: "active", present: false)
        }
    }

    /// Title/UDP sources that previously gated on CallMediaHold via mediaReady.
    private static func usesMediaHold(_ source: StenoSource) -> Bool {
        switch source {
        case .zoom, .telegram, .googleMeet:
            return true
        case .telemost, .bitrixSync, .yandexMessenger:
            return false
        }
    }

    deinit {
        timer?.invalidate()
    }
}
