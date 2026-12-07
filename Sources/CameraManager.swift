import AVFoundation
import Photos
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
final class CameraManager: NSObject, ObservableObject {
    @Published var selectedProfile: CameraProfile {
        didSet { UserDefaults.standard.set(selectedProfile.rawValue, forKey: "selectedProfile") }
    }
    @Published var selectedFocalLength: FocalLengthPreset {
        didSet { UserDefaults.standard.set(selectedFocalLength.rawValue, forKey: "selectedFocalLength") }
    }
    @Published var selectedResolution: SensorResolution {
        didSet { UserDefaults.standard.set(selectedResolution.rawValue, forKey: "selectedResolution") }
    }
    @Published var isDateStampEnabled: Bool {
        didSet { UserDefaults.standard.set(isDateStampEnabled, forKey: "isDateStampEnabled") }
    }
    @Published var saveDNG: Bool {
        didSet { UserDefaults.standard.set(saveDNG, forKey: "saveDNG") }
    }
    @Published var softLens: Bool {
        didSet { UserDefaults.standard.set(softLens, forKey: "softLens") }
    }
    @Published var showGrid: Bool {
        didSet { UserDefaults.standard.set(showGrid, forKey: "showGrid") }
    }
    @Published var exposureBias: Float = 0.0 {
        didSet { applyExposureBias(exposureBias) }
    }

    @Published var isFlashOn: Bool = false
    @Published var isCapturing: Bool = false
    @Published var shutterPulse: Int = 0
    @Published var isSessionRunning: Bool = false
    @Published var permissionDenied: Bool = false
    @Published var galleryItems: [GalleryItem] = []
    @Published var focusPoint: CGPoint?
    @Published var statusMessage: String?

    var latestThumbnail: UIImage? {
        galleryItems.first?.thumbnail
    }

    nonisolated let session = AVCaptureSession()

    private nonisolated let sessionQueue = DispatchQueue(label: "com.rawcam.session", qos: .userInitiated)
    private nonisolated let processingQueue = DispatchQueue(label: "com.rawcam.process", qos: .userInitiated)
    private nonisolated let photoOutput = AVCapturePhotoOutput()
    private nonisolated let processor = DigicamProcessor()

    private nonisolated(unsafe) var activeDelegates: [Int64: RawCaptureDelegate] = [:]

    private var videoDevice: AVCaptureDevice?
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var previewAngleObservation: NSKeyValueObservation?
    private var captureAngleObservation: NSKeyValueObservation?
    private weak var previewLayer: AVCaptureVideoPreviewLayer?
    private var isConfigured = false
    private var focusHideTask: Task<Void, Never>?

    private let savedAssetIDsKey = "rawcam.savedAssetIDs"

