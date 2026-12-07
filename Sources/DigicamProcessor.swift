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
        resolution: SensorResolution,
        flashFired: Bool,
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

        let iso = extractISO(from: metadata)

        if profile != .raw {
            image = applyDigicamPhysics(
                to: image,
                profile: profile,
                resolution: resolution,
                flashFired: flashFired,
                iso: iso
            )
        } else if resolution == .mp5 {
            image = downscale(image, targetLongEdge: resolution.longEdge)
        }

        if dateStampEnabled {
            image = applyDateStamp(to: image, date: captureDate)
        }

        let extent = image.extent
        guard !extent.isEmpty, extent.width.isFinite, extent.height.isFinite else {
            return nil
        }

        let quality = profile == .raw ? 0.94 : 0.90
        guard let encoded = encodeHEICOrJPEG(
            image: image,
            extent: extent,
            metadata: metadata,
            profile: profile,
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
            thumbnail: thumb
        )
    }

    private func configureRawDecoder(
        _ rawFilter: CIRAWFilter,
        profile: CameraProfile,
        flashFired: Bool
    ) {
        // Отключаем Apple HDR local tone mapping, шумодав и AI-дорисовку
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
            rawFilter.boostAmount = 0.72
            rawFilter.boostShadowAmount = 0.78
            if rawFilter.isContrastSupported { rawFilter.contrastAmount = 0.25 }
            if rawFilter.isDetailSupported { rawFilter.detailAmount = 0.0 }
            if flashFired {
                rawFilter.exposure = 0.14
            }

        case .sony06:
            if rawFilter.isLensCorrectionSupported { rawFilter.isLensCorrectionEnabled = false }
            rawFilter.isGamutMappingEnabled = false
            rawFilter.boostAmount = 0.82
            rawFilter.boostShadowAmount = 0.68
            if rawFilter.isContrastSupported { rawFilter.contrastAmount = 0.35 }
            if rawFilter.isDetailSupported { rawFilter.detailAmount = 0.0 }
            if flashFired {
                rawFilter.exposure = 0.20
            }
        }
    }

    private func applyDigicamPhysics(
        to input: CIImage,
        profile: CameraProfile,
        resolution: SensorResolution,
        flashFired: Bool,
        iso: Double
    ) -> CIImage {
        var image = input

        // 1. Баланс белого и ксеноновая вспышка
        let temp = CIFilter.temperatureAndTint()
        temp.inputImage = image
        switch profile {
        case .canon05:
            if flashFired {
                temp.neutral = CIVector(x: 6400, y: 0)
                temp.targetNeutral = CIVector(x: 6450, y: 2)
            } else {
                temp.neutral = CIVector(x: 6500, y: 0)
                temp.targetNeutral = CIVector(x: 6000, y: 3)
            }
        case .sony06:
            if flashFired {
                temp.neutral = CIVector(x: 5800, y: 0)
                temp.targetNeutral = CIVector(x: 6900, y: -7)
            } else {
                temp.neutral = CIVector(x: 6200, y: 0)
                temp.targetNeutral = CIVector(x: 6750, y: -4)
            }
        case .raw:
            break
        }
        image = temp.outputImage ?? image

        // 2. Жёсткая CCD-кривая (убираем HDR, тени глубже, света клипуются)
        let curve = CIFilter.toneCurve()
        curve.inputImage = image
        let shadowDrop: CGFloat = flashFired ? 0.02 : 0.0
        switch profile {
        case .canon05:
            curve.point0 = CGPoint(x: 0.0, y: 0.0)
            curve.point1 = CGPoint(x: 0.18, y: max(0.08, 0.14 - shadowDrop))
            curve.point2 = CGPoint(x: 0.50, y: 0.53)
            curve.point3 = CGPoint(x: 0.82, y: 0.94)
            curve.point4 = CGPoint(x: 1.0, y: 1.0)
        case .sony06:
            curve.point0 = CGPoint(x: 0.0, y: 0.0)
            curve.point1 = CGPoint(x: 0.16, y: max(0.06, 0.11 - shadowDrop))
            curve.point2 = CGPoint(x: 0.48, y: 0.50)
            curve.point3 = CGPoint(x: 0.78, y: 0.93)
            curve.point4 = CGPoint(x: 1.0, y: 1.0)
        case .raw:
            break
        }
        image = curve.outputImage ?? image

        // 3. Цвет матрицы CCD
        let controls = CIFilter.colorControls()
        controls.inputImage = image
        switch profile {
        case .canon05:
            controls.saturation = 1.09
            controls.contrast = 1.04
            controls.brightness = 0.0
        case .sony06:
            controls.saturation = 1.12
            controls.contrast = 1.09
            controls.brightness = -0.01
        case .raw:
            break
        }
        image = controls.outputImage ?? image

        let matrix = CIFilter.colorMatrix()
        matrix.inputImage = image
        switch profile {
        case .canon05:
            matrix.rVector = CIVector(x: 1.03, y: 0.01, z: -0.02, w: 0)
            matrix.gVector = CIVector(x: -0.01, y: 1.00, z: 0.01, w: 0)
            matrix.bVector = CIVector(x: 0.00, y: 0.02, z: 0.96, w: 0)
        case .sony06:
            matrix.rVector = CIVector(x: 0.99, y: -0.01, z: 0.00, w: 0)
            matrix.gVector = CIVector(x: 0.00, y: 1.01, z: 0.02, w: 0)
            matrix.bVector = CIVector(x: -0.01, y: 0.02, z: 1.05, w: 0)
        case .raw:
            break
        }
        matrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        matrix.biasVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        image = matrix.outputImage ?? image

        // 4. Лёгкая оптическая хроматическая аберрация по углам
        image = applyChromaticAberration(to: image)

        // 5. Разрешение старой матрицы (5 МП или 12 МП)
        if resolution == .mp5 {
            image = downscale(image, targetLongEdge: resolution.longEdge)
        }

        // 6. Ореолы только вокруг ярких бликов и фонарей (Highlight Bloom)
        let baseBloom: Float = (profile == .sony06) ? 0.34 : 0.24
        let bloomIntensity = baseBloom + (flashFired ? 0.14 : 0.0)
        let bloomRadius: Float = (resolution == .mp5) ? 14.0 : 22.0
        image = applyHighlightBloom(to: image, radius: bloomRadius, intensity: bloomIntensity)

        // 7. Хрустящий контурный шарпенинг эпохи 2005 года
        let sharp = CIFilter.unsharpMask()
        sharp.inputImage = image
        sharp.radius = (resolution == .mp5) ? 1.05 : 1.5
        sharp.intensity = (profile == .sony06) ? 0.72 : 0.54
        image = sharp.outputImage ?? image

        // 8. Живой шум CCD по реальному ISO кадра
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
            .transformed(by: scaleAroundCenter(1.0018))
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
            .transformed(by: scaleAroundCenter(0.9982))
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

        // Выделяем только самые яркие участки (> ~74% яркости)
        let threshold = CIFilter.colorMatrix()
        threshold.inputImage = input
        threshold.rVector = CIVector(x: 3.8, y: 0, z: 0, w: 0)
        threshold.gVector = CIVector(x: 0, y: 3.8, z: 0, w: 0)
        threshold.bVector = CIVector(x: 0, y: 0, z: 3.8, w: 0)
        threshold.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        threshold.biasVector = CIVector(x: -2.8, y: -2.8, z: -2.8, w: 0)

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

        // Масштабируем амплитуду шума пропорционально реальному ISO сенсора
        let normalizedISO = min(max((iso - 60.0) / 1400.0, 0.0), 1.0)
        let baseAmp: CGFloat = (profile == .sony06) ? 0.14 : 0.11
        let amp = baseAmp + CGFloat(normalizedISO) * 0.28

        let noisePatch = rawNoise.cropped(to: extent.insetBy(dx: -8, dy: -8))
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = noisePatch
        blur.radius = (resolution == .mp5) ? 0.6 : 0.9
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
        let fontSize = max(24.0, shortSide * 0.028)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "dd MM ''yy"
        let text = formatter.string(from: date)

        let font = UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .bold)
        let shadow = NSShadow()
        shadow.shadowColor = UIColor(red: 1.0, green: 0.22, blue: 0.0, alpha: 0.90)
        shadow.shadowBlurRadius = fontSize * 0.25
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

    private func extractISO(from metadata: [String: Any]) -> Double {
        if let exif = metadata[kCGImagePropertyExifDictionary as String] as? [String: Any],
           let ratings = exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber],
           let first = ratings.first {
            return first.doubleValue
        }
        return 100.0
    }

    private func encodeHEICOrJPEG(
        image: CIImage,
        extent: CGRect,
        metadata: [String: Any],
        profile: CameraProfile,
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

        if var exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any] {
            exif[kCGImagePropertyExifPixelXDimension as String] = Int(extent.width)
            exif[kCGImagePropertyExifPixelYDimension as String] = Int(extent.height)
            props[kCGImagePropertyExifDictionary as String] = exif
        }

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
