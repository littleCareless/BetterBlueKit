import Foundation
import Testing
@testable import BetterBlueKit

@MainActor
struct KiaInstantClimateTests {
    @Test func temperatureAndDefrost() throws {
        var options = ClimateOptions(preferredUnits: .celsius)
        options.duration = 5
        for (mode, hex, value) in [(ClimateOptions.KiaExtreme?.none, "10H", "22"), (.low, "01H", "Low"), (.high, "FEH", "High")] {
            options.kiaExtreme = mode
            for front in [true, false] {
                for rear in [true, false] {
                    options.defrost = front
                    options.rearDefrostEnabled = rear
                    let regular = KiaChinaAPIClient.engineBody(start: true, opts: options, ccs2: false)
                    let fields = try #require(regular["options"] as? [String: Any])
                    #expect(regular["tempCode"] as? String == hex)
                    #expect(fields["defrost"] as? Bool == front)
                    #expect(fields["heating1"] as? Int == (rear ? 1 : 0))
                    #expect(fields["igniOnDuration"] as? Int == 5)
                    let ccs = KiaChinaAPIClient.engineBody(start: true, opts: options, ccs2: true)
                    #expect(ccs["hvacTemp"] as? String == value)
                    #expect(ccs["windshieldFrontDefogState"] as? Bool == front)
                    #expect(ccs["heating1"] as? Int == (rear ? 1 : 0))
                    #expect(ccs["ignitionDuration"] as? Int == 5)
                }
            }
        }
    }

    @Test func engineOnlyAndStop() {
        var options = ClimateOptions(preferredUnits: .celsius)
        options.climate = false
        for ccs2 in [true, false] {
            let body = KiaChinaAPIClient.engineBody(start: true, opts: options, ccs2: ccs2)
            let fields = body["options"] as? [String: Any] ?? body
            #expect(fields[ccs2 ? "hvacCtrl" : "airCtrl"] as? Int == 0)
            let stop = KiaChinaAPIClient.engineBody(start: false, opts: options, ccs2: ccs2)
            #expect(stop[ccs2 ? "command" : "action"] as? String == "stop")
            #expect(stop.count == 1)
        }
    }
}

extension KiaInstantClimateTests {
    @Test func scenesUseOneEnginePayload() throws {
        for (scene, code, minutes) in [(KiaClimateScene.cool, "01H", 10), (.comfort, "10H", 5),
                                       (.heat, "FEH", 10), (.frost, "FEH", 10)] {
            for rear in [false, true] {
                let options = scene.options(rearHeating: rear)
                let body = KiaChinaAPIClient.engineBody(start: true, opts: options, ccs2: false)
                let fields = try #require(body["options"] as? [String: Any])
                #expect(body["action"] as? String == "start")
                #expect(body["tempCode"] as? String == code)
                #expect(fields["airCtrl"] as? Int == 1)
                #expect(fields["igniOnDuration"] as? Int == minutes)
                #expect(fields["defrost"] as? Bool == (scene == .frost))
                #expect(fields["heating1"] as? Int == (scene == .frost && rear ? 1 : 0))
            }
        }
    }
}

extension KiaInstantClimateTests {
    @Test func storedSceneRoundTripAndEngineOnly() throws {
        for scene in KiaClimateScene.allCases {
            let options = scene.options(rearHeating: true)
            let restored = try JSONDecoder().decode(ClimateOptions.self, from: JSONEncoder().encode(options))
            #expect(options == restored)
            #expect(restored.kiaSceneSummary == options.kiaSceneSummary)
        }
        var legacy = ClimateOptions(preferredUnits: .fahrenheit)
        #expect(legacy.kiaSceneLevel == .celsius(22))
        legacy.climate = false
        legacy.defrost = true
        legacy.rearDefrostEnabled = true
        let body = KiaChinaAPIClient.engineBody(start: true, opts: legacy, ccs2: false)
        let fields = try #require(body["options"] as? [String: Any])
        #expect(fields["airCtrl"] as? Int == 0)
        #expect(fields["defrost"] as? Bool == false)
        #expect(fields["heating1"] as? Int == 0)
    }
}