    override init() {
        let defaults = UserDefaults.standard
        self.selectedProfile = defaults.string(forKey: "selectedProfile")
            .flatMap(CameraProfile.init(rawValue:)) ?? .canon05
        let savedFocal = defaults.integer(forKey: "selectedFocalLength")
        self.selectedFocalLength = FocalLengthPreset(rawValue: savedFocal) ?? .mm35
        self.selectedResolution = defaults.string(forKey: "selectedResolution")
            .flatMap(SensorResolution.init(rawValue:)) ?? .mp5
        self.isDateStampEnabled = defaults.bool(forKey: "isDateStampEnabled")
        self.saveDNG = defaults.bool(forKey: "saveDNG")
        self.softLens = defaults.bool(forKey: "softLens")
        self.showGrid = defaults.bool(forKey: "showGrid")
        super.init()
    }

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
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] status in
            if status == .authorized || status == .limited {
                DispatchQueue.main.async {
                    self?.loadStoredGalleryAssets()
                }
            }
        }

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
                self.applyExposureBias(self.exposureBias)
            }

            self.processingQueue.async {
                self.processor.warmUp()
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

    private func applyExposureBias(_ bias: Float) {
        guard let device = videoDevice else { return }
        sessionQueue.async {
            do {
                try device.lockForConfiguration()
                let clamped = min(max(bias, device.minExposureTargetBias), device.maxExposureTargetBias)
                device.setExposureTargetBias(clamped, completionHandler: nil)
                device.unlockForConfiguration()
            } catch {
                // Игнорируем ошибку блокировки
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

    func focus(atViewPoint viewPoint: CGPoint, viewSize: CGSize, zoomFactor: CGFloat) {
        guard let previewLayer, let device = videoDevice else { return }

        let cx = viewSize.width / 2.0
        let cy = viewSize.height / 2.0
        let unscaledPoint = CGPoint(
            x: cx + (viewPoint.x - cx) / max(zoomFactor, 1.0),
            y: cy + (viewPoint.y - cy) / max(zoomFactor, 1.0)
        )
        let devicePoint = previewLayer.captureDevicePointConverted(fromLayerPoint: unscaledPoint)

        focusPoint = viewPoint
        focusHideTask?.cancel()
        focusHideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.1))
            guard !Task.isCancelled else { return }
            self?.focusPoint = nil
        }

        let currentBias = exposureBias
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
                let clamped = min(max(currentBias, device.minExposureTargetBias), device.maxExposureTargetBias)
                device.setExposureTargetBias(clamped, completionHandler: nil)
                device.unlockForConfiguration()
            } catch {
                // Игнорируем ошибку блокировки
            }
        }
    }

    func capturePhoto() {
        guard isSessionRunning else { return }
        let flashOn = isFlashOn
        let profile = selectedProfile
        let focal = selectedFocalLength
        let resolution = selectedResolution
        let dateStamp = isDateStampEnabled
        let shouldSaveDNG = saveDNG
        let useSoftLens = softLens
        let captureDate = Date()
        isCapturing = true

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
            let delegate = RawCaptureDelegate(
                onCapture: { [weak self] in
                    guard let self else { return }
                    self.shutterPulse &+= 1
                    UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                },
                completion: { [weak self] dngData, metadata, error in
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

                    self.processingQueue.async {
                        guard let result = self.processor.process(
                            dngData: dngData,
                            metadata: metadata,
                            profile: profile,
                            focalLength: focal,
                            resolution: resolution,
                            flashFired: flashOn,
                            softLens: useSoftLens,
                            dateStampEnabled: dateStamp,
                            captureDate: captureDate
                        ) else {
                            DispatchQueue.main.async {
                                self.showStatus("Не удалось проявить RAW")
                            }
                            return
                        }

                        let itemID = UUID().uuidString
                        let newItem = GalleryItem(
                            id: itemID,
                            localIdentifier: nil,
                            image: result.previewImage,
                            thumbnail: result.thumbnail,
                            profileName: profile.rawValue,
                            focalLengthMM: focal.rawValue,
                            iso: result.iso,
                            shutterText: result.shutterText,
                            flashFired: flashOn,
                            date: captureDate,
                            hasDNG: shouldSaveDNG
                        )

                        DispatchQueue.main.async {
                            self.galleryItems.insert(newItem, at: 0)
                            if self.galleryItems.count > 60 {
                                self.galleryItems = Array(self.galleryItems.prefix(60))
                            }
                        }

                        self.saveToPhotos(
                            itemID: itemID,
                            data: result.data,
                            isHEIC: result.isHEIC,
                            dngData: shouldSaveDNG ? dngData : nil
                        )
                    }
                }
            )

            self.activeDelegates[uniqueID] = delegate
            self.photoOutput.capturePhoto(with: settings, delegate: delegate)
        }
    }

    private nonisolated func saveToPhotos(
        itemID: String,
        data: Data,
        isHEIC: Bool,
        dngData: Data?
    ) {
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async {
                    self?.showStatus("Разреши доступ к Фото в Настройках")
                }
                return
            }

            var createdAssetID: String?
            PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                let resourceOptions = PHAssetResourceCreationOptions()
                resourceOptions.uniformTypeIdentifier = isHEIC
                    ? UTType.heic.identifier
                    : UTType.jpeg.identifier
                request.addResource(with: .photo, data: data, options: resourceOptions)
                createdAssetID = request.placeholderForCreatedAsset?.localIdentifier

                if let dngData {
                    let dngRequest = PHAssetCreationRequest.forAsset()
                    let dngOptions = PHAssetResourceCreationOptions()
                    dngOptions.uniformTypeIdentifier = UTType.dng.identifier
                    dngRequest.addResource(with: .photo, data: dngData, options: dngOptions)
                }
            } completionHandler: { success, error in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if success, let createdAssetID {
                        if let idx = self.galleryItems.firstIndex(where: { $0.id == itemID }) {
                            self.galleryItems[idx].localIdentifier = createdAssetID
                        }
                        self.persistAssetID(createdAssetID)
                    } else if let error {
                        self.showStatus(error.localizedDescription)
                    }
                }
            }
        }
    }

    func loadFullImage(for item: GalleryItem, completion: @escaping (UIImage?) -> Void) {
        if let cached = item.image {
            completion(cached)
            return
        }
        guard let localID = item.localIdentifier else {
            completion(nil)
            return
        }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: [localID], options: nil)
        guard let asset = assets.firstObject else {
            completion(nil)
            return
        }
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        PHImageManager.default().requestImage(
            for: asset,
            targetSize: PHImageManagerMaximumSize,
            contentMode: .aspectFit,
            options: options
        ) { [weak self] img, _ in
            DispatchQueue.main.async {
                if let img, let idx = self?.galleryItems.firstIndex(where: { $0.id == item.id }) {
                    self?.galleryItems[idx].image = img
                }
                completion(img)
            }
        }
    }

    func deleteGalleryItem(_ item: GalleryItem) {
        galleryItems.removeAll { $0.id == item.id }
        guard let localID = item.localIdentifier else { return }

        var saved = UserDefaults.standard.stringArray(forKey: savedAssetIDsKey) ?? []
        saved.removeAll { $0 == localID }
        UserDefaults.standard.set(saved, forKey: savedAssetIDsKey)

        let assets = PHAsset.fetchAssets(withLocalIdentifiers: [localID], options: nil)
        guard assets.count > 0 else { return }
        PHPhotoLibrary.shared().performChanges({
            PHAssetChangeRequest.deleteAssets(assets)
        }, completionHandler: nil)
    }

    private func persistAssetID(_ assetID: String) {
        var saved = UserDefaults.standard.stringArray(forKey: savedAssetIDsKey) ?? []
        saved.removeAll { $0 == assetID }
        saved.insert(assetID, at: 0)
        if saved.count > 60 {
            saved = Array(saved.prefix(60))
        }
        UserDefaults.standard.set(saved, forKey: savedAssetIDsKey)
    }

    private func loadStoredGalleryAssets() {
        let savedIDs = UserDefaults.standard.stringArray(forKey: savedAssetIDsKey) ?? []
        guard !savedIDs.isEmpty else { return }

        let result = PHAsset.fetchAssets(withLocalIdentifiers: savedIDs, options: nil)
        var assetMap: [String: PHAsset] = [:]
        result.enumerateObjects { asset, _, _ in
            assetMap[asset.localIdentifier] = asset
        }

        let orderedAssets = savedIDs.compactMap { assetMap[$0] }
        UserDefaults.standard.set(orderedAssets.map(\.localIdentifier), forKey: savedAssetIDsKey)

        let existingIDs = Set(galleryItems.compactMap(\.localIdentifier))
        let thumbOptions = PHImageRequestOptions()
        thumbOptions.deliveryMode = .opportunistic
        thumbOptions.isNetworkAccessAllowed = true

        for asset in orderedAssets where !existingIDs.contains(asset.localIdentifier) {
            let item = GalleryItem(
                id: asset.localIdentifier,
                localIdentifier: asset.localIdentifier,
                image: nil,
                thumbnail: nil,
                profileName: "RawCam",
                focalLengthMM: 35,
                iso: nil,
                shutterText: nil,
                flashFired: false,
                date: asset.creationDate ?? Date(),
                hasDNG: false
            )
            galleryItems.append(item)

            PHImageManager.default().requestImage(
                for: asset,
                targetSize: CGSize(width: 240, height: 240),
                contentMode: .aspectFill,
                options: thumbOptions
            ) { [weak self] thumb, _ in
                DispatchQueue.main.async {
                    guard let self, let thumb else { return }
                    if let idx = self.galleryItems.firstIndex(where: { $0.id == asset.localIdentifier }) {
                        self.galleryItems[idx].thumbnail = thumb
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
    private let onCapture: () -> Void
    private let completion: (Data?, [String: Any], Error?) -> Void

    init(
        onCapture: @escaping () -> Void,
        completion: @escaping (Data?, [String: Any], Error?) -> Void
    ) {
        self.onCapture = onCapture
        self.completion = completion
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        willCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings
    ) {
        DispatchQueue.main.async {
            self.onCapture()
        }
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        if let error {
            completion(nil, [:], error)
        } else {
            completion(photo.fileDataRepresentation(), photo.metadata, nil)
        }
    }
}
