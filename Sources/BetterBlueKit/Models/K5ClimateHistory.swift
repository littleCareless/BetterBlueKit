import Foundation

extension K5Inspection {
    /// Historical, independent samples taken by the head unit. A stage name
    /// describes the collector's label, not whether a command was executed.
    public struct ClimateStage: Sendable, Identifiable, Equatable {
        public enum Phase: String, Sendable {
            case baseline = "基线", adjusted = "调整后", restored = "恢复后"
        }
        public let id: Int
        public let phase: Phase
        public let elapsedMilliseconds: Int?
        public let isHistoricalOnly: Bool
        public let baselineID: Int?
        public let observations: [ClimateObservation]
        public let compared: Int
        public let changed: Int
    }

    public struct ClimateObservation: Sendable, Identifiable, Equatable {
        public enum Comparison: Sendable, Equatable {
            case reference, noReference, unchanged, changed(from: String), unavailable, historical
        }
        public let id: String
        public let title: String
        public let value: String
        public let comparison: Comparison
        public let interpretationNote: String?
        /// Only populated for an uninterrupted baseline → change → return in one area.
        public let adjustedValueBeforeReturn: String?
    }

    // Probe.CLIMATE is narrower than the general property catalog. In
    // particular, front and rear defrost have different area IDs.
    private static let climateChannels: [UInt32: Set<Int>] = [
        0x25402001: [1, 4], 0x21402016: [0], 0x15400500: [117],
        0x21402005: [0], 0x15200508: [117], 0x23402008: [1, 2],
        0x1520050A: [117], 0x15200505: [117], 0x21402007: [0]
    ]

    private struct ClimateValue {
        let code: Int
        let text: String
    }

    static func climateHistory(_ frames: [Object], legacy: Bool = false) throws -> [ClimateStage] {
        guard frames.count <= 24 else { throw Issue.malformed }
        var stages = [ClimateStage]()
        var epoch = -1
        var timestamps = [String: Int64]()
        var baseline = [String: ClimateValue]()
        var baselineID: Int?
        var lastElapsed = 0
        for (offset, frame) in frames.enumerated() {
            guard let label = frame["stage"] as? String,
                  let phase = ClimateStage.Phase(rawValue: label),
                  let rows = frame["results"] as? [Object], (1...11).contains(rows.count) else {
                throw Issue.malformed
            }
            let elapsed = int(frame["elapsedMs"])
            if !legacy || frame["elapsedMs"] != nil {
                guard let elapsed, elapsed >= lastElapsed else { throw Issue.malformed }
                lastElapsed = elapsed
            }
            if legacy {
                // 0.4.0 lacks the connection and freshness contract. Never
                // interpret even a plausible exported count as a comparison.
                guard frame["epoch"] == nil, frame["freshness"] == nil, frame["eligible"] == nil else {
                    throw Issue.malformed
                }
            } else {
                guard let connection = int(frame["epoch"]), (0...Int(Int32.max)).contains(connection),
                      connection >= epoch else { throw Issue.malformed }
                if epoch != connection {
                    epoch = connection
                    timestamps.removeAll()
                    baseline.removeAll()
                    baselineID = nil
                }
            }
            // A new baseline replaces all previous areas, including missing
            // ones. Only reconnecting resets the per-channel clock.
            if !legacy && phase == .baseline {
                baseline.removeAll()
                baselineID = offset + 1
            }
            var observations = [ClimateObservation]()
            var seen = Set<String>()
            var compared = 0, changed = 0
            for row in rows {
                guard let key = property(row), let area = int(row["area"]),
                      climateChannels[key]?.contains(area) == true, let definition = catalog[key] else {
                    throw Issue.malformed
                }
                let id = String(format: "0x%08X", key) + (area == 0 ? "" : " · \(area)")
                guard seen.insert(id).inserted else { throw Issue.duplicate }
                let title = scopedTitle(key, area: area, title: definition.title)
                let result = try climateValue(row, key: key, area: area, definition: definition,
                                              legacy: legacy, previous: &timestamps[id])
                let comparison: ClimateObservation.Comparison
                var adjusted: String?
                if let value = result.value {
                    if legacy {
                        comparison = .historical
                    } else if phase == .baseline {
                        baseline[id] = value
                        comparison = .reference
                    } else if let reference = baseline[id] {
                        compared += 1
                        if reference.code == value.code {
                            comparison = .unchanged
                            if phase == .restored, let prior = stages.last, prior.phase == .adjusted,
                               prior.baselineID == baselineID, baselineID == prior.id - 1,
                               let change = prior.observations.first(where: { $0.id == id }),
                               case .changed = change.comparison {
                                adjusted = change.value
                            }
                        } else {
                            comparison = .changed(from: reference.text)
                            changed += 1
                        }
                    } else {
                        comparison = .noReference
                    }
                } else {
                    comparison = .unavailable
                }
                let note = result.rawNote ?? result.value.flatMap { sample in
                    definition.evidence.caution.map { "原值 \(sample.code) · " + $0 }
                }
                observations.append(.init(id: id, title: title, value: result.text,
                                          comparison: comparison, interpretationNote: note,
                                          adjustedValueBeforeReturn: adjusted))
            }
            if !legacy && (int(frame["comparable"]) != compared || int(frame["changed"]) != changed) {
                throw Issue.malformed
            }
            stages.append(.init(id: offset + 1, phase: phase, elapsedMilliseconds: elapsed,
                                isHistoricalOnly: legacy,
                                baselineID: baselineID, observations: observations,
                                compared: compared, changed: changed))
        }
        return stages
    }

