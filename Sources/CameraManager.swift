import AVFoundation
import CoreImage
import ImageIO
import Photos
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
final class CameraManager: NSObject, ObservableObject {
    @Published var isFlashOn: Bool = false
    @Published var isCapturing: Bool = false
    @Published var isSessionRunning: Bool = false
    @Published var permissionDenied: Bool = false
    @Published var lastImage: UIImage?
    @Published var lastThumbnail: UIImage?
    @Published var focusPoint: CGPoint?
    @Published var statusMessage: String?

    nonisolated let session = AVCaptureSession()

    private nonisolated let sessionQueue = DispatchQueue(label: "com.rawcam.session", qos: .userInitiated)
    private nonisolated let processingQueue = DispatchQueue(label: "com.rawcam.process", qos: .userInitiated)
    private nonisolated let photoOutput = AVCapturePhotoOutput()
    private nonisolated let ciContext = CIContext(options: [
        .cacheIntermediates: false,
        .useSoftwareRenderer: false
    ])
    private nonisolated let displayP3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

    // Хранится и обновляется только на sessionQueue
    private nonisolated(unsafe) var activeDelegates: [Int64: RawCaptureDelegate] = [:]

    private var videoDevice: AVCaptureDevice?
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var previewAngleObservation: NSKeyValueObservation?
    private var captureAngleObservation: NSKeyValueObservation?
    private weak var previewLayer: AVCaptureVideoPreviewLayer?
    private var isConfigured = false
    private var focusHideTask: Task<Void, Never>?

