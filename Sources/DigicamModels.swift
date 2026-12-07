import SwiftUI

enum CameraProfile: String, CaseIterable, Identifiable, Sendable {
    case raw = "RAW"
    case canon05 = "CANON '05"
    case sony06 = "SONY '06"

    var id: String { rawValue }

    var shortName: String {
        switch self {
        case .raw: return "RAW"
        case .canon05: return "CANON"
        case .sony06: return "SONY"
        }
    }

    var tintColor: Color? {
        switch self {
        case .raw: return nil
        case .canon05: return .orange
        case .sony06: return .cyan
        }
    }
}

enum SensorResolution: String, CaseIterable, Identifiable, Sendable {
    case mp5 = "5M"
    case mp12 = "12M"

    var id: String { rawValue }

    var longEdge: CGFloat {
        switch self {
        case .mp5: return 2592
        case .mp12: return 4032
        }
    }
}
