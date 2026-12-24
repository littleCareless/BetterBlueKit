import Foundation

/// How much a vehicle reading may be presented as "current".
///
/// Old data must not masquerade as live: comfort state (climate,
/// defrost, seat heating) is only shown while `live`, low-fuel
/// warnings are suppressed once `offline`, and widgets flip to a
/// stale caption at the transition instant without a reload.
///
/// Design reference: 0dthq/rivolt (MIT) presence grading, with
/// thresholds recalibrated for China Kia Connect, where the vehicle
/// reports sparsely while parked (hours without a new frame is
/// normal) but frequently while the engine runs.
public enum VehiclePresence: String, Sendable, Equatable {
    case live
    case stale
    case offline
    /// No report timestamp at all — distinct from a vehicle that
    /// reported long ago.
    case unknown
}

public struct VehiclePresenceThresholds: Sendable, Equatable {
    public var engineOnStaleAfter: TimeInterval
    public var engineOnOfflineAfter: TimeInterval
    public var parkedStaleAfter: TimeInterval
    public var parkedOfflineAfter: TimeInterval

    public init(
        engineOnStaleAfter: TimeInterval,
        engineOnOfflineAfter: TimeInterval,
        parkedStaleAfter: TimeInterval,
        parkedOfflineAfter: TimeInterval
    ) {
        self.engineOnStaleAfter = engineOnStaleAfter
        self.engineOnOfflineAfter = engineOnOfflineAfter
        self.parkedStaleAfter = parkedStaleAfter
        self.parkedOfflineAfter = parkedOfflineAfter
    }

    /// China Kia Connect cadence. Constants, not magic numbers at
    /// call sites, so they can be recalibrated against real
    /// `syncDate` behaviour on the car.
    public static let chinaKia = VehiclePresenceThresholds(
        engineOnStaleAfter: 10 * 60,
        engineOnOfflineAfter: 30 * 60,
        parkedStaleAfter: 12 * 60 * 60,
        parkedOfflineAfter: 48 * 60 * 60
    )

    func staleAfter(engineOn: Bool?) -> TimeInterval {
        engineOn == true ? engineOnStaleAfter : parkedStaleAfter
    }

    func offlineAfter(engineOn: Bool?) -> TimeInterval {
        engineOn == true ? engineOnOfflineAfter : parkedOfflineAfter
    }
}

public enum VehiclePresenceResolver {
    public static func presence(
        lastReportedAt: Date?,
        engineOn: Bool?,
        now: Date = Date(),
        thresholds: VehiclePresenceThresholds = .chinaKia
    ) -> VehiclePresence {
        guard let lastReportedAt else { return .unknown }
        let age = now.timeIntervalSince(lastReportedAt)
        // A future timestamp is clock skew between car and phone,
        // not evidence of staleness.
        if age <= thresholds.staleAfter(engineOn: engineOn) { return .live }
        if age <= thresholds.offlineAfter(engineOn: engineOn) { return .stale }
        return .offline
    }

    /// The next instant at which `presence` changes grade, for
    /// widget timeline flip entries. Returns nil when there is no
    /// timestamp, the reading is already `offline`, or the
    /// transition lies beyond `horizon`.
    public static func nextTransitionDate(
        lastReportedAt: Date?,
        engineOn: Bool?,
        now: Date = Date(),
        thresholds: VehiclePresenceThresholds = .chinaKia,
        horizon: TimeInterval = 6 * 60 * 60
    ) -> Date? {
        guard let lastReportedAt else { return nil }
        let current = presence(
            lastReportedAt: lastReportedAt, engineOn: engineOn, now: now, thresholds: thresholds
        )
        let limit: TimeInterval
        switch current {
        case .live: limit = thresholds.staleAfter(engineOn: engineOn)
        case .stale: limit = thresholds.offlineAfter(engineOn: engineOn)
        case .offline, .unknown: return nil
        }
        // +1s so the flip entry renders in the new grade, not on
        // the boundary where it still counts as the old one.
        let flip = lastReportedAt.addingTimeInterval(limit + 1)
        guard flip > now, flip.timeIntervalSince(now) <= horizon else { return nil }
        return flip
    }
}
