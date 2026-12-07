import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import UIKit
import UniformTypeIdentifiers

struct DigicamRenderResult {
    let data: Data
    let isHEIC: Bool
    let previewImage: UIImage?
    let thumbnail: UIImage?
    let iso: Int?
    let shutterText: String?
}

final class DigicamProcessor: Sendable {
    private let ciContext = CIContext(options: [
        .cacheIntermediates: false,
        .useSoftwareRenderer: false
    ])
    private let displayP3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

    func warmUp() {
        _ = ciContext.workingColorSpace
    }

    func process(
        dngData: Data,
        metadata: [String: Any],
        profile: CameraProfile,
        focalLength: FocalLengthPreset,
        resolution: SensorResolution,
        flashFired: Bool,
        softLens: Bool,
        dateStampEnabled: Bool,
        captureDate: Date
    ) -> DigicamRenderResult? {
        guard let rawFilter = CIRAWFilter(imageData: dngData, identifierHint: UTType.dng.identifier) else {
            return nil
        }

        configureRawDecoder(rawFilter, profile: profile, flashFired: flashFired)

        guard var image = rawFilter.outputImage else {
            return nil
        }

        let summary = extractExifSummary(from: metadata)
        let isoValue = Double(summary.iso ?? 100)

        if focalLength.zoomFactor > 1.01 {
            image = cropToFocalLength(image, zoomFactor: focalLength.zoomFactor)
        }

        if profile != .raw {
            image = applyDigicamPhysics(
                to: image,
                profile: profile,
                resolution: resolution,
                flashFired: flashFired,
                softLens: softLens,
                iso: isoValue
            )
        } else if resolution != .mp12 {
            image = downscale(image, targetLongEdge: resolution.longEdge)
        }

        if dateStampEnabled {
            image = applyDateStamp(to: image, date: captureDate)
        }

        let extent = image.extent
        guard !extent.isEmpty, extent.width.isFinite, extent.height.isFinite else {
            return nil
        }

        let quality = (profile == .raw) ? 0.94 : 0.91
        guard let encoded = encodeHEICOrJPEG(
            image: image,
            extent: extent,
            metadata: metadata,
            profile: profile,
            focalLength: focalLength,
            quality: quality
        ) else {
            return nil
        }

        let preview = UIImage(data: encoded.data)
        let thumb = preview?.preparingThumbnail(of: CGSize(width: 240, height: 240))
        return DigicamRenderResult(
            data: encoded.data,
            isHEIC: encoded.isHEIC,
            previewImage: preview,
            thumbnail: thumb,
            iso: summary.iso,
            shutterText: summary.shutterText
        )
    }

    private func configureRawDecoder(
        _ rawFilter: CIRAWFilter,
        profile: CameraProfile,
        flashFired: Bool
    ) {
        if rawFilter.isLocalToneMapSupported { rawFilter.localToneMapAmount = 0.0 }
        if rawFilter.isLuminanceNoiseReductionSupported { rawFilter.luminanceNoiseReductionAmount = 0.0 }
        if rawFilter.isColorNoiseReductionSupported { rawFilter.colorNoiseReductionAmount = 0.0 }
        if rawFilter.isSharpnessSupported { rawFilter.sharpnessAmount = 0.0 }
        if rawFilter.isMoireReductionSupported { rawFilter.moireReductionAmount = 0.0 }
        rawFilter.extendedDynamicRangeAmount = 0.0

        switch profile {
        case .raw:
            if rawFilter.isContrastSupported { rawFilter.contrastAmount = 0.0 }
            if rawFilter.isDetailSupported { rawFilter.detailAmount = 0.0 }

        case .canon05:
            if rawFilter.isLensCorrectionSupported { rawFilter.isLensCorrectionEnabled = false }
            rawFilter.isGamutMappingEnabled = false
            rawFilter.boostAmount = 0.48
            rawFilter.boostShadowAmount = 0.56
            if rawFilter.isContrastSupported { rawFilter.contrastAmount = 0.10 }
            if rawFilter.isDetailSupported { rawFilter.detailAmount = 0.0 }
            rawFilter.exposure = flashFired ? 0.04 : -0.06

        case .sony06:
            if rawFilter.isLensCorrectionSupported { rawFilter.isLensCorrectionEnabled = false }
            rawFilter.isGamutMappingEnabled = false
            rawFilter.boostAmount = 0.52
            rawFilter.boostShadowAmount = 0.48
            if rawFilter.isContrastSupported { rawFilter.contrastAmount = 0.14 }
            if rawFilter.isDetailSupported { rawFilter.detailAmount = 0.0 }
            rawFilter.exposure = flashFired ? 0.06 : -0.08
        }
    }

