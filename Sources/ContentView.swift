import AVKit
import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var camera = CameraManager()
    @Environment(\.scenePhase) private var scenePhase

    @State private var shutterFlashOpacity: Double = 0
    @State private var showingGallery: Bool = false
    @State private var showExposureSlider: Bool = false
    @State private var showingInfoSheet: Bool = false

    @State private var activeProfileHint: String?
    @State private var hintTask: Task<Void, Never>?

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
        .onChange(of: camera.shutterPulse) { _, _ in
            // Срабатывает ровно в момент реального снимка и вспышки
            shutterFlashOpacity = 0.34
            withAnimation(.easeOut(duration: 0.14)) {
                shutterFlashOpacity = 0
            }
        }
        .onCameraCaptureEvent { event in
            if event.phase == .ended {
                camera.capturePhoto()
            }
        }
        .fullScreenCover(isPresented: $showingGallery) {
            GalleryView(camera: camera)
        }
        .sheet(isPresented: $showingInfoSheet) {
            InfoSheetView()
        }
    }

    private var cameraView: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 6)

            // Чистый видоискатель 3:4
            GeometryReader { geo in
                ZStack {
                    CameraPreviewView(session: camera.session) { layer in
                        camera.setup(previewLayer: layer)
                    }
                    .scaleEffect(camera.selectedFocalLength.zoomFactor)
                    .animation(.snappy(duration: 0.24), value: camera.selectedFocalLength)

                    if camera.showGrid {
                        GridOverlay()
                            .allowsHitTesting(false)
                    }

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
            .overlay(alignment: .bottom) {
                // Временная подсказка при смене режима (прячется сама через 2.2 сек)
                if let hint = activeProfileHint {
                    Text(hint)
                        .font(.caption2.weight(.medium))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .glassEffect(.regular, in: .capsule)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                        .allowsHitTesting(false)
                }
            }

            Spacer(minLength: 14)

            bottomDeck
                .padding(.bottom, 14)
        }
        .padding(.horizontal, 8)
    }

    private var bottomDeck: some View {
        VStack(spacing: 13) {
            // Строка 1: EV слева · Фокусное РОВНО по центру · Меню справа
            ZStack {
                // Нативный Segmented Picker для фокусного расстояния с настоящей перетяжкой Liquid Glass
                Picker("Фокусное", selection: $camera.selectedFocalLength) {
                    ForEach(FocalLengthPreset.allCases) { preset in
                        Text(preset.fullLabel).tag(preset)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 248)
                .onChange(of: camera.selectedFocalLength) { _, _ in
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }

                HStack {
                    evButton
                    Spacer()
                    settingsMenu
                }
            }
            .padding(.horizontal, 6)

            // Строка 2: Нативный переключатель режимов ИЛИ слайдер экспозиции EV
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
                Picker("Режим", selection: $camera.selectedProfile) {
                    ForEach(CameraProfile.allCases) { profile in
                        Text(profile.rawValue).tag(profile)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 6)
                .onChange(of: camera.selectedProfile) { _, newProfile in
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    showTransientHint(newProfile.shortHint)
                }
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }

            // Строка 3: Галерея · Современный стеклянный затвор · Нативная кнопка вспышки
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
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .strokeBorder(.white.opacity(0.22), lineWidth: 1)
                    }
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    camera.capturePhoto()
                } label: {
                    Color.clear.frame(width: 80, height: 80)
                }
                .buttonStyle(LiquidShutterButtonStyle(isCapturing: camera.isCapturing))

                Spacer()

                flashButton
            }
            .padding(.horizontal, 18)
            .padding(.top, 2)
        }
    }

    @ViewBuilder
    private var evButton: some View {
        let active = showExposureSlider || abs(camera.exposureBias) >= 0.05
        let hasBias = abs(camera.exposureBias) >= 0.05
        if active {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.snappy(duration: 0.22)) {
                    showExposureSlider.toggle()
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "plusminus")
                        .font(.system(size: 12, weight: .semibold))
                    if hasBias {
                        Text(String(format: "%+.1f", camera.exposureBias))
                            .font(.caption2.weight(.bold))
                            .monospacedDigit()
                    }
                }
                .foregroundStyle(.black)
                .frame(height: 22)
                .padding(.horizontal, hasBias ? 4 : 2)
            }
            .buttonStyle(.glassProminent)
            .tint(.yellow)
            .buttonBorderShape(hasBias ? .capsule : .circle)
        } else {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.snappy(duration: 0.22)) {
                    showExposureSlider.toggle()
                }
            } label: {
                Image(systemName: "plusminus")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
        }
    }

    private var settingsMenu: some View {
        Menu {
            Section("Разрешение") {
                Picker("Разрешение", selection: $camera.selectedResolution) {
                    ForEach(SensorResolution.allCases) { res in
                        Text(res.menuTitle).tag(res)
                    }
                }
            }

            Section("Оптика и кадр") {
                Toggle("Мягкая линза", isOn: $camera.softLens)
                Toggle("Дата в углу ('\(Calendar.current.component(.year, from: Date()) % 100))", isOn: $camera.isDateStampEnabled)
                Toggle("Сохранять также RAW (DNG)", isOn: $camera.saveDNG)
                Toggle("Сетка 3×3", isOn: $camera.showGrid)
            }

            Section {
                Button {
                    showingInfoSheet = true
                } label: {
                    Label("О режимах съёмки", systemImage: "info.circle")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .glassEffect(.regular.interactive(), in: .circle)
        }
    }

    @ViewBuilder
    private var flashButton: some View {
        if camera.isFlashOn {
            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                withAnimation(.snappy(duration: 0.22)) {
                    camera.isFlashOn = false
                }
            } label: {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.black)
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.glassProminent)
            .tint(.yellow)
            .buttonBorderShape(.circle)
        } else {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.snappy(duration: 0.22)) {
                    camera.isFlashOn = true
                }
            } label: {
                Image(systemName: "bolt.slash.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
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

    private func showTransientHint(_ text: String) {
        hintTask?.cancel()
        withAnimation(.snappy(duration: 0.22)) {
            activeProfileHint = text
        }
        hintTask = Task {
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                activeProfileHint = nil
            }
        }
    }
}

