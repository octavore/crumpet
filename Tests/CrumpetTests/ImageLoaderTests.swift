import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import Crumpet

/// Exercises the limits of `ImageDecoder` and `ImageLoader`. Requests are not
/// sent.
final class ImageLoaderTests: XCTestCase {
  /// Encoded image of `width` by `height` pixels in format `type`.
  private func encoded(width: Int, height: Int, type: UTType = .png) -> Data {
    let context = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(
      data as CFMutableData, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    return data as Data
  }

  private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("ImageLoaderTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url
  }

  // MARK: Decoder

  func testDecodesPNG() {
    let image = ImageDecoder.decode(encoded(width: 3, height: 2))
    XCTAssertEqual(image?.width, 3)
    XCTAssertEqual(image?.height, 2)
  }

  func testDecodesJPEG() {
    XCTAssertNotNil(ImageDecoder.decode(encoded(width: 3, height: 2, type: .jpeg)))
  }

  func testRejectsPDF() {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 10, height: 10)
    let context = CGContext(
      consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
    context.beginPDFPage(nil)
    context.fill(box)
    context.endPDFPage()
    context.closePDF()
    XCTAssertNil(ImageDecoder.decode(data as Data))
  }

  func testRejectsDataThatIsNotAnImage() {
    XCTAssertNil(ImageDecoder.decode(Data("<html></html>".utf8)))
  }

  func testRejectsImageOverThePixelLimit() {
    let data = encoded(width: 100, height: 100)
    XCTAssertNotNil(ImageDecoder.decode(data, maxPixelCount: 10_000))
    XCTAssertNil(ImageDecoder.decode(data, maxPixelCount: 9_999))
  }

  func testDownscalesLongSideToMaxPixelSize() {
    let image = ImageDecoder.decode(encoded(width: 5000, height: 10))
    XCTAssertEqual(image?.width, ImageDecoder.maxPixelSize)
  }

  // MARK: Loader

  func testLoadsOnlyHTTPSAndFile() async {
    let loader = ImageLoader(allows: { _ in true })
    let http = await loader.load("http://127.0.0.1:9/a.png")
    let relative = await loader.load("images/a.png")
    let data = await loader.load("data:image/png;base64,AAAA")
    XCTAssertNil(http)
    XCTAssertNil(relative)
    XCTAssertNil(data)
  }

  func testLoadsRegularFile() async throws {
    let file = try temporaryDirectory().appendingPathComponent("a.png")
    let png = encoded(width: 1, height: 1)
    try png.write(to: file)
    let loaded = await ImageLoader(allows: { _ in true }).load(file.absoluteString)
    XCTAssertEqual(loaded, png)
  }

  func testPolicyRejectsFile() async throws {
    let file = try temporaryDirectory().appendingPathComponent("a.png")
    try encoded(width: 1, height: 1).write(to: file)
    let loaded = await ImageLoader(allows: { !$0.isFileURL }).load(file.absoluteString)
    XCTAssertNil(loaded)
  }

  func testPolicyRejectsHTTPSWithoutRequest() async {
    let loader = ImageLoader(allows: { $0.host == "images.example.com" })
    let loaded = await loader.load("https://127.0.0.1:9/a.png")
    XCTAssertNil(loaded)
  }

  func testRejectsDirectoryAndDevice() async throws {
    let directory = try temporaryDirectory()
    let link = directory.appendingPathComponent("zero.png")
    try FileManager.default.createSymbolicLink(
      at: link, withDestinationURL: URL(fileURLWithPath: "/dev/zero"))
    let loader = ImageLoader(allows: { _ in true })
    let fromDirectory = await loader.load(directory.absoluteString)
    let fromDevice = await loader.load(link.absoluteString)
    XCTAssertNil(fromDirectory)
    XCTAssertNil(fromDevice)
  }

  func testRejectsFileOverTheSizeLimit() async throws {
    let file = try temporaryDirectory().appendingPathComponent("big.png")
    FileManager.default.createFile(atPath: file.path, contents: nil)
    let handle = try FileHandle(forWritingTo: file)
    try handle.truncate(atOffset: UInt64(ImageLoader.maxBytes + 1))
    try handle.close()
    let loaded = await ImageLoader(allows: { _ in true }).load(file.absoluteString)
    XCTAssertNil(loaded)
  }
}
