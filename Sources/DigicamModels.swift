import SwiftUI

enum CameraProfile: String, CaseIterable, Identifiable, Sendable {
    case raw = "RAW"
    case canon05 = "Canon '05"
    case sony06 = "Sony '06"

    var id: String { rawValue }

    var shortHint: String {
        switch self {
        case .raw:
            return "Чистый кадр с матрицы без цифровой обработки"
        case .canon05:
            return "Тёплая палитра и мягкий контраст камер середины 2000-х"
        case .sony06:
            return "Прохладный баланс, плотный контраст и сочная вспышка"
        }
    }

    var detailedDescription: String {
        switch self {
        case .raw:
            return "Честный снимок напрямую с сенсора без алгоритмов сглаживания, HDR и цветокоррекции. Максимально нейтральная и естественная отправная точка."
        case .canon05:
            return "Аутентичная передача цветов в духе классических компактных камер: тёплые оттенки кожи, мягкие света и выразительная глубина кадра."
        case .sony06:
            return "Характер вечерней и ночной съёмки: прохладный баланс белого, глубокие тени, живое зерно при недостатке света и акцентированная вспышка."
        }
    }
}

enum FocalLengthPreset: Int, CaseIterable, Identifiable, Sendable {
    case mm26 = 26
    case mm35 = 35
    case mm50 = 50
    case mm70 = 70

    var id: Int { rawValue }

    var zoomFactor: CGFloat {
        CGFloat(rawValue) / 26.0
    }

    var fullLabel: String {
        "\(rawValue)mm"
    }
}

enum SensorResolution: String, CaseIterable, Identifiable, Sendable {
    case mp2 = "2 MP"
    case mp5 = "5 MP"
    case mp12 = "12 MP"

    var id: String { rawValue }

    var longEdge: CGFloat {
        switch self {
        case .mp2: return 1600
        case .mp5: return 2592
        case .mp12: return 4032
        }
    }

    var menuTitle: String {
        switch self {
        case .mp2: return "2 MP (ранняя цифра)"
        case .mp5: return "5 MP (классика)"
        case .mp12: return "12 MP (максимум)"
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
