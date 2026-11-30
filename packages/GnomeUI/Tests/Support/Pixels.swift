// A snapshot bitmap decoded once. Reading a pixel through `NSBitmapImageRep.colorAt` allocates an `NSColor` and runs a
// colour conversion per pixel (about 1.3 us each, in a debug build): a 1280 x 852 window scanned twice by
// `Expect.rendered` was most of the GnomeUI suite's CPU time. A UI image holds a few thousand distinct pixel values and
// long flat runs, so the image is stored as a palette of its distinct values plus one palette index per pixel.
// Only Device RGB bitmaps (what `Snapshot` allocates) are decoded: `colorAt` reads other colour spaces another way.

import AppKit

extension Snapshot {
  struct Pixels {
    let width: Int
    let height: Int
    /// The distinct pixel values, each converted exactly as `colorAt(x:y:)?.usingColorSpace(.sRGB)` converted it.
    let palette: [SRGB]
    /// How many pixels hold each palette entry.
    private let counts: [Int]
    /// The palette index of every pixel, row by row, y down from the top (the order of `bitmapData`).
    private let indices: [UInt32]

    init(_ rep: NSBitmapImageRep) {
      precondition(
        !rep.isPlanar && rep.bitsPerSample == 8 && rep.bitsPerPixel == 32 && rep.samplesPerPixel == 4 && rep.hasAlpha
          && rep.colorSpace == .deviceRGB && rep.bitmapFormat.subtracting(.alphaNonpremultiplied).isEmpty
          && rep.bytesPerRow % 4 == 0 && rep.pixelsWide > 0 && rep.pixelsHigh > 0,
        "snapshot bitmaps are 8-bit Device RGB with the alpha last: got \(rep)")
      guard let data = rep.bitmapData else { preconditionFailure("snapshot bitmap has no pixel data") }
      let premultiplied = !rep.bitmapFormat.contains(.alphaNonpremultiplied)
      let scanned = Self.scan(data, bytesPerRow: rep.bytesPerRow, width: rep.pixelsWide, height: rep.pixelsHigh)
      width = rep.pixelsWide
      height = rep.pixelsHigh
      palette = scanned.values.map { Self.convert($0, premultiplied: premultiplied) }
      counts = scanned.counts
      indices = scanned.indices
    }

    /// The distinct raw RGBA values (in order of first appearance), how many pixels hold each, and every pixel's
    /// index into them. Flat areas dominate a UI image, so only a change of value costs a dictionary lookup.
    private static func scan(_ data: UnsafePointer<UInt8>, bytesPerRow: Int, width: Int, height: Int)
      -> (values: [UInt32], counts: [Int], indices: [UInt32])
    {
      var values: [UInt32] = []
      var counts: [Int] = []
      var lookup: [UInt32: UInt32] = [:]
      let out = UnsafeMutablePointer<UInt32>.allocate(capacity: width * height)
      defer { out.deallocate() }
      var runStart = 0
      var previousValue = UnsafeRawPointer(data).loadUnaligned(as: UInt32.self)
      var previousIndex: UInt32 = 0
      values.append(previousValue)
      counts.append(0)
      lookup[previousValue] = 0
      var y = 0
      while y < height {
        let row = UnsafeRawPointer(data + y * bytesPerRow).assumingMemoryBound(to: UInt32.self)
        var x = 0
        while x < width {
          if row[x] == previousValue {
            x += 1
            continue
          }
          let position = y * width + x
          counts[Int(previousIndex)] += position - runStart
          (out + runStart).update(repeating: previousIndex, count: position - runStart)
          runStart = position
          previousValue = row[x]
          if let known = lookup[previousValue] {
            previousIndex = known
          } else {
            previousIndex = UInt32(values.count)
            lookup[previousValue] = previousIndex
            values.append(previousValue)
            counts.append(0)
          }
          x += 1
        }
        y += 1
      }
      let total = width * height
      counts[Int(previousIndex)] += total - runStart
      (out + runStart).update(repeating: previousIndex, count: total - runStart)
      return (values, counts, Array(UnsafeBufferPointer(start: out, count: total)))
    }

