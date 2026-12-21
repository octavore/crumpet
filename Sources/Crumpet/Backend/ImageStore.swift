import Foundation

#if canImport(UIKit)
  import UIKit
#elseif canImport(AppKit)
  import AppKit
#endif

/// Loads and caches the pictures that block images display. Owned by
/// `EditorLayoutManager`, which draws them, and shared with the coordinator,
/// which sizes their lines.
///
/// Used only on the main thread: layout, drawing, and the load callbacks all
/// run there. Loading itself runs off the main thread.
final class ImageStore: @unchecked Sendable {
  typealias Provider = @Sendable (String) async -> Data?

  /// Space above and below a displayed image, inside its line.
  static let verticalPadding: CGFloat = 8
  /// The corner radius a displayed image is clipped to.
  static let cornerRadius: CGFloat = 6

  /// Loads image bytes from the destination as written in the Markdown.
  /// When nil, no image is loaded.
  var provider: Provider?
  /// Called with the source of each image that finishes loading.
  var onLoad: (@MainActor (String) -> Void)?

  /// Seconds after a failed load before a source is loaded again.
  static let retryInterval: TimeInterval = 30

  private var images: [String: PlatformImage] = [:]
  private var loading: Set<String> = []
  private var failures: [String: Date] = [:]

  /// The picture for `source`, or nil while it loads or if it failed to
  /// load. The first call for a source starts its load. A call at least
  /// `retryInterval` seconds after a failed load starts another load.
  /// Always nil without a `provider`.
  func image(for source: String) -> PlatformImage? {
    if let image = images[source] { return image }
    guard let provider, !loading.contains(source) else { return nil }
    if let failed = failures[source], Date().timeIntervalSince(failed) < Self.retryInterval {
      return nil
    }
    loading.insert(source)
    load(source, with: provider)
    return nil
  }

  /// The size an image lays out at: its natural size in points, scaled down
  /// to fit `maxWidth`.
  static func displaySize(of image: PlatformImage, maxWidth: CGFloat) -> CGSize {
    let size = image.size
    guard size.width > 0, size.height > 0, maxWidth > 0 else { return .zero }
    let width = min(size.width, maxWidth)
    return CGSize(width: width, height: (size.height * width / size.width).rounded())
  }

  /// Load `http`, `https`, and `file` URLs. Any other destination, including
  /// a relative path, loads nothing. Used if URL image loading is enabled and
  /// the host supplies no provider.
  static func loadURL(_ source: String) async -> Data? {
    guard let url = URL(string: source), let scheme = url.scheme?.lowercased() else { return nil }
    switch scheme {
    case "http", "https":
      return try? await URLSession.shared.data(from: url).0
    case "file":
      return try? Data(contentsOf: url)
    default:
      return nil
    }
  }

  private func load(_ source: String, with provider: @escaping Provider) {
    Task {
      let data = await provider(source)
      await MainActor.run { self.finish(source, data: data) }
    }
  }

  @MainActor
  private func finish(_ source: String, data: Data?) {
    loading.remove(source)
    guard let data, let image = PlatformImage(data: data) else {
      failures[source] = Date()
      return
    }
    failures[source] = nil
    images[source] = image
    onLoad?(source)
  }
}
