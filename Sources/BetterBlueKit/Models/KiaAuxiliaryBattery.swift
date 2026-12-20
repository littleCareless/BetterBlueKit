import Foundation

/// China status.battery. The raw byte and reference fields never imply a control rejection.
public struct KiaAuxiliaryBattery: Codable, Hashable, Sendable {
    public let batSoc: UInt8?
    public let batState: Int?
    public let powerAutoCutMode: Int?
    public let sjbDeliveryMode: Int?
    public let batWarning: Int?
    public let batAlert: Int?

    init?(_ field: KiaJSONValue?) {
        guard let battery = field?.objectValue else { return nil }
        let reference = battery["batSignalReferenceValue"]?.objectValue
        batSoc = battery["batSoc"]?.stringValue.flatMap(UInt8.init)
        batState = battery["batState"]?.stringValue.flatMap(Int.init)
        powerAutoCutMode = battery["powerAutoCutMode"]?.stringValue.flatMap(Int.init)
        sjbDeliveryMode = battery["sjbDeliveryMode"]?.stringValue.flatMap(Int.init)
        batWarning = reference?["batWarning"]?.stringValue.flatMap(Int.init)
        batAlert = reference?["batAlert"]?.stringValue.flatMap(Int.init)
        guard batSoc != nil || batState != nil || powerAutoCutMode != nil ||
              sjbDeliveryMode != nil || batWarning != nil || batAlert != nil else { return nil }
    }
}