    private func cropToFocalLength(_ image: CIImage, zoomFactor: CGFloat) -> CIImage {
        let extent = image.extent
        let cropW = extent.width / zoomFactor
        let cropH = extent.height / zoomFactor
        let rect = CGRect(
            x: extent.midX - cropW / 2.0,
            y: extent.midY - cropH / 2.0,
            width: cropW,
            height: cropH
        )
        return image
            .cropped(to: rect)
            .transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
    }

    private func applyDigicamPhysics(
        to input: CIImage,
        profile: CameraProfile,
        resolution: SensorResolution,
        flashFired: Bool,
        softLens: Bool,
        iso: Double
    ) -> CIImage {
        var image = input

        // 1. Характер белого и ксеноновой вспышки
        let temp = CIFilter.temperatureAndTint()
        temp.inputImage = image
        switch profile {
        case .canon05:
            if flashFired {
                temp.neutral = CIVector(x: 6350, y: 0)
                temp.targetNeutral = CIVector(x: 6200, y: 2)
            } else {
                temp.neutral = CIVector(x: 6500, y: 0)
                temp.targetNeutral = CIVector(x: 6150, y: 2)
            }
        case .sony06:
            if flashFired {
                temp.neutral = CIVector(x: 5850, y: 0)
                temp.targetNeutral = CIVector(x: 6850, y: -6)
            } else {
                temp.neutral = CIVector(x: 6300, y: 0)
                temp.targetNeutral = CIVector(x: 6650, y: -3)
            }
        case .raw:
            break
        }
        image = temp.outputImage ?? image

        // 2. Органичная CCD-кривая без пересвета пасмурного неба
        let curve = CIFilter.toneCurve()
        curve.inputImage = image
        let flashShadowDrop: CGFloat = flashFired ? 0.015 : 0.0
        switch profile {
        case .canon05:
            curve.point0 = CGPoint(x: 0.0, y: 0.008)
            curve.point1 = CGPoint(x: 0.18, y: max(0.10, 0.155 - flashShadowDrop))
            curve.point2 = CGPoint(x: 0.50, y: 0.505)
            curve.point3 = CGPoint(x: 0.80, y: 0.825)
            curve.point4 = CGPoint(x: 1.0, y: 0.995)
        case .sony06:
            curve.point0 = CGPoint(x: 0.0, y: 0.004)
            curve.point1 = CGPoint(x: 0.18, y: max(0.08, 0.142 - flashShadowDrop))
            curve.point2 = CGPoint(x: 0.50, y: 0.495)
            curve.point3 = CGPoint(x: 0.80, y: 0.820)
            curve.point4 = CGPoint(x: 1.0, y: 1.00)
        case .raw:
            break
        }
        image = curve.outputImage ?? image

        // 3. Цветопередача сенсора
        let controls = CIFilter.colorControls()
        controls.inputImage = image
        switch profile {
        case .canon05:
            controls.saturation = 1.06
            controls.contrast = 1.02
            controls.brightness = 0.0
        case .sony06:
            controls.saturation = 1.08
            controls.contrast = 1.05
            controls.brightness = -0.005
        case .raw:
            break
        }
        image = controls.outputImage ?? image

        let matrix = CIFilter.colorMatrix()
        matrix.inputImage = image
        switch profile {
        case .canon05:
            matrix.rVector = CIVector(x: 1.025, y: 0.012, z: -0.018, w: 0)
            matrix.gVector = CIVector(x: -0.008, y: 0.985, z: 0.012, w: 0)
            matrix.bVector = CIVector(x: 0.0, y: 0.015, z: 0.965, w: 0)
        case .sony06:
            matrix.rVector = CIVector(x: 0.995, y: -0.010, z: 0.0, w: 0)
            matrix.gVector = CIVector(x: 0.0, y: 0.995, z: 0.018, w: 0)
            matrix.bVector = CIVector(x: -0.008, y: 0.018, z: 1.035, w: 0)
        case .raw:
            break
        }
        matrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        matrix.biasVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        image = matrix.outputImage ?? image

        // 4. Лёгкая оптическая хроматическая аберрация
        image = applyChromaticAberration(to: image)

        // 5. Разрешение (2 MP / 5 MP / 12 MP)
        if resolution != .mp12 {
            image = downscale(image, targetLongEdge: resolution.longEdge)
        }

        // 6. Ореолы вокруг ярких источников и бликов
        let baseBloom: Float = (profile == .sony06) ? 0.28 : 0.20
        let softBonus: Float = softLens ? 0.18 : 0.0
        let bloomIntensity = baseBloom + (flashFired ? 0.14 : 0.0) + softBonus
        let baseRadius: Float
        switch resolution {
        case .mp2: baseRadius = 9.0
        case .mp5: baseRadius = 13.0
        case .mp12: baseRadius = 20.0
        }
        let bloomRadius = baseRadius * (softLens ? 1.35 : 1.0)
        image = applyHighlightBloom(to: image, radius: bloomRadius, intensity: bloomIntensity)

        // 7. Опциональная мягкая оптика: деликатная виньетка по краям
        if softLens {
            let vignette = CIFilter.vignette()
            vignette.inputImage = image
            vignette.intensity = 0.45
            vignette.radius = 1.6
            image = vignette.outputImage ?? image
        }

        // 8. Характерный цифровой шарпенинг
        let sharp = CIFilter.unsharpMask()
        sharp.inputImage = image
        switch resolution {
        case .mp2: sharp.radius = 0.8
        case .mp5: sharp.radius = 0.95
        case .mp12: sharp.radius = 1.35
        }
        let baseSharp: Float = (profile == .sony06) ? 0.56 : 0.44
        sharp.intensity = softLens ? baseSharp * 0.78 : baseSharp
        image = sharp.outputImage ?? image

        // 9. Живой шум по реальному ISO
        image = applySensorNoise(to: image, iso: iso, profile: profile, resolution: resolution)

        return image
    }

