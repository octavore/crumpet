#if canImport(AppKit)
  import AppKit
  import SwiftUI
  import XCTest

  @testable import Crumpet

  /// Lays out fenced code through the real TextKit 1 stack and checks that
  /// every character of the code is drawn.
  @MainActor
  final class FenceGlyphLayoutTests: XCTestCase {
    private nonisolated(unsafe) static var coordinatorKey = 0
    private nonisolated(unsafe) static var storageKey = 0
    /// Whether the deferred whole-document reparse runs before layout checks.
    private static let settleBeforeChecks = false

    private func makeStack(_ markdown: String) -> NSTextView {
      var backing = markdown
      let binding = Binding(get: { backing }, set: { backing = $0 })
      let coordinator = TextViewEditor.Coordinator(text: binding, commands: EditorCommands())
      let storage = NSTextStorage(string: markdown)
      let layoutManager = EditorLayoutManager()
      storage.addLayoutManager(layoutManager)
      let container = NSTextContainer(
        size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
      container.widthTracksTextView = true
      layoutManager.addTextContainer(container)
      let tv = NSTextView(
        frame: NSRect(x: 0, y: 0, width: 600, height: 800), textContainer: container)
      storage.delegate = coordinator.highlighter
      layoutManager.delegate = coordinator
      coordinator.textView = tv
      coordinator.storage = storage
      coordinator.highlighter.highlight(storage)
      layoutManager.ensureLayout(for: container)
      objc_setAssociatedObject(tv, &Self.coordinatorKey, coordinator, .OBJC_ASSOCIATION_RETAIN)
      objc_setAssociatedObject(tv, &Self.storageKey, storage, .OBJC_ASSOCIATION_RETAIN)
      return tv
    }

    /// Indices of the lines that open, hold, or close a fenced code block, and
    /// whether every code line is indented at least as far as its fence.
    private func fenceLines(_ lines: [String]) -> (indices: Set<Int>, intact: Bool) {
      var indices = Set<Int>()
      var intact = true
      var fenceIndent: Int?
      for (index, line) in lines.enumerated() {
        let trimmed = line.drop { $0 == " " }
        let indent = line.count - trimmed.count
        if trimmed.hasPrefix("```") {
          indices.insert(index)
          fenceIndent = fenceIndent == nil ? indent : nil
        } else if let open = fenceIndent {
          indices.insert(index)
          if !trimmed.isEmpty, indent < open { intact = false }
        }
      }
      return (indices, intact && fenceIndent == nil)
    }

    /// X offset of the first visible character of each line, nil for a blank line.
    private func textOffsets(_ tv: NSTextView) -> [CGFloat?] {
      let manager = tv.layoutManager!
      manager.ensureLayout(for: tv.textContainer!)
      let text = tv.string as NSString
      var offsets: [CGFloat?] = []
      text.enumerateSubstrings(
        in: NSRange(location: 0, length: text.length), options: [.byLines, .substringNotRequired]
      ) { _, range, _, _ in
        var index = range.location
        while index < NSMaxRange(range), [0x20, 0x09].contains(text.character(at: index)) {
          index += 1
        }
        guard index < NSMaxRange(range) else {
          offsets.append(nil)
          return
        }
        let glyph = manager.glyphIndexForCharacter(at: index)
        let fragment = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        offsets.append(fragment.minX + manager.location(forGlyphAt: glyph).x)
      }
      return offsets
    }

    /// Lines of the document that are list items outside a fence, with the
    /// character index of the marker.
    private func listMarkers(_ text: NSString) -> [(line: Int, index: Int, indent: Int)] {
      var result: [(line: Int, index: Int, indent: Int)] = []
      var inFence = false
      var line = 0
      text.enumerateSubstrings(
        in: NSRange(location: 0, length: text.length), options: [.byLines]
      ) { substring, range, _, _ in
        defer { line += 1 }
        guard let substring else { return }
        let trimmed = substring.drop { $0 == " " }
        if trimmed.hasPrefix("```") {
          inFence.toggle()
          return
        }
        guard !inFence, trimmed.count >= 2, "-*+".contains(trimmed.first!),
          trimmed.dropFirst().first == " "
        else { return }
        let indent = substring.count - trimmed.count
        result.append((line, range.location + indent, indent))
      }
      return result
    }

    /// Enter after a nested item, then shift-tab: the new item moves left to its
    /// parent's level, and the lines after it stay where they are. The layout
    /// matches a fresh load right after the edit, without waiting for the reparse.
    func testEnterThenBacktabKeepsFollowingLines() {
      let head =
        "- axo\n    - global env?\n    - fix punctuation\n    - task line should be customizable"
      let tail = "\n    ```\n    ⋆✧ axo: dev\n    ```\n    - password should wrap\n"
      let tv = makeStack(head + tail)
      let coordinator =
        objc_getAssociatedObject(tv, &Self.coordinatorKey) as? TextViewEditor.Coordinator
      let caret = (head as NSString).length
      tv.setSelectedRange(NSRange(location: caret, length: 0))
      let before = textOffsets(tv)
      _ = coordinator?.textView(tv, doCommandBy: #selector(NSResponder.insertNewline(_:)))
      let afterEnter = textOffsets(tv)
      _ = coordinator?.shiftListIndent(outdent: true)
      let afterTab = textOffsets(tv)
      let fresh = textOffsets(makeStack(tv.string))
      XCTAssertEqual(afterTab.count, fresh.count)
      for index in 0..<min(afterTab.count, fresh.count) {
        XCTAssertEqual(afterTab[index] ?? -1, fresh[index] ?? -1, accuracy: 0.5, "line \(index)")
      }
      // The new item is line 4. It sits left of its former level.
      XCTAssertLessThan(afterTab[4]!, afterEnter[4]! - 1)
      // The fence does not move.
      XCTAssertEqual(afterTab[5]!, before[4]!, accuracy: 0.5)
      // The password item below the fence does not move.
      XCTAssertEqual(afterTab[8]!, before[7]!, accuracy: 0.5)
    }

    /// Removing the line break after a nested fence keeps its closing line in
    /// place, without waiting for the reparse.
    func testRemovingLineBreakAfterFenceKeepsClosingLine() {
      let doc =
        "- one\n- two\n  ```\n  code\n  ```\n- three\n    - four\n      ```\n      deep\n      ```\n"
      let tv = makeStack(doc)
      tv.setSelectedRange(NSRange(location: (doc as NSString).length, length: 0))
      tv.deleteBackward(nil)
      let edited = textOffsets(tv)
      let fresh = textOffsets(makeStack(tv.string))
      XCTAssertEqual(edited.count, fresh.count)
      for index in 0..<min(edited.count, fresh.count) {
        XCTAssertEqual(edited[index] ?? -1, fresh[index] ?? -1, accuracy: 0.5, "line \(index)")
      }
    }

    /// Content under an empty item lines up like content under an item with text.
    func testEmptyItemContentAlignsLikeFilledItem() {
      let filled = textOffsets(makeStack("- axo\n  more\n    ```\n    c\n    ```\n"))
      let empty = textOffsets(makeStack("- \n  more\n    ```\n    c\n    ```\n"))
      XCTAssertEqual(filled.count, empty.count)
      for index in 0..<min(filled.count, empty.count) {
        XCTAssertEqual(filled[index] ?? -1, empty[index] ?? -1, accuracy: 0.5, "line \(index)")
      }
    }

    /// Lines whose first visible character is drawn as a list bullet.
    private func bulletLines(_ tv: NSTextView) -> Set<Int> {
      let text = tv.string as NSString
      var result = Set<Int>()
      var line = 0
      text.enumerateSubstrings(
        in: NSRange(location: 0, length: text.length), options: [.byLines, .substringNotRequired]
      ) { _, range, _, _ in
        defer { line += 1 }
        var index = range.location
        while index < NSMaxRange(range), text.character(at: index) == 0x20 { index += 1 }
        if index < NSMaxRange(range),
          tv.textStorage!.attribute(.listBulletMarker, at: index, effectiveRange: nil) != nil
        {
          result.insert(line)
        }
      }
      return result
    }

    /// Indenting and outdenting lists that hold fenced code keeps markers drawn
    /// and moves visible text only in the direction of the shift.
    func testListFenceLayoutRandomIndentation() {
      struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
          state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
          return state
        }
      }
      let documents = [
        "- axo\n    - global env?\n    - task line\n    ```\n    ⋆✧ axo: dev\n    ⋆✧ run ✧⋆\n    ```\n    - wrap\n",
        "- one\n- two\n  ```\n  code\n  more\n  ```\n- three\n    - four\n      ```\n      deep\n      ```\n",
        "1. one\n2. two\n   ```swift\n   let a = 1\n   ```\n3. three\n- bullet\n  ```\n  x\n  ```\n",
      ]
      let operations = ["enter", "dash", "tab", "tab", "backtab", "backtab", "char", "back"]
      var failures = 0
      for (docIndex, document) in documents.enumerated() {
        for seed in UInt64(1)...40 {
          var random = Generator(state: seed &* 7919 &+ UInt64(docIndex))
          let tv = makeStack(document)
          let coordinator =
            objc_getAssociatedObject(tv, &Self.coordinatorKey) as? TextViewEditor.Coordinator
          let storage = tv.textStorage!
          var log: [String] = []
          for _ in 0..<20 where failures < 12 {
            let source = tv.string as NSString
            let lines = source.components(separatedBy: "\n")
            let line = Int.random(in: 0..<lines.count, using: &random)
            let offset = lines[..<line].reduce(0) { $0 + ($1 as NSString).length + 1 }
            let caret = offset + (lines[line] as NSString).length
            tv.setSelectedRange(NSRange(location: min(caret, source.length), length: 0))
            var operation = operations.randomElement(using: &random)!
            // Typing keeps fences well formed. Only indentation changes may break them.
            if !["tab", "backtab"].contains(operation),
              fenceLines(lines).indices.contains(line)
            {
              operation = "tab"
            }
            log.append("\(operation)@\(line)")
            let beforeText = source.components(separatedBy: "\n")
            let before = textOffsets(tv)
            let beforeBullets = bulletLines(tv)
            // Shifts read code blocks from the tree. A fence the tree does not
            // read as a fenced block, such as one under an empty item that
            // reads as a setext underline, is not shifted as a unit.
            var treeReadsFences = true
            if operation == "tab" || operation == "backtab" {
              coordinator?.highlighter.flushPendingParse(storage)
              for index in fenceLines(lines).indices {
                let lineStart = lines[..<index].reduce(0) { $0 + ($1 as NSString).length + 1 }
                let indent = lines[index].prefix { $0 == " " }.count
                if coordinator?.highlighter.fencedBlockStart(at: lineStart + indent) == nil {
                  treeReadsFences = false
                }
              }
            }
            switch operation {
            case "enter":
              _ = coordinator?.textView(tv, doCommandBy: #selector(NSResponder.insertNewline(_:)))
            case "dash": tv.insertText("\n- x", replacementRange: tv.selectedRange())
            case "char": tv.insertText("x", replacementRange: tv.selectedRange())
            case "back": tv.deleteBackward(nil)
            case "tab": _ = coordinator?.shiftListIndent(outdent: false)
            default: _ = coordinator?.shiftListIndent(outdent: true)
            }
            if Self.settleBeforeChecks {
              coordinator?.highlighter.flushPendingParse(storage)
            }
            let after = textOffsets(tv)
            let afterBullets = bulletLines(tv)
            let afterText = (tv.string as NSString).components(separatedBy: "\n")
            func fail(_ message: String) {
              failures += 1
              XCTFail(
                "doc \(docIndex) seed \(seed) \(message) after \(log)\nBEFORE \(source.debugDescription)\nAFTER \(tv.string.debugDescription)"
              )
            }
            if operation == "tab" || operation == "backtab", treeReadsFences,
              !fenceLines(afterText).intact, fenceLines(beforeText).intact
            {
              fail("\(operation) broke a fence")
              break
            }
            if operation == "tab" || operation == "backtab", beforeText.count == afterText.count,
              before.count == after.count, before.count <= beforeText.count
            {
              for index in 0..<after.count {
                guard let old = before[index], let new = after[index] else { continue }
                // A line that becomes or stops being a list item changes kind.
                if beforeBullets.contains(index) != afterBullets.contains(index) { continue }
                let moved = new - old
                if beforeText[index] == afterText[index] {
                  continue
                } else if operation == "tab", moved < -0.5 {
                  fail("line \(index) moved left \(moved) on tab")
                } else if operation == "backtab", moved > 0.5 {
                  fail("line \(index) moved right \(moved) on backtab")
                }
              }
            }
            // The edited document renders like the same text loaded fresh: the
            // same bullet markers and the same text positions.
            let fresh = makeStack(tv.string)
            let freshStorage = fresh.textStorage!
            let length = (tv.string as NSString).length
            for index in 0..<length {
              let mine = storage.attribute(.listBulletMarker, at: index, effectiveRange: nil) != nil
              let theirs =
                freshStorage.attribute(.listBulletMarker, at: index, effectiveRange: nil) != nil
              if mine != theirs {
                let highlighter = coordinator!.highlighter
                let pending = highlighter.pendingParse != nil
                let dirty = highlighter.dirtySpan
                let hasTree = highlighter.tree != nil
                fail(
                  "bullet marker at \(index) is \(mine), fresh load has \(theirs) pending=\(pending) dirty=\(String(describing: dirty)) tree=\(hasTree) op=\(operation)"
                )
                break
              }
            }
            let freshOffsets = textOffsets(fresh)
            if freshOffsets.count == after.count {
              for index in 0..<after.count {
                if let mine = after[index], let theirs = freshOffsets[index],
                  abs(mine - theirs) > 0.5
                {
                  fail("line \(index) is at \(mine), fresh load has \(theirs)")
                  break
                }
              }
            }
          }
        }
      }
    }

    /// Random edits around a fence never leave a sparkle character without a glyph.
    func testSparkleGlyphsSurviveRandomEdits() {
      struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
          state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
          return state
        }
      }
      let base =
        "- axo\n    - global env?\n    - task line\n    ```\n    ⋆✧ axo: dev\n    ⋆✧ run ✧⋆\n    ```\n    - wrap\n"
      let operations = ["enter", "dash", "tab", "backtab", "char", "back", "wait", "space"]
      for seed in UInt64(1)...40 {
        var random = Generator(state: seed)
        let tv = makeStack(base)
        let coordinator =
          objc_getAssociatedObject(tv, &Self.coordinatorKey) as? TextViewEditor.Coordinator
        let manager = tv.layoutManager!
        var log: [String] = []
        for _ in 0..<25 {
          let source = tv.string as NSString
          let lines = source.components(separatedBy: "\n")
          let line = Int.random(in: 0..<lines.count, using: &random)
          let offset = lines[..<line].reduce(0) { $0 + ($1 as NSString).length + 1 }
          let caret = offset + (lines[line] as NSString).length
          tv.setSelectedRange(NSRange(location: min(caret, source.length), length: 0))
          let operation = operations.randomElement(using: &random)!
          log.append("\(operation)@\(line)")
          switch operation {
          case "enter":
            _ = coordinator?.textView(tv, doCommandBy: #selector(NSResponder.insertNewline(_:)))
          case "dash": tv.insertText("- ", replacementRange: tv.selectedRange())
          case "space": tv.insertText("    ", replacementRange: tv.selectedRange())
          case "char": tv.insertText("x", replacementRange: tv.selectedRange())
          case "tab": _ = coordinator?.shiftListIndent(outdent: false)
          case "backtab": _ = coordinator?.shiftListIndent(outdent: true)
          case "back": tv.deleteBackward(nil)
          default: RunLoop.current.run(until: Date().addingTimeInterval(0.05))
          }
          manager.ensureLayout(for: tv.textContainer!)
          let text = tv.string as NSString
          for index in 0..<text.length where [0x22C6, 0x2727].contains(text.character(at: index)) {
            let property = manager.propertyForGlyph(at: manager.glyphIndexForCharacter(at: index))
            if property.contains(.null) {
              XCTFail("seed \(seed) null glyph at \(index) after \(log)")
              return
            }
          }
        }
      }
    }

    /// Outdenting a new list item above a fence keeps the fence's fallback fonts.
    func testSparkleGlyphsAreDrawnAfterOutdent() {
      let head = "- axo\n    - fix\n    - task"
      let tail = "\n    ```\n    ⋆✧ axo: dev\n    ```\n    - wrap\n"
      let tv = makeStack(head + tail)
      let manager = tv.layoutManager!
      let coordinator =
        objc_getAssociatedObject(tv, &Self.coordinatorKey) as? TextViewEditor.Coordinator
      let caret = (head as NSString).length
      tv.setSelectedRange(NSRange(location: caret, length: 0))
      tv.insertText("\n- ", replacementRange: NSRange(location: caret, length: 0))
      XCTAssertTrue(coordinator?.shiftListIndent(outdent: true) ?? false)
      manager.ensureLayout(for: tv.textContainer!)
      let source = tv.string as NSString
      for scalar in ["⋆", "✧"] {
        let index = source.range(of: scalar).location
        let glyph = manager.glyphIndexForCharacter(at: index)
        let property = manager.propertyForGlyph(at: glyph)
        XCTAssertFalse(property.contains(.null), "\(scalar) null after outdent")
      }
    }

    /// Text inserted after the first layout keeps the fallback fonts that
    /// attribute fixing chose for characters the code font lacks.
    func testSparkleGlyphsAreDrawnAfterInsert() {
      let doc = "- axo\n    - a\n    ```\n    ⋆✧ axo: dev\n    ```\n    - b\n"
      let tv = makeStack("")
      let manager = tv.layoutManager!
      tv.textStorage!.replaceCharacters(in: NSRange(location: 0, length: 0), with: doc)
      manager.ensureLayout(for: tv.textContainer!)
      for scalar in ["⋆", "✧"] {
        let index = (doc as NSString).range(of: scalar).location
        let glyph = manager.glyphIndexForCharacter(at: index)
        let property = manager.propertyForGlyph(at: glyph)
        let width = manager.boundingRect(
          forGlyphRange: NSRange(location: glyph, length: 1), in: tv.textContainer!
        ).width
        XCTAssertFalse(property.contains(.null), "\(scalar) null after insert")
        XCTAssertGreaterThan(width, 1, "\(scalar) zero width after insert")
      }
    }

    func testSparkleGlyphsAreDrawnInFence() {
      let docs = [
        "```\n⋆✧ axo: dev\n```\n",
        "- axo\n    - a\n    ```\n    ⋆✧ axo: dev\n    ```\n    - b\n",
      ]
      for doc in docs {
        let tv = makeStack(doc)
        let manager = tv.layoutManager!
        let source = doc as NSString
        for scalar in ["⋆", "✧"] {
          let index = source.range(of: scalar).location
          let glyph = manager.glyphIndexForCharacter(at: index)
          let property = manager.propertyForGlyph(at: glyph)
          let width = manager.boundingRect(
            forGlyphRange: NSRange(location: glyph, length: 1), in: tv.textContainer!
          ).width
          XCTAssertFalse(property.contains(.null), "\(scalar) null in \(doc.debugDescription)")
          XCTAssertGreaterThan(width, 1, "\(scalar) zero width in \(doc.debugDescription)")
        }
      }
    }
  }
#endif
