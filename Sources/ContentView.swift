import AVKit
import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var camera = CameraManager()
    @Environment(\.scenePhase) private var scenePhase
    @State private var shutterFlashOpacity: Double = 0
    @State private var showingGallery: Bool = false
    @State private var showExposureSlider: Bool = false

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
        .fullScreenCover(isPresented: $showingGallery) {
            GalleryView(camera: camera)
        }
    }

    private var cameraView: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 6)

            // Чистый видоискатель 3:4 без лишних кнопок сверху
            GeometryReader { geo in
                ZStack {
                    CameraPreviewView(session: camera.session) { layer in
                        camera.setup(previewLayer: layer)
                    }
                    .scaleEffect(camera.selectedFocalLength.zoomFactor)
                    .animation(.snappy(duration: 0.24), value: camera.selectedFocalLength)

                    Color.white
                        .opacity(shutterFlashOpacity)
                        .allowsHitTesting(false)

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
                            camera.focus(
                                atViewPoint: value.location,
                                viewSize: geo.size,
                                zoomFactor: camera.selectedFocalLength.zoomFactor
                            )
                        }
                )
            }
            .aspectRatio(3.0 / 4.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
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

            // Все элементы управления внизу под видоискателем
            bottomDeck
                .padding(.bottom, 14)
        }
        .padding(.horizontal, 8)
    }

    private var bottomDeck: some View {
        VStack(spacing: 14) {
            // Строка 1: Фокусные расстояния (кроп) + EV + Настройки
            GlassEffectContainer(spacing: 12) {
                HStack(spacing: 10) {
                    // Нативный диск фокусных расстояний в стиле iPhone
                    HStack(spacing: 2) {
                        ForEach(FocalLengthPreset.allCases) { preset in
                            let isSelected = (camera.selectedFocalLength == preset)
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                withAnimation(.snappy(duration: 0.22)) {
                                    camera.selectedFocalLength = preset
                                }
                            } label: {
                                Text(isSelected ? preset.fullLabel : preset.shortLabel)
                                    .font(.system(size: 13, weight: isSelected ? .bold : .medium, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(isSelected ? Color.yellow : Color.white.opacity(0.72))
                                    .frame(minWidth: isSelected ? 52 : 34, minHeight: 32)
                                    .background {
                                        if isSelected {
                                            Capsule()
                                                .fill(.white.opacity(0.16))
                                        }
                                    }
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(3)
                    .glassEffect(.regular, in: .capsule)

                    Spacer(minLength: 4)

                    // Экспокоррекция EV
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.snappy(duration: 0.22)) {
                            showExposureSlider.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plusminus")
                                .font(.system(size: 12, weight: .semibold))
                            if abs(camera.exposureBias) >= 0.05 {
                                Text(String(format: "%+.1f", camera.exposureBias))
                                    .font(.caption2.weight(.bold))
                                    .monospacedDigit()
                            }
                        }
                        .foregroundStyle(
                            (showExposureSlider || abs(camera.exposureBias) >= 0.05)
                                ? Color.yellow
                                : Color.white
                        )
                        .frame(minWidth: 36, minHeight: 36)
                        .padding(.horizontal, abs(camera.exposureBias) >= 0.05 ? 6 : 0)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)

                    // Нативное стеклянное меню настроек (5M/12M, HEIC+DNG, Дата)
                    Menu {
                        Section("Разрешение сенсора") {
                            Picker("Разрешение", selection: $camera.selectedResolution) {
                                Text("5 MP (мыльница)").tag(SensorResolution.mp5)
                                Text("12 MP (полное)").tag(SensorResolution.mp12)
                            }
                        }

                        Section("Формат и штамп") {
                            Toggle("Сохранять также RAW (DNG)", isOn: $camera.saveDNG)
                            Toggle("Дата в углу ('\(Calendar.current.component(.year, from: Date()) % 100))", isOn: $camera.isDateStampEnabled)
                        }
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                }
            }
            .padding(.horizontal, 6)

            // Строка 2: Нативный Apple Segmented Picker ИЛИ Слайдер EV
            if showExposureSlider {
                HStack(spacing: 12) {
                    Text("EV")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.yellow)
                        .frame(width: 24)

                    Slider(value: $camera.exposureBias, in: -2.0...2.0, step: 0.2)
                        .tint(.yellow)

                    Button("Сброс") {
                        withAnimation(.snappy) {
                            camera.exposureBias = 0.0
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(abs(camera.exposureBias) < 0.05 ? Color.secondary : Color.white)
                    .disabled(abs(camera.exposureBias) < 0.05)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .glassEffect(.regular, in: .capsule)
                .padding(.horizontal, 6)
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
            } else {
                Picker("Профиль", selection: $camera.selectedProfile) {
                    ForEach(CameraProfile.allCases) { profile in
                        Text(profile.rawValue).tag(profile)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 6)
                .onChange(of: camera.selectedProfile) { _, _ in
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }

            // Строка 3: Миниатюра галереи · Кнопка спуска · Вспышка
            HStack {
                Button {
                    if !camera.galleryItems.isEmpty {
                        showingGallery = true
                    }
                } label: {
                    Group {
                        if let thumb = camera.latestThumbnail {
                            Image(uiImage: thumb)
                                .resizable()
                                .scaledToFill()
                        } else {
                            Image(systemName: "photo")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(.white.opacity(0.65))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(Color.white.opacity(0.08))
                        }
                    }
                    .frame(width: 50, height: 50)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(.white.opacity(0.22), lineWidth: 1)
                    }
                }
                .buttonStyle(.plain)

                Spacer()

                // Кнопка спуска в стиле штатной камеры Apple
                Button {
                    triggerShutter()
                } label: {
                    ZStack {
                        Circle()
                            .strokeBorder(.white, lineWidth: 3.5)
                            .frame(width: 74, height: 74)

                        Circle()
                            .fill(.white.opacity(camera.isCapturing ? 0.6 : 1.0))
                            .frame(width: 60, height: 60)
                            .scaleEffect(camera.isCapturing ? 0.88 : 1.0)
                    }
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .animation(.snappy(duration: 0.14), value: camera.isCapturing)

                Spacer()

                // Вспышка в лоб (нативная стеклянная кнопка)
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.snappy(duration: 0.2)) {
                        camera.isFlashOn.toggle()
                    }
                } label: {
                    Image(systemName: camera.isFlashOn ? "bolt.fill" : "bolt.slash.fill")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(camera.isFlashOn ? .black : .white)
                        .frame(width: 50, height: 50)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(
                    .regular.tint(camera.isFlashOn ? .yellow : nil).interactive(),
                    in: .circle
                )
            }
            .padding(.horizontal, 18)
            .padding(.top, 2)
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
        shutterFlashOpacity = 0.32
        withAnimation(.easeOut(duration: 0.13)) {
            shutterFlashOpacity = 0
        }
    }
}

private struct FocusReticle: View {
    @State private var scale: CGFloat = 1.25

    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(.yellow.opacity(0.92), lineWidth: 1.5)
            .frame(width: 68, height: 68)
            .scaleEffect(scale)
            .onAppear {
                withAnimation(.easeOut(duration: 0.2)) {
                    scale = 1.0
                }
            }
    }
}