    private func downscale(_ image: CIImage, targetLongEdge: CGFloat) -> CIImage {
        let extent = image.extent
        let currentLong = max(extent.width, extent.height)
        guard currentLong > targetLongEdge, currentLong > 0 else { return image }

        let scale = CIFilter.lanczosScaleTransform()
        scale.inputImage = image
        scale.scale = Float(targetLongEdge / currentLong)
        scale.aspectRatio = 1.0
        return scale.outputImage ?? image
    }

    private func applyChromaticAberration(to input: CIImage) -> CIImage {
        let extent = input.extent
        let clamp = CIFilter.colorClamp()
        clamp.inputImage = input
        clamp.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
        clamp.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)
        let clamped = clamp.outputImage ?? input

        let cx = extent.midX
        let cy = extent.midY

        func scaleAroundCenter(_ factor: CGFloat) -> CGAffineTransform {
            CGAffineTransform(translationX: cx, y: cy)
                .scaledBy(x: factor, y: factor)
                .translatedBy(x: -cx, y: -cy)
        }

        let rMat = CIFilter.colorMatrix()
        rMat.inputImage = clamped
        rMat.rVector = CIVector(x: 1, y: 0, z: 0, w: 0)
        rMat.gVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        rMat.bVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        rMat.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        let red = (rMat.outputImage ?? clamped)
            .clampedToExtent()
            .transformed(by: scaleAroundCenter(1.0014))
            .cropped(to: extent)

        let gMat = CIFilter.colorMatrix()
        gMat.inputImage = clamped
        gMat.rVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        gMat.gVector = CIVector(x: 0, y: 1, z: 0, w: 0)
        gMat.bVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        gMat.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        let green = (gMat.outputImage ?? clamped).cropped(to: extent)

