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
            Spacer(minLength: 12)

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
                topOverlay
                    .padding(.top, 14)
            }

            Spacer(minLength: 16)

            bottomControls
                .padding(.bottom, 22)
        }
        .padding(.horizontal, 10)
    }

    private var topOverlay: some View {
        GlassEffectContainer(spacing: 12) {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(camera.isSessionRunning ? Color.green : Color.orange)
                        .frame(width: 6, height: 6)
                    Text("RAW → HEIC")
                        .font(.caption2.weight(.semibold))
                        .tracking(0.6)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .glassEffect(.regular, in: .capsule)

                if let msg = camera.statusMessage {
                    Text(msg)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .glassEffect(.regular.tint(.red), in: .capsule)
                }
            }
        }
    }

    private var bottomControls: some View {
        GlassEffectContainer(spacing: 28) {
            HStack(spacing: 32) {
                // Миниатюра последнего фото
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

                // Главная кнопка спуска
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

                // Вспышка в лоб
                Button {
                    let haptic = UIImpactFeedbackGenerator(style: .light)
                    haptic.impactOccurred()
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
            .padding()
        }
    }
}
