import Foundation

public enum KiaDiagnostic: String, Codable, CaseIterable, Sendable, Identifiable {
    case dtcAAF
    case dtcABSESC
    case dtcACU
    case dtcAT
    case dtcBMS
    case dtcECS
    case dtcECU
    case dtcEPB
    case dtcEPS
    case dtcHCU
    case dtcLDC
    case dtcLDWS
    case dtcMCU
    case dtcMOTOR
    case dtcSCC
    case dtcTPMS
    case dtcVMCU

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .dtcAAF: "智能空气流入控制器"
        case .dtcABSESC: "防抱死制动系统/电子稳定控制系统"
        case .dtcACU: "安全气囊"
        case .dtcAT: "自动变速器"
        case .dtcBMS: "电池管理系统"
        case .dtcECS: "电控悬架系统"
        case .dtcECU: "电控单元"
        case .dtcEPB: "电控驻车制动系统"
        case .dtcEPS: "电动动力转向系统"
        case .dtcHCU: "混动控制系统"
        case .dtcLDC: "低压直流转换系统"
        case .dtcLDWS: "车道偏离警告系统"
        case .dtcMCU: "微控单元"
        case .dtcMOTOR: "发动机"
        case .dtcSCC: "智能巡航系统"
        case .dtcTPMS: "胎压监控系统"
        case .dtcVMCU: "车辆控制单元"
        }
    }

    static func faults(_ value: KiaJSONValue?) -> [Self]? {
        guard let fields = value?.objectValue else { return nil }
        let reported = allCases.filter { if case .integer = fields[$0.rawValue] { true } else { false } }
        guard !reported.isEmpty else { return nil }
        return reported.filter { if case .integer(1) = fields[$0.rawValue] { true } else { false } }
    }
}