    /// Recompute freshness and eligibility instead of trusting the file's
    /// assertions. An unknown code can advance the clock but cannot be compared.
    private static func climateValue(_ row: Object, key: UInt32, area: Int, definition: Definition,
                                     legacy: Bool, previous: inout Int64?) throws
            -> (value: ClimateValue?, text: String, rawNote: String?) {
        guard let state = row["state"] as? String else { throw Issue.malformed }
        let time = (row["timestampNs"] as? String).flatMap(Int64.init)
        let eligible = flag(row["eligible"])
        let freshness = row["freshness"] as? String
        if legacy {
            guard row["epoch"] == nil, row["freshness"] == nil, row["eligible"] == nil,
                  row["timestampNs"] == nil || time != nil else { throw Issue.malformed }
        } else if time == nil || eligible == nil || freshness == nil {
            throw Issue.malformed
        }
        guard state == "OK" else {
            guard row["value"] == nil, legacy || (freshness == "NO_VALUE" && eligible == false) else {
                throw Issue.malformed
            }
            return (nil, states[state] ?? "未取得读数", nil)
        }
        let code: Int
        let text: String?
        switch definition.kind {
        case .int:
            guard let raw = int(row["value"]), Int32(exactly: raw) != nil else { throw Issue.malformed }
            code = raw
            text = display(key, area: area, code: raw)
        case .flag:
            guard let enabled = flag(row["value"]) else { throw Issue.malformed }
            code = enabled ? 1 : 0
            text = enabled ? "开启" : "关闭"
        case .float: throw Issue.malformed
        }
        let raw = definition.kind == .flag ? (code == 1 ? "true" : "false") : String(code)
        if legacy {
            guard let text else { return (nil, "未识别的状态码", "原值 " + raw) }
            let caution = definition.evidence.caution.map { " · " + $0 } ?? ""
            return (ClimateValue(code: code, text: text), text, "原值 " + raw + caution)
        }
        guard let time, let eligible else { throw Issue.malformed }
        let quality: String
        if time <= 0 {
            quality = "MISSING"
        } else if let previous, time <= previous {
            quality = time == previous ? "DUPLICATE" : "REGRESSED"
        } else {
            quality = previous == nil ? "FIRST" : "ADVANCED"
            previous = time
        }
        let warning = ["MISSING": "无时间戳", "DUPLICATE": "时间戳重复", "REGRESSED": "时间戳回退"][quality]
        guard freshness == quality, eligible == (warning == nil && text != nil) else { throw Issue.malformed }
        guard let text, eligible else { return (nil, warning ?? "未识别的状态码", "原值 " + raw) }
        return (ClimateValue(code: code, text: text), text, nil)
    }
}
