import Foundation

/// Fenced code blocks found by pairing fence lines. List editing commands
/// shift a block as a unit. Pairing by text keeps a block whole while its
/// indentation is being edited, where the parse tree can end it early.
enum FenceLines {
  /// Line ranges of the fenced code blocks in `source`, from the start of the
  /// opening line to the end of the closing line. A fence line is optional
  /// indentation, then three or more backticks or tildes. Fence lines pair up
  /// in order. An unclosed block runs to the end of the text.
  static func blocks(in source: NSString) -> [NSRange] {
    var blocks: [NSRange] = []
    var open: Int?
    var location = 0
    while location < source.length {
      let line = source.paragraphRange(for: NSRange(location: location, length: 0))
      location = NSMaxRange(line)
      guard isFence(line, in: source) else { continue }
      if let start = open {
        blocks.append(NSRange(location: start, length: NSMaxRange(line) - start))
        open = nil
      } else {
        open = line.location
      }
    }
    if let start = open {
      blocks.append(NSRange(location: start, length: source.length - start))
    }
    return blocks
  }

  /// Whether `line` is optional indentation, then three or more backticks or
  /// tildes.
  private static func isFence(_ line: NSRange, in source: NSString) -> Bool {
    let end = NSMaxRange(line)
    var index = line.location
    while index < end, ListMarker.isSpace(source.character(at: index)) { index += 1 }
    guard index < end else { return false }
    let character = source.character(at: index)
    guard character == 0x60 || character == 0x7E else { return false }  // ` ~
    let start = index
    while index < end, source.character(at: index) == character { index += 1 }
    return index - start >= 3
  }
}
