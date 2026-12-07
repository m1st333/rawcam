import AVKit
import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var camera = CameraManager()
    @Environment(\.scenePhase) private var scenePhase
    @State private var shutterFlashOpacity: Double = 0
    @State private var showingPreview: Bool = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if camera.permissionDenied {
                permissionView
            } else {
                cameraView
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                camera.startSession()
            } else if newPhase == .background {
                camera.stopSession()
            }
        }
        .onCameraCaptureEvent { event in
            if event.phase == .ended {
                triggerShutter()
            }
        }
        .sheet(isPresented: $showingPreview) {
            PhotoSheetView(image: camera.lastImage)
        }
    }

    private var cameraView: some View {
        VStack(spacing: 0) {
            topControls
                .padding(.top, 8)
                .padding(.bottom, 12)

            ZStack {
                CameraPreviewView(session: camera.session) { layer in
                    camera.setup(previewLayer: layer)
                }
                .aspectRatio(3.0 / 4.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                .overlay {
                    Color.white
                        .opacity(shutterFlashOpacity)
                        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                        .allowsHitTesting(false)
                }
                .overlay {
                    if let point = camera.focusPoint {
                        FocusReticle()
                            .position(point)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    SpatialTapGesture()
                        .onEnded { value in
                            camera.focus(at: value.location)
                        }
                )
            }
            .overlay(alignment: .top) {
                if let msg = camera.statusMessage {
                    Text(msg)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .glassEffect(.regular.tint(.red), in: .capsule)
                        .padding(.top, 14)
                }
            }

            Spacer(minLength: 14)

            bottomControls
                .padding(.bottom, 22)
        }
        .padding(.horizontal, 10)
    }

    private var topControls: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 8) {
                // Переключатель профиля сенсора
                HStack(spacing: 4) {
                    ForEach(CameraProfile.allCases) { profile in
                        let isSelected = camera.selectedProfile == profile
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation(.snappy(duration: 0.22)) {
                                camera.selectedProfile = profile
                            }
                        } label: {
                            Text(profile.shortName)
                                .font(.caption2.weight(.bold))
                                .tracking(0.5)
                                .foregroundStyle(isSelected ? .white : .white.opacity(0.62))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 8)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(
                            isSelected
                                ? .regular.tint(profile.tintColor).interactive()
                                : .clear.interactive(),
                            in: .capsule
                        )
                    }
                }
                .padding(3)
                .glassEffect(.regular, in: .capsule)

                Spacer(minLength: 4)

                // Разрешение: 5M или 12M
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.snappy(duration: 0.2)) {
                        camera.selectedResolution = (camera.selectedResolution == .mp5) ? .mp12 : .mp5
                    }
                } label: {
                    Text(camera.selectedResolution.rawValue)
                        .font(.caption2.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .frame(minWidth: 38, minHeight: 34)
                        .padding(.horizontal, 6)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)

                // Оранжевый штамп даты
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.snappy(duration: 0.2)) {
                        camera.isDateStampEnabled.toggle()
                    }
                } label: {
                    Image(systemName: "calendar")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(camera.isDateStampEnabled ? .black : .white.opacity(0.85))
                        .frame(width: 36, height: 36)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(
                    .regular.tint(camera.isDateStampEnabled ? .orange : nil).interactive(),
                    in: .circle
                )
            }
        }
        .padding(.horizontal, 4)
    }

    private var bottomControls: some View {
        GlassEffectContainer(spacing: 28) {
            HStack(spacing: 32) {
                Button {
                    if camera.lastImage != nil {
                        showingPreview = true
                    }
                } label: {
                    Group {
                        if let thumb = camera.lastThumbnail {
                            Image(uiImage: thumb)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 50, height: 50)
                                .clipShape(Circle())
                        } else {
                            Image(systemName: "photo")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(.white.opacity(0.75))
                                .frame(width: 50, height: 50)
                        }
                    }
                    .padding(3)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)

                Button {
                    triggerShutter()
                } label: {
                    ZStack {
                        Circle()
                            .fill(.white.opacity(camera.isCapturing ? 0.65 : 0.95))
                            .frame(width: 62, height: 62)
                            .scaleEffect(camera.isCapturing ? 0.88 : 1.0)
                    }
                    .frame(width: 78, height: 78)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .animation(.snappy(duration: 0.16), value: camera.isCapturing)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.snappy(duration: 0.2)) {
                        camera.isFlashOn.toggle()
                    }
                } label: {
                    Image(systemName: camera.isFlashOn ? "bolt.fill" : "bolt.slash.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(camera.isFlashOn ? .black : .white)
                        .frame(width: 56, height: 56)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(
                    .regular.tint(camera.isFlashOn ? .yellow : nil).interactive(),
                    in: .circle
                )
            }
        }
    }

    private var permissionView: some View {
        VStack(spacing: 16) {
            Image(systemName: "camera.fill")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("Нужен доступ к камере")
                .font(.headline)
            Button("Открыть Настройки") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .buttonStyle(.glassProminent)
        }
        .padding()
    }

    private func triggerShutter() {
        camera.capturePhoto()
        shutterFlashOpacity = 0.35
        withAnimation(.easeOut(duration: 0.14)) {
            shutterFlashOpacity = 0
        }
    }
}

private struct FocusReticle: View {
    @State private var scale: CGFloat = 1.25

    var body: some View {
        Circle()
            .strokeBorder(.yellow.opacity(0.9), lineWidth: 1.5)
            .frame(width: 64, height: 64)
            .scaleEffect(scale)
            .onAppear {
                withAnimation(.easeOut(duration: 0.2)) {
                    scale = 1.0
                }
            }
    }
}

private struct PhotoSheetView: View {
    let image: UIImage?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()

            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            GlassEffectContainer(spacing: 12) {
                HStack(spacing: 12) {
                    if let image {
                        ShareLink(
                            item: Image(uiImage: image),
                            preview: SharePreview("RawCam", image: Image(uiImage: image))
                        ) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 16, weight: .semibold))
                                .frame(width: 40, height: 40)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .circle)
                    }

                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(width: 40, height: 40)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                }
            }
            .padding()
        }
    }
}