    func setup(previewLayer: AVCaptureVideoPreviewLayer) {
        self.previewLayer = previewLayer
        guard !isConfigured else {
            attachRotationCoordinator(to: previewLayer)
            startSession()
            return
        }

        let status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized:
            configureAndStart(previewLayer: previewLayer)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if granted {
                        self.configureAndStart(previewLayer: previewLayer)
                    } else {
                        self.permissionDenied = true
                    }
                }
            }
        default:
            permissionDenied = true
        }
    }

    private func configureAndStart(previewLayer: AVCaptureVideoPreviewLayer) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { _ in }

        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.session.beginConfiguration()
            self.session.sessionPreset = .photo

            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                  let input = try? AVCaptureDeviceInput(device: device),
                  self.session.canAddInput(input) else {
                self.session.commitConfiguration()
                DispatchQueue.main.async {
                    self.showStatus("Основная камера недоступна")
                }
                return
            }
            self.session.addInput(input)

            guard self.session.canAddOutput(self.photoOutput) else {
                self.session.commitConfiguration()
                return
            }
            self.session.addOutput(self.photoOutput)
            self.photoOutput.maxPhotoQualityPrioritization = .speed
            if self.photoOutput.isResponsiveCaptureSupported {
                self.photoOutput.isResponsiveCaptureEnabled = true
            }

            self.session.commitConfiguration()

            if !self.session.isRunning {
                self.session.startRunning()
            }

            let running = self.session.isRunning
            DispatchQueue.main.async {
                self.videoDevice = device
                self.isConfigured = true
                self.isSessionRunning = running
                self.attachRotationCoordinator(to: previewLayer)
            }

            // Лёгкий прогрев GPU-контекста для быстрого первого кадра
            self.processingQueue.async {
                _ = self.ciContext.workingColorSpace
            }
        }
    }

    private func attachRotationCoordinator(to previewLayer: AVCaptureVideoPreviewLayer) {
        guard let device = videoDevice else { return }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
        self.rotationCoordinator = coordinator

        applyPreviewAngle(coordinator.videoRotationAngleForHorizonLevelPreview, to: previewLayer)
        applyCaptureAngle(coordinator.videoRotationAngleForHorizonLevelCapture)

        previewAngleObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.new]) { [weak self, weak previewLayer] _, change in
            guard let angle = change.newValue, let previewLayer else { return }
            DispatchQueue.main.async {
                self?.applyPreviewAngle(angle, to: previewLayer)
            }
        }

        captureAngleObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.new]) { [weak self] _, change in
            guard let angle = change.newValue else { return }
            DispatchQueue.main.async {
                self?.applyCaptureAngle(angle)
            }
        }
    }

    private func applyPreviewAngle(_ angle: CGFloat, to layer: AVCaptureVideoPreviewLayer) {
        if let connection = layer.connection, connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }
    }

    private func applyCaptureAngle(_ angle: CGFloat) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if let connection = self.photoOutput.connection(with: .video),
               connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
        }
    }

    func startSession() {
        guard isConfigured else { return }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if !self.session.isRunning {
                self.session.startRunning()
            }
            let running = self.session.isRunning
            DispatchQueue.main.async {
                self.isSessionRunning = running
            }
        }
    }

    func stopSession() {
        guard isConfigured else { return }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
            DispatchQueue.main.async {
                self.isSessionRunning = false
            }
        }
    }

    func focus(at layerPoint: CGPoint) {
        guard let previewLayer, let device = videoDevice else { return }
        let devicePoint = previewLayer.captureDevicePointConverted(fromLayerPoint: layerPoint)

        focusPoint = layerPoint
        focusHideTask?.cancel()
        focusHideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.1))
            guard !Task.isCancelled else { return }
            self?.focusPoint = nil
        }

        sessionQueue.async {
            do {
                try device.lockForConfiguration()
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = devicePoint
                    if device.isFocusModeSupported(.autoFocus) {
                        device.focusMode = .autoFocus
                    }
                }
                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = devicePoint
                    if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                    }
                }
                device.unlockForConfiguration()
            } catch {
                // Игнорируем конфликт блокировки
            }
        }
    }

    func capturePhoto() {
        guard isSessionRunning else { return }
        let flashOn = isFlashOn
        isCapturing = true

        let haptic = UIImpactFeedbackGenerator(style: .medium)
        haptic.impactOccurred()

        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard let bayerFormat = self.photoOutput.availableRawPhotoPixelFormatTypes.first(where: {
                AVCapturePhotoOutput.isBayerRAWPixelFormat($0)
            }) else {
                DispatchQueue.main.async {
                    self.isCapturing = false
                    self.showStatus("Bayer RAW недоступен")
                }
                return
            }

            let settings = AVCapturePhotoSettings(rawPixelFormatType: bayerFormat)
            let desiredFlash: AVCaptureDevice.FlashMode = flashOn ? .on : .off
            if self.photoOutput.supportedFlashModes.contains(desiredFlash) {
                settings.flashMode = desiredFlash
            }
            settings.isAutoRedEyeReductionEnabled = false
            settings.photoQualityPrioritization = .speed

            let uniqueID = settings.uniqueID
            let delegate = RawCaptureDelegate { [weak self] dngData, error in
                guard let self else { return }
                self.sessionQueue.async {
                    self.activeDelegates.removeValue(forKey: uniqueID)
                }
                DispatchQueue.main.async {
                    self.isCapturing = false
                }
                if let error {
                    DispatchQueue.main.async {
                        self.showStatus(error.localizedDescription)
                    }
                    return
                }
                guard let dngData else { return }
                self.processAndSave(dngData: dngData)
            }

            self.activeDelegates[uniqueID] = delegate
            self.photoOutput.capturePhoto(with: settings, delegate: delegate)
        }
    }

    private nonisolated func processAndSave(dngData: Data) {
        processingQueue.async { [weak self] in
            guard let self else { return }
            guard let rawFilter = CIRAWFilter(imageData: dngData, identifierHint: UTType.dng.identifier) else {
                DispatchQueue.main.async {
                    self.showStatus("Не удалось открыть RAW")
                }
                return
            }

            // Минимальная обработка сырого сенсора: убираем локальный HDR, шумодав и шарпенинг
            if rawFilter.isLocalToneMapSupported { rawFilter.localToneMapAmount = 0.0 }
            if rawFilter.isLuminanceNoiseReductionSupported { rawFilter.luminanceNoiseReductionAmount = 0.0 }
            if rawFilter.isColorNoiseReductionSupported { rawFilter.colorNoiseReductionAmount = 0.0 }
            if rawFilter.isSharpnessSupported { rawFilter.sharpnessAmount = 0.0 }
            if rawFilter.isContrastSupported { rawFilter.contrastAmount = 0.0 }
            if rawFilter.isDetailSupported { rawFilter.detailAmount = 0.0 }
            if rawFilter.isMoireReductionSupported { rawFilter.moireReductionAmount = 0.0 }
            rawFilter.extendedDynamicRangeAmount = 0.0

            guard let outputImage = rawFilter.outputImage else { return }

            let options: [CIImageRepresentationOption: Any] = [
                CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.92
            ]

            let heicData = self.ciContext.heifRepresentation(
                of: outputImage,
                format: .RGBA8,
                colorSpace: self.displayP3,
                options: options
            )

            guard let finalData = heicData ?? self.ciContext.jpegRepresentation(
                of: outputImage,
                colorSpace: self.displayP3,
                options: options
            ) else { return }

            let isHEIC = (heicData != nil)
            let previewImage = UIImage(data: finalData)
            let thumb = previewImage?.preparingThumbnail(of: CGSize(width: 240, height: 240))

            DispatchQueue.main.async {
                if let previewImage {
                    self.lastImage = previewImage
                }
                if let thumb {
                    self.lastThumbnail = thumb
                }
            }

            PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] status in
                guard status == .authorized || status == .limited else {
                    DispatchQueue.main.async {
                        self?.showStatus("Разреши доступ к Фото в Настройках")
                    }
                    return
                }
                PHPhotoLibrary.shared().performChanges {
                    let request = PHAssetCreationRequest.forAsset()
                    let resourceOptions = PHAssetResourceCreationOptions()
                    resourceOptions.uniformTypeIdentifier = isHEIC
                        ? UTType.heic.identifier
                        : UTType.jpeg.identifier
                    request.addResource(with: .photo, data: finalData, options: resourceOptions)
                } completionHandler: { success, error in
                    if !success, let error {
                        DispatchQueue.main.async {
                            self?.showStatus(error.localizedDescription)
                        }
                    }
                }
            }
        }
    }

    private func showStatus(_ message: String) {
        statusMessage = message
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            if self?.statusMessage == message {
                self?.statusMessage = nil
            }
        }
    }
}

private final class RawCaptureDelegate: NSObject, AVCapturePhotoCaptureDelegate {
    private let completion: (Data?, Error?) -> Void

    init(completion: @escaping (Data?, Error?) -> Void) {
        self.completion = completion
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        if let error {
            completion(nil, error)
        } else {
            completion(photo.fileDataRepresentation(), nil)
        }
    }
}
