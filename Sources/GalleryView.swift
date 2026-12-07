import SwiftUI
import UIKit

struct GalleryView: View {
    @ObservedObject var camera: CameraManager
    @Environment(\.dismiss) private var dismiss

    @State private var selectedID: String = ""
    @State private var loadedImages: [String: UIImage] = [:]
    @State private var showDeleteConfirm: Bool = false

    private var currentIndex: Int {
        camera.galleryItems.firstIndex(where: { $0.id == selectedID }) ?? 0
    }

    private var currentItem: GalleryItem? {
        camera.galleryItems.first(where: { $0.id == selectedID }) ?? camera.galleryItems.first
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if camera.galleryItems.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text("Пока нет снимков")
                        .foregroundStyle(.secondary)
                }
            } else {
                TabView(selection: $selectedID) {
                    ForEach(camera.galleryItems) { item in
                        GalleryPageView(
                            item: item,
                            image: loadedImages[item.id] ?? item.image
                        ) {
                            loadIfNeeded(item)
                        }
                        .tag(item.id)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .ignoresSafeArea()
            }

            VStack {
                topBar
                Spacer()
                if camera.galleryItems.count > 1 {
                    filmstrip
                        .padding(.bottom, 8)
                }
                bottomBar
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 16)
        }
        .onAppear {
            if let first = camera.galleryItems.first {
                selectedID = first.id
                loadIfNeeded(first)
            }
        }
        .onChange(of: selectedID) { _, newID in
            if let item = camera.galleryItems.first(where: { $0.id == newID }) {
                loadIfNeeded(item)
            }
        }
        .confirmationDialog("Удалить снимок?", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("Удалить из Фото", role: .destructive) {
                deleteCurrent()
            }
            Button("Отмена", role: .cancel) {}
        }
    }

    private var topBar: some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)

            Spacer()

            if let item = currentItem {
                VStack(spacing: 2) {
                    Text("\(currentIndex + 1) / \(camera.galleryItems.count)")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                    Text(exifSummary(for: item))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .glassEffect(.regular, in: .capsule)
            }

            Spacer()

            Color.clear.frame(width: 40, height: 40)
        }
    }

    private var filmstrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(camera.galleryItems) { item in
                        let isSelected = (item.id == selectedID)
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                selectedID = item.id
                            }
                        } label: {
                            Group {
                                if let thumb = item.thumbnail ?? loadedImages[item.id] ?? item.image {
                                    Image(uiImage: thumb)
                                        .resizable()
                                        .scaledToFill()
                                } else {
                                    Color.white.opacity(0.15)
                                }
                            }
                            .frame(width: isSelected ? 46 : 36, height: 46)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(.white, lineWidth: isSelected ? 2 : 0)
                            }
                        }
                        .buttonStyle(.plain)
                        .id(item.id)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .frame(maxWidth: 340)
            .glassEffect(.regular, in: .rect(cornerRadius: 16))
            .onChange(of: selectedID) { _, newID in
                withAnimation {
                    proxy.scrollTo(newID, anchor: .center)
                }
            }
        }
    }

    private var bottomBar: some View {
        HStack {
            if let item = currentItem, let img = loadedImages[item.id] ?? item.image {
                ShareLink(
                    item: Image(uiImage: img),
                    preview: SharePreview("RawCam", image: Image(uiImage: img))
                ) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
            }

            Spacer()

            if currentItem != nil {
                Button(role: .destructive) {
                    showDeleteConfirm = true
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
            }
        }
    }

    private func loadIfNeeded(_ item: GalleryItem) {
        if loadedImages[item.id] != nil { return }
        if let img = item.image {
            loadedImages[item.id] = img
            return
        }
        camera.loadFullImage(for: item) { img in
            if let img {
                loadedImages[item.id] = img
            }
        }
    }

    private func deleteCurrent() {
        guard let item = currentItem else { return }
        let idx = currentIndex
        camera.deleteGalleryItem(item)
        loadedImages.removeValue(forKey: item.id)

        if camera.galleryItems.isEmpty {
            dismiss()
        } else {
            let nextIndex = min(idx, camera.galleryItems.count - 1)
            selectedID = camera.galleryItems[nextIndex].id
        }
    }

    private func exifSummary(for item: GalleryItem) -> String {
        var parts: [String] = [item.profileName, "\(item.focalLengthMM)mm"]
        if let iso = item.iso {
            parts.append("ISO \(iso)")
        }
        if let shutter = item.shutterText {
            parts.append(shutter)
        }
        if item.flashFired {
            parts.append("⚡")
        }
        return parts.joined(separator: " · ")
    }
}

private struct GalleryPageView: View {
    let item: GalleryItem
    let image: UIImage?
    let onAppearLoad: () -> Void

    var body: some View {
        ZStack {
            Color.black
            if let image {
                ZoomableImageView(image: image)
            } else {
                ProgressView()
                    .tint(.white)
            }
        }
        .onAppear(perform: onAppearLoad)
    }
}

private struct ZoomableImageView: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> ZoomScrollView {
        let scrollView = ZoomScrollView()
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 5.0
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.bouncesZoom = true
        scrollView.backgroundColor = .clear
        scrollView.imageView.image = image

        let doubleTap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleDoubleTap(_:))
        )
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        return scrollView
    }

    func updateUIView(_ uiView: ZoomScrollView, context: Context) {
        if uiView.imageView.image !== image {
            uiView.imageView.image = image
            uiView.setZoomScale(1.0, animated: false)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            (scrollView as? ZoomScrollView)?.imageView
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scrollView = gesture.view as? ZoomScrollView else { return }
            if scrollView.zoomScale > 1.05 {
                scrollView.setZoomScale(1.0, animated: true)
            } else {
                let point = gesture.location(in: scrollView.imageView)
                let size = CGSize(
                    width: scrollView.bounds.width / 2.5,
                    height: scrollView.bounds.height / 2.5
                )
                let rect = CGRect(
                    x: point.x - size.width / 2,
                    y: point.y - size.height / 2,
                    width: size.width,
                    height: size.height
                )
                scrollView.zoom(to: rect, animated: true)
            }
        }
    }
}

private final class ZoomScrollView: UIScrollView {
    let imageView = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        imageView.contentMode = .scaleAspectFit
        addSubview(imageView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if zoomScale == 1.0, imageView.frame != bounds {
            imageView.frame = bounds
            contentSize = bounds.size
        }
    }
}
