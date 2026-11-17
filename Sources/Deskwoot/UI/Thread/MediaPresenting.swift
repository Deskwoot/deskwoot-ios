#if canImport(UIKit)
import PhotosUI
import QuickLook
import UIKit
import UniformTypeIdentifiers

/// A file the visitor picked, ready to upload.
struct PickedFile {
    let source: UploadSource
    let name: String
    let mimeType: String
    /// A small image for the pending row, for photos.
    let preview: UIImage?
}

/// The paperclip's native menu (photo library, camera, files). The
/// photo picker and the document picker need no permission; the camera
/// shows only when the app declares `NSCameraUsageDescription`.
@MainActor
final class AttachmentPicker: NSObject, PHPickerViewControllerDelegate, UIDocumentPickerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    weak var presenter: UIViewController?
    var allowedTypes: [String] = []
    var onPick: ((PickedFile) -> Void)?

    /// The camera entry's condition: the app declares the camera's use and
    /// the device has one (a simulator has none). Tests replace it.
    static var cameraUsable: @MainActor () -> Bool = {
        Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil
            && UIImagePickerController.isSourceTypeAvailable(.camera)
    }

    func menu(strings: Strings) -> UIMenu {
        var actions = [
            UIAction(title: strings(.attachPhotoLibrary), image: UIImage(systemName: "photo.on.rectangle")) { [weak self] _ in self?.showPhotos() },
        ]
        if Self.cameraUsable() {
            actions.append(UIAction(title: strings(.attachCamera), image: UIImage(systemName: "camera")) { [weak self] _ in self?.showCamera() })
        }
        actions.append(UIAction(title: strings(.attachFiles), image: UIImage(systemName: "folder")) { [weak self] _ in self?.showFiles() })
        for (action, identifier) in zip(actions, ["deskwoot.attach.photos", "deskwoot.attach.camera", "deskwoot.attach.files"]) {
            action.accessibilityIdentifier = identifier
        }
        if actions.count == 2 { actions[1].accessibilityIdentifier = "deskwoot.attach.files" }
        return UIMenu(children: actions)
    }

    private func showPhotos() {
        var configuration = PHPickerConfiguration()
        configuration.selectionLimit = 1
        configuration.filter = .images
        // HEIC photos arrive as JPEG, which every inbox can show.
        configuration.preferredAssetRepresentationMode = .compatible
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        presenter?.present(picker, animated: true)
    }

    private func showCamera() {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = self
        presenter?.present(picker, animated: true)
    }

    private func showFiles() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: Self.contentTypes(for: allowedTypes), asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        presenter?.present(picker, animated: true)
    }

    /// The document picker's filter from the inbox's MIME patterns; a
    /// pattern without a matching type opens everything (the engine still
    /// checks the file before it goes out).
    static func contentTypes(for patterns: [String]) -> [UTType] {
        if patterns.isEmpty { return [.item] }
        var types: [UTType] = []
        for raw in patterns {
            let pattern = raw.lowercased().trimmingCharacters(in: .whitespaces)
            switch pattern {
            case "*", "*/*": return [.item]
            case "image/*": types.append(.image)
            case "video/*": types.append(.movie)
            case "audio/*": types.append(.audio)
            case "text/*": types.append(.text)
            default:
                if pattern.hasSuffix("*") { return [.item] }
                if let type = UTType(mimeType: pattern) { types.append(type) }
            }
        }
        return types.isEmpty ? [.item] : types
    }

    // MARK: Photos

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider else { return }
        let suggested = provider.suggestedName
        provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] url, _ in
            // On the provider's own queue: the file goes away when this
            // returns, so it is read, made upright and free of its location
            // (scaled to 2560 px when larger) here; no copy stays on disk.
            // A picture ImageIO cannot read goes as it is.
            guard let url, let original = try? Data(contentsOf: url) else { return }
            let type = UTType(filenameExtension: url.pathExtension)
            let prepared = PhotoScaler.prepare(original, suggestedName: suggested) ?? PhotoScaler.Prepared(
                data: original, mimeType: type?.preferredMIMEType ?? "application/octet-stream",
                fileName: PhotoScaler.fileName(suggested, extension: type?.preferredFilenameExtension ?? url.pathExtension)
            )
            let preview = MediaLoader.downsample(prepared.data, maxPixel: 600)
            Task { @MainActor [weak self] in
                self?.onPick?(PickedFile(source: .data(prepared.data), name: prepared.fileName, mimeType: prepared.mimeType, preview: preview))
            }
        }
    }

    // MARK: Camera

    nonisolated func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        let image = info[.originalImage] as? UIImage
        MainActor.assumeIsolated {
            picker.dismiss(animated: true)
            guard let image else { return }
            let onPick = self.onPick
            Task {
                // Drawn upright at most 2560 px and encoded off the main thread.
                let jpeg = await Task.detached(priority: .userInitiated) { AttachmentPicker.scaledJPEG(image) }.value
                guard let jpeg else { return }
                let preview = await Task.detached(priority: .userInitiated) { MediaLoader.downsample(jpeg, maxPixel: 600) }.value
                onPick?(PickedFile(source: .data(jpeg), name: "photo.jpg", mimeType: "image/jpeg", preview: preview))
            }
        }
    }

    nonisolated func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        MainActor.assumeIsolated { picker.dismiss(animated: true) }
    }

    // MARK: Files

    nonisolated func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        MainActor.assumeIsolated {
            guard let url = urls.first else { return }
            deliver(url: url)
        }
    }

    private func deliver(url: URL) {
        let type = UTType(filenameExtension: url.pathExtension)
        let mime = type?.preferredMIMEType ?? "application/octet-stream"
        let isImage = type?.conforms(to: .image) ?? false
        let name = url.lastPathComponent
        let onPick = self.onPick
        Task {
            guard isImage else {
                onPick?(PickedFile(source: .fileURL(url), name: name, mimeType: mime, preview: nil))
                return
            }
            // A picture chosen as a file follows the photos' rule:
            // upright and without its location when it carries one or needs
            // scaling, else as it is.
            let picked = await Task.detached(priority: .userInitiated) { AttachmentPicker.preparePictureFile(url, name: name, mimeType: mime) }.value
            onPick?(picked)
        }
    }

    /// A picture file as it goes out (off the main thread).
    nonisolated static func preparePictureFile(_ url: URL, name: String, mimeType: String) -> PickedFile {
        guard let original = try? Data(contentsOf: url) else {
            return PickedFile(source: .fileURL(url), name: name, mimeType: mimeType, preview: nil)
        }
        let preview = MediaLoader.downsample(original, maxPixel: 600)
        guard let prepared = PhotoScaler.prepare(original, suggestedName: name), prepared.data != original else {
            return PickedFile(source: .fileURL(url), name: name, mimeType: mimeType, preview: preview)
        }
        UploadCopies.remove(url)
        return PickedFile(source: .data(prepared.data), name: prepared.fileName, mimeType: prepared.mimeType, preview: preview)
    }

    /// The camera's photo drawn upright at most 2560 px on its long side,
    /// as JPEG 0.85. `UIGraphicsImageRenderer` works off the main thread.
    nonisolated static func scaledJPEG(_ image: UIImage) -> Data? {
        let size = PhotoScaler.scaled(CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let drawn = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return drawn.cgImage.flatMap(PhotoScaler.jpeg)
    }
}

