import Foundation
import Testing
@testable import BetterBlueKit

struct VehiclePresenceTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func presence(age: TimeInterval, engineOn: Bool?) -> VehiclePresence {
        VehiclePresenceResolver.presence(
            lastReportedAt: now.addingTimeInterval(-age), engineOn: engineOn, now: now
        )
    }

    @Test func engineOnBoundaries() {
        #expect(presence(age: 10 * 60, engineOn: true) == .live)
        #expect(presence(age: 10 * 60 + 1, engineOn: true) == .stale)
        #expect(presence(age: 30 * 60, engineOn: true) == .stale)
        #expect(presence(age: 30 * 60 + 1, engineOn: true) == .offline)
    }

    @Test func parkedBoundaries() {
        #expect(presence(age: 12 * 3600, engineOn: false) == .live)
        #expect(presence(age: 12 * 3600 + 1, engineOn: false) == .stale)
        #expect(presence(age: 48 * 3600, engineOn: false) == .stale)
        #expect(presence(age: 48 * 3600 + 1, engineOn: false) == .offline)
        // Unknown engine state uses the parked cadence: sparse
        // reporting while parked must not read as offline.
        #expect(presence(age: 3600, engineOn: nil) == .live)
    }

    @Test func unknownAndClockSkew() {
        #expect(VehiclePresenceResolver.presence(lastReportedAt: nil, engineOn: true, now: now) == .unknown)
        #expect(presence(age: -600, engineOn: true) == .live)
    }

    @Test func nextTransitionWithinHorizon() {
        // Engine on, reported 5 minutes ago: flips to stale in ~5 min.
        let flip = VehiclePresenceResolver.nextTransitionDate(
            lastReportedAt: now.addingTimeInterval(-5 * 60), engineOn: true, now: now
        )
        #expect(flip == now.addingTimeInterval(5 * 60 + 1))
        // Parked, reported 1 hour ago: stale flip is 11h out, beyond
        // the 6h widget horizon.
        #expect(VehiclePresenceResolver.nextTransitionDate(
            lastReportedAt: now.addingTimeInterval(-3600), engineOn: false, now: now
        ) == nil)
        // Already offline / unknown: nothing to flip.
        #expect(VehiclePresenceResolver.nextTransitionDate(
            lastReportedAt: now.addingTimeInterval(-72 * 3600), engineOn: false, now: now
        ) == nil)
        #expect(VehiclePresenceResolver.nextTransitionDate(
            lastReportedAt: nil, engineOn: false, now: now
        ) == nil)
    }
}
