import SwiftUI

enum CameraProfile: String, CaseIterable, Identifiable, Sendable {
    case raw = "RAW"
    case canon05 = "Canon '05"
    case sony06 = "Sony '06"

    var id: String { rawValue }
}

enum FocalLengthPreset: Int, CaseIterable, Identifiable, Sendable {
    case mm26 = 26
    case mm35 = 35
    case mm50 = 50
    case mm70 = 70

    var id: Int { rawValue }

    // Основная камера iPhone 17 имеет эквивалент 26 мм
    var zoomFactor: CGFloat {
        CGFloat(rawValue) / 26.0
    }

    var shortLabel: String {
        "\(rawValue)"
    }

    var fullLabel: String {
        "\(rawValue)mm"
    }
}

enum SensorResolution: String, CaseIterable, Identifiable, Sendable {
    case mp5 = "5 MP"
    case mp12 = "12 MP"

    var id: String { rawValue }

    var longEdge: CGFloat {
        switch self {
        case .mp5: return 2592
        case .mp12: return 4032
        }
    }
}

struct GalleryItem: Identifiable, Equatable {
    let id: String
    var localIdentifier: String?
    var image: UIImage?
    var thumbnail: UIImage?
    let profileName: String
    let focalLengthMM: Int
    let iso: Int?
    let shutterText: String?
    let flashFired: Bool
    let date: Date
    let hasDNG: Bool

    static func == (lhs: GalleryItem, rhs: GalleryItem) -> Bool {
        lhs.id == rhs.id && lhs.localIdentifier == rhs.localIdentifier
    }
}
