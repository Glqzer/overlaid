import SwiftUI

/// The reference photo and how it sits over the viewfinder. Persists between launches.
@MainActor
final class OverlayModel: ObservableObject {
    static let scaleRange: ClosedRange<CGFloat> = 0.25...4

    @Published private(set) var image: UIImage?
    @Published var isVisible = true
    /// 0 = solid, 1 = invisible.
    @Published var transparency: Double { didSet { defaults.set(transparency, forKey: "transparency") } }
    /// 1 = the whole photo fits exactly inside the viewfinder.
    @Published var scale: CGFloat { didSet { defaults.set(Double(scale), forKey: "scale") } }
    /// Offset from centre, as a fraction of the viewfinder's width and height.
    @Published var offset: CGSize {
        didSet {
            defaults.set(Double(offset.width), forKey: "offsetX")
            defaults.set(Double(offset.height), forKey: "offsetY")
        }
    }

    private let defaults = UserDefaults.standard
    private let fileURL = URL.documentsDirectory.appending(path: "overlay.png")

    init() {
        transparency = defaults.object(forKey: "transparency") as? Double ?? 0.5
        scale = CGFloat(defaults.object(forKey: "scale") as? Double ?? 1)
        offset = CGSize(width: defaults.double(forKey: "offsetX"), height: defaults.double(forKey: "offsetY"))
        image = UIImage(contentsOfFile: fileURL.path)
    }

    /// Returns false if the data isn't a readable image.
    func load(_ data: Data) async -> Bool {
        let url = fileURL
        let prepared = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let original = UIImage(data: data) else { return nil }
            let image = original.normalized(maxDimension: 2048)
            try? image.pngData()?.write(to: url, options: .atomic)
            return image
        }.value
        guard let prepared else { return false }
        image = prepared
        isVisible = true
        resetPlacement()
        return true
    }

    func remove() {
        image = nil
        try? FileManager.default.removeItem(at: fileURL)
        resetPlacement()
    }

    func resetPlacement() {
        scale = 1
        offset = .zero
    }

    /// Keeps the photo's centre inside the viewfinder so it can't get lost.
    static func clamp(_ offset: CGSize) -> CGSize {
        CGSize(width: min(max(offset.width, -0.5), 0.5), height: min(max(offset.height, -0.5), 0.5))
    }

    static func clamp(_ scale: CGFloat) -> CGFloat {
        min(max(scale, scaleRange.lowerBound), scaleRange.upperBound)
    }
}

private extension UIImage {
    /// Redraws upright (baking in EXIF rotation) and no larger than `maxDimension`.
    func normalized(maxDimension: CGFloat) -> UIImage {
        let ratio = min(1, maxDimension / max(size.width, size.height))
        let target = CGSize(width: size.width * ratio, height: size.height * ratio)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: target))
        }
    }
}
