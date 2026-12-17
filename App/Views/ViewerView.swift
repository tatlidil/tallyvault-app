import SwiftUI
import AVKit
import PDFKit
import QuickLook

/// Full-screen viewer that pages through the files of a folder. Photos and
/// PDFs are decrypted into memory only; video, audio and other documents get
/// a short-lived temp copy that is deleted when the page closes.
struct ViewerView: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject var model: VaultModel
    let items: [VaultItem]
    @State private var index: Int
    @State private var shareURLs: [URL]?
    @State private var chromeHidden = false
    @State private var sharing = false
    @Environment(\.dismiss) private var dismiss

    init(model: VaultModel, items: [VaultItem], startIndex: Int) {
        self.model = model
        self.items = items
        _index = State(initialValue: startIndex)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            TabView(selection: $index) {
                ForEach(items.indices, id: \.self) { i in
                    ViewerPage(model: model, item: items[i], active: i == index)
                        .tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()
            .onTapGesture { withAnimation { chromeHidden.toggle() } }
        }
        .overlay(alignment: .top) {
            if !chromeHidden {
                HStack(spacing: 12) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.system(size: 17, weight: .semibold))
                            .frame(width: 40, height: 40)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .accessibilityLabel(Text("Close"))
                    .accessibilityIdentifier("viewer.close")
                    Spacer()
                    Text(items.indices.contains(index) ? items[index].name : "")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button { share() } label: {
                        Group {
                            if sharing {
                                ProgressView().tint(.white)
                            } else {
                                Image(systemName: "square.and.arrow.up").font(.system(size: 17, weight: .semibold))
                            }
                        }
                        .frame(width: 40, height: 40)
                        .background(.ultraThinMaterial, in: Circle())
                    }
                    .disabled(sharing)
                    .accessibilityLabel(Text("Share or Save"))
                    .accessibilityIdentifier("viewer.share")
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
        }
        .sheet(isPresented: Binding(get: { shareURLs != nil }, set: { if !$0 { cleanShare() } })) {
            if let urls = shareURLs {
                ShareSheet(urls: urls) { cleanShare() }
                    .presentationDetents([.medium, .large])
            }
        }
        .preferredColorScheme(.dark)
    }

    private func share() {
        guard items.indices.contains(index), !sharing else { return }
        let id = items[index].id
        sharing = true
        Task {
            let urls = await model.exportToTemp([id])
            sharing = false
            if !urls.isEmpty { shareURLs = urls }
        }
    }

    private func cleanShare() {
        for url in shareURLs ?? [] { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        shareURLs = nil
    }
}

private struct ViewerPage: View {
    @ObservedObject var model: VaultModel
    let item: VaultItem
    let active: Bool

    private enum Content {
        case image(UIImage)
        case pdf(PDFDocument)
        case player(AVPlayer, URL)
        case document(URL)
        case failed
    }

    @State private var content: Content?

    var body: some View {
        Group {
            switch content {
            case .none:
                ProgressView().tint(.white)
            case .image(let image):
                ZoomableImage(image: image)
            case .pdf(let document):
                PDFKitView(document: document)
            case .player(let player, _):
                VideoPlayer(player: player)
            case .document(let url):
                QuickLookView(url: url)
            case .failed:
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                    Text("This file can't be shown.")
                }
                .foregroundStyle(Theme.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: active) {
            if active && content == nil { await load() }
            if !active, case .player(let player, _) = content { player.pause() }
        }
        .onDisappear { unload() }
    }

    private func load() async {
        do {
            switch item.kind {
            case .image:
                let data = try await model.data(for: item.id)
                let image = await Task.detached { UIImage(data: data)?.preparingForDisplay() }.value
                content = image.map(Content.image) ?? .failed
            case .pdf:
                let data = try await model.data(for: item.id)
                content = PDFDocument(data: data).map(Content.pdf) ?? .failed
            case .video, .audio:
                // Play sound even with the ring switch on silent, like Photos.
                try? AVAudioSession.sharedInstance().setCategory(.playback)
                let url = try await model.tempFile(for: item.id)
                content = .player(AVPlayer(url: url), url)
            case .document, .folder:
                content = .document(try await model.tempFile(for: item.id))
            }
        } catch {
            content = .failed
        }
    }

    private func unload() {
        switch content {
        case .player(let player, let url):
            player.pause()
            player.replaceCurrentItem(with: nil)
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        case .document(let url):
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        default:
            break
        }
        content = nil
    }
}

private struct ZoomableImage: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 5
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.backgroundColor = .black
        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            imageView.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            imageView.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
        ])
        context.coordinator.imageView = imageView
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)
        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var imageView: UIImageView?

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        @objc func doubleTapped(_ gesture: UITapGestureRecognizer) {
            guard let scroll = gesture.view as? UIScrollView else { return }
            if scroll.zoomScale > 1 {
                scroll.setZoomScale(1, animated: true)
            } else {
                let point = gesture.location(in: imageView)
                let size = CGSize(width: scroll.bounds.width / 2.5, height: scroll.bounds.height / 2.5)
                scroll.zoom(to: CGRect(origin: CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2), size: size),
                            animated: true)
            }
        }
    }
}

private struct PDFKitView: UIViewRepresentable {
    let document: PDFDocument

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.backgroundColor = .black
        view.document = document
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {}
}

private struct QuickLookView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    }
}
