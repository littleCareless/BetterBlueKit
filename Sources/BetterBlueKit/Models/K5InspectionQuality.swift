extension K5Inspection {
    /// Session totals from the Inspector. An omitted count stays unknown.
    /// Returned and denied properties can overlap across different areas.
    public struct CaptureQuality: Sendable, Equatable {
        public let targets: Int?
        public let returnedIDs: Int?
        public let deniedIDs: Int?
        /// Includes errors. The split was introduced in Inspector 0.6.0.
        public let callbackArrivals: Int?
        public let callbacksApplied: Int?
        public let callbacksRejectedOlder: Int?
        public let disconnects: Int?
        /// Callbacks omitted from timing statistics after the stream limit.
        public let droppedEvents: Int?
        /// Invalid, duplicate or regressing source timestamps in recorded streams.
        public let timestampAnomalies: Int?
    }

    static func captureQuality(_ doc: Object, version: String) throws -> CaptureQuality? {
        guard ["0.4.0", "0.5.0", "0.6.0", "0.7.0"].contains(version) else { return nil }
        func section(_ key: String) throws -> Object {
            guard let raw = doc[key] else { return [:] }
            guard let object = raw as? Object else { throw Issue.malformed }
            return object
        }
        let field = try section("fieldReport")
        // FieldReport counts distinct vehicle properties, including ones
        // outside the display catalog. Never substitute the results row count.
        let targets = try qualityCount(field["targets"], limit: qualityRowLimit)
        let propertyLimit = targets ?? qualityRowLimit
        let returned = try qualityCount(field["returnedIds"], limit: propertyLimit)
        if version == "0.4.0" {
            // Standalone 040 report.py only establishes these two property
            // totals. The desktop edition was routed to selfCheck earlier.
            guard targets != nil || returned != nil else { return nil }
            return CaptureQuality(targets: targets, returnedIDs: returned, deniedIDs: nil,
                                  callbackArrivals: nil, callbacksApplied: nil, callbacksRejectedOlder: nil,
                                  disconnects: nil, droppedEvents: nil, timestampAnomalies: nil)
        }
        let stats = try section("signalStats")
        let denied = try qualityCount(field["deniedIds"], limit: propertyLimit)
        let callbacks = try callbackCounts(field, version: version, limit: targets == 0 ? 0 : Int(Int32.max))
        try validateQualityIDs(field, version: version, limit: propertyLimit, returned: returned, callbacks: callbacks)
        let disconnects = try qualityCount(stats["disconnects"])
        let dropped = try qualityCount(stats["droppedEvents"], limit: callbacks?.arrivals ?? Int.max)
        let anomalies = try timestampAnomalies(stats["streams"], version: version,
                                              callbacks: callbacks, dropped: dropped ?? 0)
        guard targets != nil || returned != nil || denied != nil || callbacks != nil ||
                disconnects != nil || dropped != nil || anomalies != nil else { return nil }
        return CaptureQuality(targets: targets, returnedIDs: returned, deniedIDs: denied,
                              callbackArrivals: callbacks?.arrivals, callbacksApplied: callbacks?.applied,
                              callbacksRejectedOlder: callbacks?.rejected, disconnects: disconnects,
                              droppedEvents: dropped, timestampAnomalies: anomalies)
    }

    // Upper bound for a complete Inspector export accepted by K5Inspection.
    private static let qualityRowLimit = 4096

    private static func qualityCount(_ raw: Any?, limit: Int = Int.max) throws -> Int? {
        guard let raw else { return nil }
        guard let value = int(raw), (0...limit).contains(value) else { throw Issue.malformed }
        return value
    }

    private struct CallbackCounts {
        let arrivals, applied, rejected: Int
    }

    private static func validateQualityIDs(_ field: Object, version: String, limit: Int,
                                           returned: Int?, callbacks: CallbackCounts?) throws {
        if let areas = try qualityCount(field["returnedAreas"], limit: limit == 0 ? 0 : qualityRowLimit), let returned {
            guard areas >= returned, (areas == 0) == (returned == 0) else { throw Issue.malformed }
        }
        // FieldReport.HVAC contains 22 properties. Both callback ID sets
        // can include the same property at different points in the session.
        _ = try qualityCount(field["climateIds"], limit: min(returned ?? limit, 22))
        let ids = try qualityCount(field["callbackIdsIncludingErrors"], limit: limit)
        let applied = try qualityCount(field["callbackAppliedIds"], limit: ids ?? limit)
        let rejected = try qualityCount(field["callbackRejectedOlderIds"], limit: ids ?? limit)
        if version == "0.5.0", applied != nil || rejected != nil { throw Issue.malformed }
        if let ids, let applied, let rejected, ids > applied + rejected { throw Issue.malformed }
        guard let callbacks else { return }
        for (properties, count) in [(ids, callbacks.arrivals), (applied, callbacks.applied),
                                    (rejected, callbacks.rejected)] {
            if let properties, properties > count || (properties == 0) != (count == 0) { throw Issue.malformed }
        }
    }

    private static func callbackCounts(_ object: Object, version: String, limit: Int) throws -> CallbackCounts? {
        let arrivals = try qualityCount(object["callbackArrivals"], limit: limit)
        let applied = try qualityCount(object["callbacksApplied"], limit: limit)
        let rejected = try qualityCount(object["callbacksRejectedOlder"], limit: limit)
        guard arrivals != nil || applied != nil || rejected != nil else { return nil }
        guard version != "0.5.0", let arrivals, let applied, let rejected,
              applied <= arrivals, rejected == arrivals - applied else { throw Issue.malformed }
        return CallbackCounts(arrivals: arrivals, applied: applied, rejected: rejected)
    }

    private static func timestampAnomalies(_ raw: Any?, version: String,
                                           callbacks: CallbackCounts?, dropped: Int) throws -> Int? {
        guard let raw else { return nil }
        guard let streams = raw as? [Any], streams.count <= 256 else { throw Issue.malformed }
        // SignalStats uses Java long counters, whereas FieldReport uses int.
        // A compact export can omit streams. Only check observed lower bounds.
        func sum(_ a: Int, _ b: Int) throws -> Int {
            guard b <= Int.max - a else { throw Issue.malformed }
            return a + b
        }
        var arrivals = dropped
        var applied = 0
        var rejected = 0
        var anomalies = 0
        var complete = !streams.isEmpty
        for item in streams {
            guard let stream = item as? Object else { throw Issue.malformed }
            let counts = try callbackCounts(stream, version: version, limit: Int.max)
            let events = try qualityCount(stream["events"])
            let errors = try qualityCount(stream["errors"])
            // Bad arrival clocks are a separate, mutually exclusive outcome.
            // Do not interpret missing fields as zero in the displayed total.
            let invalid = try qualityCount(stream["invalidTimestamps"])
            let duplicate = try qualityCount(stream["duplicateTimestamps"])
            let regressed = try qualityCount(stream["regressedTimestamps"])
            let badClock = try qualityCount(stream["invalidArrivals"])
            let issues = try sum(sum(invalid ?? 0, duplicate ?? 0), regressed ?? 0)
            let affected = try sum(issues, badClock ?? 0)
            guard affected <= (events ?? Int.max) else { throw Issue.malformed }
            if events == nil || invalid == nil || duplicate == nil || regressed == nil { complete = false }
            anomalies = try sum(anomalies, issues)

            let observed = try sum(events ?? affected, errors ?? 0)
            if let counts {
                guard observed <= counts.arrivals,
                      events == nil || errors == nil || observed == counts.arrivals else { throw Issue.malformed }
                applied = try sum(applied, counts.applied)
                rejected = try sum(rejected, counts.rejected)
            }
            arrivals = try sum(arrivals, counts?.arrivals ?? observed)
        }
        if let callbacks {
            guard arrivals <= callbacks.arrivals, applied <= callbacks.applied,
                  rejected <= callbacks.rejected else { throw Issue.malformed }
        }
        return complete ? anomalies : nil
    }
}
