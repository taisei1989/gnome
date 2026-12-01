// Assertions shared by the snapshot suites: real pixel checks (size, ink, sampled token colours), never "it rendered".

import AppKit
import GnomeDesign
import Testing

@MainActor
enum Expect {
  /// Every shot has the expected size at 1x, is not blank and has more than one flat colour.
  static func rendered(
    _ shots: [Snapshot.Shot], width: Int, height: Int, minInk: Double = 0.02,
    sourceLocation: SourceLocation = #_sourceLocation
  ) {
    for shot in shots {
      #expect(
        shot.pixelsWide == width && shot.pixelsHigh == height, "\(shot.name) \(shot.mode): size",
        sourceLocation: sourceLocation)
      #expect(
        shot.inkFraction >= minInk, "\(shot.name) \(shot.mode): blank (ink \(shot.inkFraction))",
        sourceLocation: sourceLocation)
      #expect(shot.distinctColors > 4, "\(shot.name) \(shot.mode): flat", sourceLocation: sourceLocation)
      #expect(
        FileManager.default.fileExists(atPath: shot.url.path), "\(shot.name) \(shot.mode): PNG written",
        sourceLocation: sourceLocation)
    }
  }

  /// The pixel at (x, y) is `token` as `shot.mode` resolves it.
  static func pixel(
    _ shot: Snapshot.Shot, x: Int, y: Int, is token: GnomeColor, tolerance: Double = 0.02, _ note: String = "",
    sourceLocation: SourceLocation = #_sourceLocation
  ) {
    let expected = Snapshot.resolve(token.nsColor, in: shot.mode)
    let actual = shot.color(x: x, y: y)
    #expect(
      actual.isClose(to: expected, tolerance: tolerance),
      "\(shot.name) \(shot.mode) (\(x),\(y)) \(note): \(actual) is not \(token) \(expected)",
      sourceLocation: sourceLocation)
  }

  /// Some pixel of `rect` is within `tolerance` of `token`.
  static func contains(
    _ shot: Snapshot.Shot, _ token: GnomeColor, in rect: CGRect? = nil, tolerance: Double = 0.04, _ note: String = "",
    sourceLocation: SourceLocation = #_sourceLocation
  ) {
    let expected = Snapshot.resolve(token.nsColor, in: shot.mode)
    #expect(
      shot.contains(expected, in: rect, tolerance: tolerance), "\(shot.name) \(shot.mode): no \(token) pixel \(note)",
      sourceLocation: sourceLocation)
  }

  /// Some pixel of `rect` is within `tolerance` of the tag palette swatch `index` (theme independent).
  static func containsSwatch(
    _ shot: Snapshot.Shot, index: Int, in rect: CGRect? = nil, tolerance: Double = 0.04,
    sourceLocation: SourceLocation = #_sourceLocation
  ) {
    let swatches: [UInt32] = [0xe5484d, 0xf76b15, 0xf2c94c, 0x30a46c, 0x12a594, 0x3e63dd, 0x8e4ec6, 0xd6409f]
    let expected = Snapshot.SRGB(hex: swatches[index % swatches.count])
    #expect(
      shot.contains(expected, in: rect, tolerance: tolerance), "\(shot.name) \(shot.mode): no tag swatch \(index)",
      sourceLocation: sourceLocation)
  }

  /// No pixel of `rect` is any of the eight tag palette swatches.
  static func lacksSwatches(
    _ shot: Snapshot.Shot, in rect: CGRect? = nil, tolerance: Double = 0.04,
    sourceLocation: SourceLocation = #_sourceLocation
  ) {
    let swatches: [UInt32] = [0xe5484d, 0xf76b15, 0xf2c94c, 0x30a46c, 0x12a594, 0x3e63dd, 0x8e4ec6, 0xd6409f]
    for (index, hex) in swatches.enumerated() {
      #expect(
        !shot.contains(Snapshot.SRGB(hex: hex), in: rect, tolerance: tolerance),
        "\(shot.name) \(shot.mode): tag swatch \(index) in the sidebar", sourceLocation: sourceLocation)
    }
  }

  /// The leftmost x (within `rect`) whose column holds a pixel that differs from `background`.
  static func leftmostInk(_ shot: Snapshot.Shot, in rect: CGRect, background: Snapshot.SRGB, tolerance: Double = 0.08)
    -> Int?
  {
    let full = CGRect(x: 0, y: 0, width: shot.pixelsWide, height: shot.pixelsHigh).intersection(rect)
    for x in Int(full.minX)..<Int(full.maxX) {
      for y in Int(full.minY)..<Int(full.maxY)
      where !shot.color(x: x, y: y).isClose(to: background, tolerance: tolerance) {
        return x
      }
    }
    return nil
  }
}