/// An image in full screen: pinch and double tap to zoom, share, close.
final class ImageViewerViewController: UIViewController, UIScrollViewDelegate {
    private let scroll = UIScrollView()
    private let imageView = UIImageView()
    private let close = CircleButton(.close, size: CGSize(width: 44, height: 44), iconSize: 20, stroke: 2)
    private let share = UIButton(type: .system)
    private let media: MediaLoader
    private let key: String
    private let link: String
    private let name: String
    private let strings: Strings
    private var loadTask: Task<Void, Never>?
    /// The picture that opened the viewer: VoiceOver's focus goes back to
    /// it when the viewer closes.
    weak var returnFocus: UIView?

    init(media: MediaLoader, key: String, link: String, name: String, placeholder: UIImage?, strings: Strings) {
        self.media = media
        self.key = key
        self.link = link
        self.name = name
        self.strings = strings
        super.init(nibName: nil, bundle: nil)
        imageView.image = placeholder
        modalPresentationStyle = .fullScreen
        modalTransitionStyle = .crossDissolve
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit { loadTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.accessibilityIdentifier = "deskwoot.imageViewer"
        // Nothing under the viewer is reachable while it shows.
        view.accessibilityViewIsModal = true
        scroll.delegate = self
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 4
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        imageView.contentMode = .scaleAspectFit
        imageView.isAccessibilityElement = true
        imageView.accessibilityTraits = .image
        imageView.accessibilityLabel = name.isEmpty ? strings(.imageLabel) : name
        scroll.addSubview(imageView)
        view.addSubview(scroll)
        close.restBackground = UIColor.white.withAlphaComponent(0.16)
        close.glyph.tintColor = .white
        close.accessibilityLabel = strings(.close)
        close.accessibilityIdentifier = "deskwoot.imageViewer.close"
        close.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
        share.setImage(UIImage(systemName: "square.and.arrow.up"), for: .normal)
        share.tintColor = .white
        share.accessibilityLabel = strings(.share)
        share.accessibilityIdentifier = "deskwoot.imageViewer.share"
        share.addAction(UIAction { [weak self] _ in self?.shareImage() }, for: .touchUpInside)
        view.addSubview(close)
        view.addSubview(share)
        for item in [scroll, close, share] { item.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            close.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            close.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            share.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            share.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            share.widthAnchor.constraint(equalToConstant: 44),
            share.heightAnchor.constraint(equalToConstant: 44),
        ])
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)
        let swipeDown = UISwipeGestureRecognizer(target: self, action: #selector(swipedDown))
        swipeDown.direction = .down
        scroll.addGestureRecognizer(swipeDown)
        let pixels = max(UIScreen.main.bounds.width, UIScreen.main.bounds.height) * UIScreen.main.scale
        loadTask = Task { @MainActor [weak self, media, key, link] in
            let image = await media.image(key: key, link: link, maxPixel: pixels)
            guard let self, let image else { return }
            self.imageView.image = image
            self.view.setNeedsLayout()
        }
    }

