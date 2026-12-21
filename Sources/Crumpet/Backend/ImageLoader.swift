import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Loads image bytes for `https` and `file` destinations, for
/// `loadsURLImages`.
///
/// Requests use an ephemeral session that does not send cookies or stored
/// credentials and does not cache responses. A response loads only if its
/// type is an image and it is no larger than `maxBytes`. Redirects are followed only to `https` URLs that
/// `allows` accepts. A file loads only if it is a regular file no larger than
/// `maxBytes`.
struct ImageLoader: Sendable {
  /// Largest response or file that loads, in bytes.
  static let maxBytes = 10 * 1024 * 1024

  /// URLs that may load, after the scheme check. Also applied to redirects.
  let allows: @Sendable (URL) -> Bool

  /// Image bytes for `source`, or nil if it is not an allowed `https` or
  /// `file` URL or it fails to load.
  func load(_ source: String) async -> Data? {
    guard let url = URL(string: source) else { return nil }
    switch url.scheme?.lowercased() {
    case "https":
      guard allows(url) else { return nil }
      return await download(url)
    case "file":
      let resolved = url.resolvingSymlinksInPath()
      guard allows(url), allows(resolved) else { return nil }
      return Self.read(resolved)
    default:
      return nil
    }
  }

  private static let session: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpCookieAcceptPolicy = .never
    configuration.httpShouldSetCookies = false
    configuration.httpCookieStorage = nil
    configuration.urlCredentialStorage = nil
    configuration.urlCache = nil
    configuration.timeoutIntervalForRequest = 15
    configuration.timeoutIntervalForResource = 60
    configuration.httpAdditionalHeaders = ["User-Agent": "Crumpet", "Accept": "image/*"]
    return URLSession(configuration: configuration)
  }()

  private func download(_ url: URL) async -> Data? {
    let guardDelegate = RedirectGuard(allows: allows)
    guard
      let (bytes, response) = try? await Self.session.bytes(from: url, delegate: guardDelegate),
      let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
      Self.isImageType(http.mimeType), http.expectedContentLength <= Self.maxBytes
    else { return nil }
    var data = Data()
    if http.expectedContentLength > 0 {
      data.reserveCapacity(Int(http.expectedContentLength))
    }
    do {
      for try await byte in bytes {
        data.append(byte)
        if data.count > Self.maxBytes {
          bytes.task.cancel()
          return nil
        }
      }
    } catch {
      return nil
    }
    return data
  }

  /// Accept `image/*`, and `application/octet-stream`, which some servers send
  /// for images. The decoder checks the actual format.
  private static func isImageType(_ mimeType: String?) -> Bool {
    guard let mimeType = mimeType?.lowercased() else { return false }
    return mimeType.hasPrefix("image/") || mimeType == "application/octet-stream"
  }

  private static func read(_ url: URL) -> Data? {
    guard
      let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
      values.isRegularFile == true, let size = values.fileSize, size <= maxBytes
    else { return nil }
    return try? Data(contentsOf: url, options: .mappedIfSafe)
  }
}

/// Task delegate that follows a redirect only to an `https` URL that `allows`
/// accepts.
private final class RedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
  let allows: @Sendable (URL) -> Bool

  init(allows: @escaping @Sendable (URL) -> Bool) {
    self.allows = allows
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
  ) async -> URLRequest? {
    guard let url = request.url, url.scheme?.lowercased() == "https", allows(url) else {
      return nil
    }
    return request
  }
}

/// Decodes image bytes from any provider into a bounded bitmap.
///
/// Only PNG, JPEG, GIF, WebP, and HEIC decode. An image with more than
/// `maxPixelCount` pixels decodes to nil without being decoded. Larger
/// images are downscaled so the longer side is at most `maxPixelSize`.
enum ImageDecoder {
  static let maxPixelCount = 50_000_000
  static let maxPixelSize = 4096

  static let allowedTypes: Set<String> = [
    UTType.png.identifier, UTType.jpeg.identifier, UTType.gif.identifier,
    UTType.webP.identifier, UTType.heic.identifier,
  ]

  static func decode(_ data: Data) -> CGImage? {
    decode(data, maxPixelCount: maxPixelCount)
  }

  static func decode(_ data: Data, maxPixelCount: Int) -> CGImage? {
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    guard
      let source = CGImageSourceCreateWithData(data as CFData, options),
      let type = CGImageSourceGetType(source) as String?, allowedTypes.contains(type),
      CGImageSourceGetCount(source) > 0,
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options)
        as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0, Double(width) * Double(height) <= Double(maxPixelCount)
    else { return nil }
    let thumbnail =
      [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceThumbnailMaxPixelSize: min(maxPixelSize, max(width, height)),
      ] as CFDictionary
    return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnail)
  }
}