    /// One raw RGBA value (byte 0 is red, byte 3 alpha: little-endian load) as `colorAt` returns it, then in sRGB.
    private static func convert(_ value: UInt32, premultiplied: Bool) -> SRGB {
      let alpha = Double(value >> 24)
      var red = Double(value & 0xff)
      var green = Double((value >> 8) & 0xff)
      var blue = Double((value >> 16) & 0xff)
      if premultiplied {
        // A fully transparent pixel is black (0, 0, 0, 0), as `colorAt` returns it.
        (red, green, blue) = alpha == 0 ? (0, 0, 0) : (red / alpha, green / alpha, blue / alpha)
      } else {
        (red, green, blue) = (red / 255, green / 255, blue / 255)
      }
      let color = NSColor(deviceRed: red, green: green, blue: blue, alpha: alpha / 255)
      guard let converted = color.usingColorSpace(.sRGB) else { return SRGB(r: 0, g: 0, b: 0, a: 0) }
      return SRGB(
        r: Double(converted.redComponent), g: Double(converted.greenComponent), b: Double(converted.blueComponent),
        a: Double(converted.alphaComponent))
    }

    private static let transparent = SRGB(r: 0, g: 0, b: 0, a: 0)

    /// The colour at (x, y), y down from the top; transparent black outside the image (as `colorAt` returned nil).
    func color(x: Int, y: Int) -> SRGB {
      guard x >= 0, y >= 0, x < width, y < height else { return Self.transparent }
      return palette[Int(indices[y * width + x])]
    }

    /// `rect` as pixel ranges, clamped to the image; nil when nothing of it is inside. Edges truncate like `Int(_:)`.
    private func span(_ rect: CGRect?) -> (xs: Range<Int>, ys: Range<Int>)? {
      let full = CGRect(x: 0, y: 0, width: width, height: height)
      let area = rect.map { $0.intersection(full) } ?? full
      guard !area.isNull, !area.isEmpty else { return nil }
      let xs = Int(area.minX)..<Int(area.maxX)
      let ys = Int(area.minY)..<Int(area.maxY)
      return xs.isEmpty || ys.isEmpty ? nil : (xs, ys)
    }

    /// Every pixel of a rectangle (clamped to the image), row by row.
    func pixels(in rect: CGRect? = nil) -> [SRGB] {
      guard let (xs, ys) = span(rect) else { return [] }
      var result: [SRGB] = []
      result.reserveCapacity(xs.count * ys.count)
      for y in ys {
        for x in xs { result.append(palette[Int(indices[y * width + x])]) }
      }
      return result
    }

    /// Number of distinct colours (quantised to 5 bits per channel).
    var distinctColors: Int { Set(palette.map(\.quantised)).count }

    /// The share of pixels that differ from the top-left pixel: 0 for a flat image.
    var inkFraction: Double {
      guard let first = indices.first else { return 0 }
      let reference = palette[Int(first)]
      var differing = 0
      for (entry, color) in palette.enumerated() where !color.isClose(to: reference, tolerance: 0.02) {
        differing += counts[entry]
      }
      return Double(differing) / Double(indices.count)
    }

    /// True if some pixel in `rect` is within `tolerance` of `expected`.
    func contains(_ expected: SRGB, in rect: CGRect?, tolerance: Double) -> Bool {
      let close = palette.map { $0.isClose(to: expected, tolerance: tolerance) }
      guard let (xs, ys) = span(rect) else { return false }
      if rect == nil { return zip(close, counts).contains { $0 && $1 > 0 } }
      for y in ys {
        for x in xs where close[Int(indices[y * width + x])] { return true }
      }
      return false
    }

    /// The most frequent colour bucket (quantised) of a rectangle; its last pixel in scan order stands for it.
    func dominantColor(in rect: CGRect?) -> SRGB {
      guard let (xs, ys) = span(rect) else { return Self.transparent }
      var seen = [Int](repeating: 0, count: palette.count)
      var lastScan = [Int](repeating: -1, count: palette.count)
      var order = 0
      for y in ys {
        for x in xs {
          let entry = Int(indices[y * width + x])
          seen[entry] += 1
          lastScan[entry] = order
          order += 1
        }
      }
      var buckets: [UInt32: (count: Int, last: Int, entry: Int)] = [:]
      for entry in palette.indices where seen[entry] > 0 {
        let key = palette[entry].quantised
        var bucket = buckets[key] ?? (0, -1, entry)
        bucket.count += seen[entry]
        if lastScan[entry] > bucket.last { (bucket.last, bucket.entry) = (lastScan[entry], entry) }
        buckets[key] = bucket
      }
      guard let best = buckets.values.max(by: { $0.count < $1.count }) else { return Self.transparent }
      return palette[best.entry]
    }
  }
}