    override var prefersStatusBarHidden: Bool { true }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        AccessibilityFocus.moveTo(imageView)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil {
            AccessibilityFocus.moveTo(returnFocus)
        }
    }

    override func accessibilityPerformEscape() -> Bool {
        dismiss(animated: true)
        return true
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard scroll.zoomScale == 1 else { return }
        imageView.frame = scroll.bounds
        scroll.contentSize = scroll.bounds.size
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    @objc private func toggleZoom(_ tap: UITapGestureRecognizer) {
        if scroll.zoomScale > 1 {
            scroll.setZoomScale(1, animated: true)
        } else {
            let point = tap.location(in: imageView)
            scroll.zoom(to: CGRect(x: point.x - 60, y: point.y - 60, width: 120, height: 120), animated: true)
        }
    }

    @objc private func swipedDown() {
        if scroll.zoomScale == 1 { dismiss(animated: true) }
    }

    private func shareImage() {
        guard let image = imageView.image else { return }
        let sheet = UIActivityViewController(activityItems: [image], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = share
        present(sheet, animated: true)
    }
}

/// Any other file opens in Quick Look (the system's preview, with sharing).
final class FilePreviewSource: NSObject, QLPreviewControllerDataSource, QLPreviewControllerDelegate {
    let url: URL

    init(url: URL) { self.url = url }

    /// The named copy was only for this screen.
    nonisolated func previewControllerDidDismiss(_ controller: QLPreviewController) {
        MediaLoader.removeFileCopy(url)
    }

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
        url as NSURL
    }
}
#endif
