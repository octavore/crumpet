import Foundation

#if canImport(UIKit)
  import UIKit
#elseif canImport(AppKit)
  import AppKit
#endif

/// Text attachment that shows a block image in `MarkdownText`. The image is
/// scaled down to the width of its line and keeps its aspect ratio.
final class ImageAttachment: NSTextAttachment {
  convenience init(picture: PlatformImage) {
    self.init(data: nil, ofType: nil)
    image = picture
  }

  override func attachmentBounds(
    for textContainer: NSTextContainer?, proposedLineFragment lineFrag: CGRect,
    glyphPosition position: CGPoint, characterIndex charIndex: Int
  ) -> CGRect {
    guard let image else { return .zero }
    let size = ImageStore.displaySize(of: image, maxWidth: lineFrag.width)
    return CGRect(origin: .zero, size: size)
  }
}