private struct LiquidShutterButtonStyle: ButtonStyle {
    let isCapturing: Bool

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed || isCapturing
        ZStack {
            Circle()
                .fill(.clear)
                .frame(width: 80, height: 80)
                .glassEffect(.regular.interactive(), in: .circle)
                .scaleEffect(pressed ? 1.08 : 1.0)

            Circle()
                .strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.55), .white.opacity(0.12)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1.2
                )
                .frame(width: 68, height: 68)
                .scaleEffect(pressed ? 0.96 : 1.0)

            Circle()
                .fill(
                    LinearGradient(
                        colors: [.white, Color(white: 0.89)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: 60, height: 60)
                .shadow(color: .black.opacity(0.30), radius: 4, y: 2)
                .scaleEffect(pressed ? 0.85 : 1.0)
        }
        .contentShape(Circle())
        .animation(.spring(response: 0.24, dampingFraction: 0.65), value: pressed)
    }
}

private struct GridOverlay: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            Path { path in
                path.move(to: CGPoint(x: w / 3, y: 0))
                path.addLine(to: CGPoint(x: w / 3, y: h))
                path.move(to: CGPoint(x: 2 * w / 3, y: 0))
                path.addLine(to: CGPoint(x: 2 * w / 3, y: h))
                path.move(to: CGPoint(x: 0, y: h / 3))
                path.addLine(to: CGPoint(x: w, y: h / 3))
                path.move(to: CGPoint(x: 0, y: 2 * h / 3))
                path.addLine(to: CGPoint(x: w, y: 2 * h / 3))
            }
            .stroke(.white.opacity(0.22), lineWidth: 0.6)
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

private struct InfoSheetView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Режимы съёмки") {
                    ForEach(CameraProfile.allCases) { profile in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(profile.rawValue)
                                .font(.headline)
                            Text(profile.detailedDescription)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section("Полезные настройки") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Разрешение 2 MP / 5 MP / 12 MP")
                            .font(.subheadline.weight(.semibold))
                        Text("2 MP и 5 MP передают плотность ранних цифровых камер и быстрее сохраняют кадры. 12 MP сохраняет максимум деталей.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Фокусное 35mm и 50mm")
                            .font(.subheadline.weight(.semibold))
                        Text("Классические фокусные расстояния компактных камер — лица и пропорции выглядят естественнее, чем на широкий угол 26mm.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Мягкая линза")
                            .font(.subheadline.weight(.semibold))
                        Text("Добавляет деликатное свечение вокруг ярких огней, бликов и вспышки — как у оптики без современного просветления.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
            .navigationTitle("О камере")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Готово") {
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