        let bMat = CIFilter.colorMatrix()
        bMat.inputImage = clamped
        bMat.rVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        bMat.gVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        bMat.bVector = CIVector(x: 0, y: 0, z: 1, w: 0)
        bMat.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        let blue = (bMat.outputImage ?? clamped)
            .clampedToExtent()
            .transformed(by: scaleAroundCenter(0.9986))
            .cropped(to: extent)

        let rgMax = CIFilter.maximumCompositing()
        rgMax.inputImage = red
        rgMax.backgroundImage = green
        guard let rg = rgMax.outputImage else { return input }

        let rgbMax = CIFilter.maximumCompositing()
        rgbMax.inputImage = rg
        rgbMax.backgroundImage = blue
        return rgbMax.outputImage ?? input
    }

    private func applyHighlightBloom(to input: CIImage, radius: Float, intensity: Float) -> CIImage {
        let extent = input.extent

        let threshold = CIFilter.colorMatrix()
        threshold.inputImage = input
        threshold.rVector = CIVector(x: 9.0, y: 0, z: 0, w: 0)
        threshold.gVector = CIVector(x: 0, y: 9.0, z: 0, w: 0)
        threshold.bVector = CIVector(x: 0, y: 0, z: 9.0, w: 0)
        threshold.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        threshold.biasVector = CIVector(x: -8.1, y: -8.1, z: -8.1, w: 0)

        let clamp = CIFilter.colorClamp()
        clamp.inputImage = threshold.outputImage
        clamp.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
        clamp.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)

        guard let highlights = clamp.outputImage else { return input }

        let blur = CIFilter.gaussianBlur()
        blur.inputImage = highlights.clampedToExtent()
        blur.radius = radius
        guard let blurred = blur.outputImage?.cropped(to: extent) else { return input }

        let scaleGlow = CIFilter.colorMatrix()
        scaleGlow.inputImage = blurred
        let k = CGFloat(intensity)
        scaleGlow.rVector = CIVector(x: k, y: 0, z: 0, w: 0)
        scaleGlow.gVector = CIVector(x: 0, y: k, z: 0, w: 0)
        scaleGlow.bVector = CIVector(x: 0, y: 0, z: k, w: 0)
        scaleGlow.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)

        let screen = CIFilter.screenBlendMode()
        screen.inputImage = scaleGlow.outputImage
        screen.backgroundImage = input
        return screen.outputImage?.cropped(to: extent) ?? input
    }

    private func applySensorNoise(
        to input: CIImage,
        iso: Double,
        profile: CameraProfile,
        resolution: SensorResolution
    ) -> CIImage {
        let extent = input.extent
        guard let rawNoise = CIFilter.randomGenerator().outputImage else { return input }

        let normalizedISO = min(max((iso - 120.0) / 1400.0, 0.0), 1.0)
        let baseAmp: CGFloat = (profile == .sony06) ? 0.032 : 0.024
        let amp = baseAmp + CGFloat(normalizedISO) * 0.24

        let noisePatch = rawNoise.cropped(to: extent.insetBy(dx: -8, dy: -8))
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = noisePatch
        switch resolution {
        case .mp2: blur.radius = 0.45
        case .mp5: blur.radius = 0.55
        case .mp12: blur.radius = 0.85
        }
        guard let softNoise = blur.outputImage?.cropped(to: extent) else { return input }

        let centerNoise = CIFilter.colorMatrix()
        centerNoise.inputImage = softNoise
        let bias = 0.5 * (1.0 - amp)
        centerNoise.rVector = CIVector(x: amp, y: 0, z: 0, w: 0)
        centerNoise.gVector = CIVector(x: 0, y: amp, z: 0, w: 0)
        centerNoise.bVector = CIVector(x: 0, y: 0, z: amp, w: 0)
        centerNoise.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        centerNoise.biasVector = CIVector(x: bias, y: bias, z: bias, w: 0)

        let blend = CIFilter.softLightBlendMode()
        blend.inputImage = centerNoise.outputImage
        blend.backgroundImage = input
        return blend.outputImage?.cropped(to: extent) ?? input
    }

    private func applyDateStamp(to input: CIImage, date: Date) -> CIImage {
        let extent = input.extent
        let shortSide = min(extent.width, extent.height)
        let fontSize = max(20.0, shortSide * 0.028)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "dd MM ''yy"
        let text = formatter.string(from: date)

        let font = UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .bold)
        let shadow = NSShadow()
        shadow.shadowColor = UIColor(red: 1.0, green: 0.22, blue: 0.0, alpha: 0.90)
        shadow.shadowBlurRadius = fontSize * 0.24
        shadow.shadowOffset = .zero

        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor(red: 1.0, green: 0.45, blue: 0.08, alpha: 0.94),
            .shadow: shadow
        ]

        let textSize = (text as NSString).size(withAttributes: attrs)
        let pad = ceil(fontSize * 0.45)
        let boxSize = CGSize(width: ceil(textSize.width + pad * 2), height: ceil(textSize.height + pad * 2))

        let rendererFormat = UIGraphicsImageRendererFormat()
        rendererFormat.scale = 1.0
        rendererFormat.opaque = false

        let stampImage = UIGraphicsImageRenderer(size: boxSize, format: rendererFormat).image { _ in
            (text as NSString).draw(at: CGPoint(x: pad, y: pad), withAttributes: attrs)
        }

        guard let stampCI = CIImage(image: stampImage) else { return input }

        let marginX = shortSide * 0.04
        let marginY = shortSide * 0.032
        let tx = extent.maxX - boxSize.width - marginX
        let ty = extent.minY + marginY

        let positionedStamp = stampCI.transformed(by: CGAffineTransform(translationX: tx, y: ty))
        return positionedStamp.composited(over: input).cropped(to: extent)
    }

    private func extractExifSummary(from metadata: [String: Any]) -> (iso: Int?, shutterText: String?) {
        guard let exif = metadata[kCGImagePropertyExifDictionary as String] as? [String: Any] else {
            return (nil, nil)
        }
        let iso = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first?.intValue

        var shutterText: String?
        if let exp = (exif[kCGImagePropertyExifExposureTime as String] as? NSNumber)?.doubleValue, exp > 0 {
            if exp < 0.5 {
                shutterText = "1/\(max(1, Int(round(1.0 / exp))))s"
            } else {
                shutterText = String(format: "%.1fs", exp)
            }
        }
        return (iso, shutterText)
    }

    private func encodeHEICOrJPEG(
        image: CIImage,
        extent: CGRect,
        metadata: [String: Any],
        profile: CameraProfile,
        focalLength: FocalLengthPreset,
        quality: Double
    ) -> (data: Data, isHEIC: Bool)? {
        guard let cgImage = ciContext.createCGImage(image, from: extent, format: .RGBA8, colorSpace: displayP3) else {
            return nil
        }

        var props = metadata
        props.removeValue(forKey: kCGImagePropertyDNGDictionary as String)
        props[kCGImagePropertyOrientation as String] = 1
        props[kCGImagePropertyPixelWidth as String] = Int(extent.width)
        props[kCGImagePropertyPixelHeight as String] = Int(extent.height)
        props[kCGImageDestinationLossyCompressionQuality as String] = quality

        if var tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = 1
            tiff[kCGImagePropertyTIFFSoftware as String] = "RawCam (\(profile.rawValue))"
            props[kCGImagePropertyTIFFDictionary as String] = tiff
        }

        var exif = (props[kCGImagePropertyExifDictionary as String] as? [String: Any]) ?? [:]
        exif[kCGImagePropertyExifPixelXDimension as String] = Int(extent.width)
        exif[kCGImagePropertyExifPixelYDimension as String] = Int(extent.height)
        exif[kCGImagePropertyExifFocalLenIn35mmFilm as String] = focalLength.rawValue
        props[kCGImagePropertyExifDictionary as String] = exif

        let heicData = NSMutableData()
        if let dest = CGImageDestinationCreateWithData(heicData, UTType.heic.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
            if CGImageDestinationFinalize(dest) {
                return (heicData as Data, true)
            }
        }

        let jpegData = NSMutableData()
        if let dest = CGImageDestinationCreateWithData(jpegData, UTType.jpeg.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
            if CGImageDestinationFinalize(dest) {
                return (jpegData as Data, false)
            }
        }

        return nil
    }
}
