// The seven status glyphs and the five priority glyphs (screenshots of the owner's Linear menus): geometry and colour at
// the pixel, template-ness, and the menu images.

import AppKit
import Foundation
import SwiftUI
import Testing

@testable import GnomeDesign

@MainActor
@Suite("Status and priority glyphs")
struct StatusPriorityGlyphTests {
  /// The glyph at 14 pt drawn at 4x: one SVG unit is 4 pixels, and rows run from the top like the SVG's y axis.
  private func shot(_ glyph: GnomeGlyph, appearance: NSAppearance? = Appearances.aqua) -> NSBitmapImageRep {
    render(glyph.nsImage, points: 14, scale: 4, appearance: appearance)
  }

  /// The pixel at SVG coordinates (x, y) of a 14 x 14 glyph.
  private func pixel(_ rep: NSBitmapImageRep, _ x: Double, _ y: Double) -> RGBA {
    rep.rgba(x: Int(x * 4), y: Int(y * 4)) ?? RGBA(red: 0, green: 0, blue: 0, alpha: 0)
  }

  // MARK: Statuses

  @Test func inReviewIsAGreenRingWithThreeQuartersFilled() {
    let rep = shot(.statusInReview)
    let green = RGBA(hex: 0x4cb782)
    #expect(pixel(rep, 7, 1.25).isClose(to: green, tolerance: 8), "the ring at 12 o'clock")
    #expect(pixel(rep, 4.5, 7).isClose(to: green, tolerance: 8), "the pie, left")
    #expect(pixel(rep, 7, 9.5).isClose(to: green, tolerance: 8), "the pie, bottom")
    #expect(pixel(rep, 8.8, 8.8).isClose(to: green, tolerance: 8), "the pie, lower right")
    #expect(pixel(rep, 5.2, 5.2).isClose(to: green, tolerance: 8), "the pie, upper left")
    #expect(pixel(rep, 8.8, 5.2).alpha < 10, "the missing quarter (upper right) is open")
    #expect(pixel(rep, 7, 7).isClose(to: green, tolerance: 8), "the pie reaches the centre")
    #expect(pixel(rep, 1.5, 1.5).alpha < 10, "outside the ring")
    #expect(!GnomeGlyph.statusInReview.isTemplate)
  }

  @Test func canceledIsAGreyDiscWithAWhiteCross() {
    let rep = shot(.statusCanceled)
    let grey = RGBA(hex: 0x95a2b3)
    #expect(pixel(rep, 7, 1.2).isClose(to: grey, tolerance: 8), "the disc")
    #expect(pixel(rep, 2, 7).isClose(to: grey, tolerance: 8))
    #expect(pixel(rep, 7, 7).isClose(to: RGBA(hex: 0xffffff), tolerance: 12), "the cross meets at the centre")
    #expect(pixel(rep, 5.4, 5.4).isClose(to: RGBA(hex: 0xffffff), tolerance: 12), "an arm of the cross")
    #expect(pixel(rep, 7, 4.5).isClose(to: grey, tolerance: 12), "between the arms")
    #expect(pixel(rep, 0.4, 0.4).alpha < 10, "outside the disc")
    #expect(!GnomeGlyph.statusCanceled.isTemplate)
  }

  @Test func duplicateIsAGreyDiscWithTwoParallelSlashes() {
    let rep = shot(.statusDuplicate)
    let grey = RGBA(hex: 0x95a2b3)
    let white = RGBA(hex: 0xffffff)
    #expect(pixel(rep, 5.6, 5.6).isClose(to: white, tolerance: 12), "the upper slash")
    #expect(pixel(rep, 8.4, 8.4).isClose(to: white, tolerance: 12), "the lower slash")
    #expect(pixel(rep, 7, 7).isClose(to: grey, tolerance: 12), "between the two slashes")
    #expect(pixel(rep, 3, 3).isClose(to: grey, tolerance: 12), "the disc outside the slashes")
    #expect(pixel(rep, 11, 11).isClose(to: grey, tolerance: 12))
    #expect(!GnomeGlyph.statusDuplicate.isTemplate)
  }

  @Test func theReferenceStatusesKeepTheirTintsAndAreStillDistinct() {
    #expect(GnomeGlyph.statusInProgress.fixedTint == .warn)
    #expect(GnomeGlyph.statusBacklog.fixedTint == nil && GnomeGlyph.statusTodo.fixedTint == nil)
    #expect(GnomeGlyph.statusInProgress.isTemplate && GnomeGlyph.statusBacklog.isTemplate)
    let statuses: [GnomeGlyph] = [
      .statusBacklog, .statusTodo, .statusInProgress, .statusInReview, .statusDone, .statusCanceled, .statusDuplicate,
    ]
    #expect(Set(statuses).count == 7 && Set(statuses.map(\.rawValue)).count == 7)
  }

  // MARK: Priorities

  @Test func theBarGlyphsDimTheLevelsAboveTheirOwn() {
    // bar centres in SVG units: x 2.5 / 7 / 11.5, y 10.25 / 8.75 / 7.25 (ascending)
    func bars(_ glyph: GnomeGlyph) -> [Double] {
      let rep = shot(glyph)
      return [pixel(rep, 2.5, 10.25), pixel(rep, 7, 8.75), pixel(rep, 11.5, 7.25)].map { Double($0.alpha) / 255 }
    }
    for alpha in bars(.priorityHigh) { #expect(alpha > 0.95, "High: three solid bars") }
    let medium = bars(.priorityMedium)
    #expect(
      medium[0] > 0.95 && medium[1] > 0.95 && abs(medium[2] - 0.3) < 0.08, "Medium: the third bar dimmed \(medium)")
    let low = bars(.priorityLow)
    #expect(
      low[0] > 0.95 && abs(low[1] - 0.3) < 0.08 && abs(low[2] - 0.3) < 0.08, "Low: two bars dimmed \(low)")
    // the bars ascend: the tallest bar's top is above the shortest bar's top
    let rep = shot(.priorityHigh)
    #expect(pixel(rep, 11.5, 3).alpha > 240 && pixel(rep, 2.5, 3).alpha < 10)
  }

  @Test func noPriorityIsThreeShortDashes() {
    let rep = shot(.priorityNone)
    for x in [2.5, 7, 11.5] { #expect(pixel(rep, x, 7).alpha > 240, "a dash at \(x)") }
    for x in [2.5, 7, 11.5] { #expect(pixel(rep, x, 3).alpha < 10 && pixel(rep, x, 11).alpha < 10) }
    #expect(pixel(rep, 4.75, 7).alpha < 10, "a gap between the dashes")
  }

  @Test func urgentIsARoundedSquareWithTheExclamationMarkCutOut() {
    let rep = shot(.priorityUrgent)
    #expect(pixel(rep, 2.4, 7).alpha > 240 && pixel(rep, 11.6, 7).alpha > 240, "the square")
    #expect(pixel(rep, 7, 2.2).alpha > 240, "above the mark")
    #expect(pixel(rep, 0.3, 0.3).alpha < 10 && pixel(rep, 13.7, 13.7).alpha < 10, "rounded corners")
    #expect(pixel(rep, 7, 5.5).alpha < 10, "the stroke of the mark is open (template: shows what is behind)")
    #expect(pixel(rep, 7, 10.1).alpha < 10, "the dot of the mark is open")
    #expect(pixel(rep, 7, 8.6).alpha > 240, "the gap between stroke and dot is solid")
  }

  @Test func priorityGlyphsAreTintedTemplates() {
    for glyph in [GnomeGlyph.priorityNone, .priorityUrgent, .priorityHigh, .priorityMedium, .priorityLow] {
      #expect(glyph.isTemplate, "\(glyph)")
      #expect(glyph.fixedTint != nil, "\(glyph) carries its own tint")
    }
    #expect(GnomeGlyph.priorityUrgent.fixedTint == .text)
  }

  @Test func menuImagesBakeThePriorityTintPerAppearance() throws {
    func solid(_ glyph: GnomeGlyph, _ appearance: NSAppearance?, at x: Double, _ y: Double) throws -> RGBA {
      let image = GlyphResources.menuImage(named: glyph.rawValue, tint: glyph.menuTint, box: 14)
      return pixel(render(image, points: 14, scale: 4, appearance: appearance), x, y)
    }
    let urgentDark = try solid(.priorityUrgent, Appearances.darkAqua, at: 2.4, 7)
    #expect(urgentDark.isClose(to: RGBA(hex: GnomeColor.text.values.dark), tolerance: 6), "\(urgentDark)")
    let urgentLight = try solid(.priorityUrgent, Appearances.aqua, at: 2.4, 7)
    #expect(urgentLight.isClose(to: RGBA(hex: GnomeColor.text.values.light), tolerance: 6), "\(urgentLight)")
    let highLight = try solid(.priorityHigh, Appearances.aqua, at: 11.5, 7.25)
    #expect(highLight.isClose(to: RGBA(hex: GnomeColor.secondary.values.light), tolerance: 6), "\(highLight)")
    let highDark = try solid(.priorityHigh, Appearances.darkAqua, at: 11.5, 7.25)
    #expect(highDark.isClose(to: RGBA(hex: GnomeColor.secondary.values.dark), tolerance: 6), "\(highDark)")
    // the fixed-colour statuses are the same in every appearance
    let review = GlyphResources.menuImage(named: "status-in_review", tint: nil, box: 14)
    for appearance in [Appearances.aqua, Appearances.darkAqua] {
      #expect(
        pixel(render(review, points: 14, scale: 4, appearance: appearance), 4.5, 7).isClose(
          to: RGBA(hex: 0x4cb782), tolerance: 8))
    }
  }

  @Test func everyNewGlyphDrawsInTheContentSizeAndInItsMenuBox() {
    for glyph in GnomeGlyph.gnomeOnly {
      let content = render(glyph.nsImage, points: Metric.glyphStatus, scale: 2)
      #expect(content.inkedPixelCount > 20, "\(glyph) at the status size")
      #expect(Metric.glyphPriority == Metric.glyphStatus, "a priority glyph shares the status box")
      let menu = render(
        GlyphResources.menuImage(named: glyph.rawValue, tint: glyph.menuTint, box: 14), points: 14, scale: 2)
      #expect(menu.inkedPixelCount > 20, "\(glyph) as a menu image")
    }
  }

  // MARK: Snapshots (A17: light and dark at 1x; Increase Contrast for the template glyphs)

  /// The two rows of the owner's screenshots: the seven statuses and the five priorities, at the 14 pt content size and
  /// at 42 pt, as content views (`image(size:)`).
  @Test(arguments: SnapshotLook.allCases)
  func theGlyphSheetsRenderInEveryLook(look: SnapshotLook) throws {
    let statuses: [GnomeGlyph] = [
      .statusBacklog, .statusTodo, .statusInProgress, .statusInReview, .statusDone, .statusCanceled, .statusDuplicate,
    ]
    let priorities: [GnomeGlyph] = [.priorityNone, .priorityUrgent, .priorityHigh, .priorityMedium, .priorityLow]
    let rep = try #require(
      Snapshots.renderHosted("glyphs-status-priority", look: look, width: 420, height: 160) {
        VStack(alignment: .leading, spacing: 12) {
          ForEach([statuses, priorities], id: \.self) { row in
            HStack(spacing: 12) {
              ForEach(row, id: \.self) { glyph in
                VStack(spacing: 6) {
                  glyph.image(size: Metric.glyphStatus).foregroundStyle(GnomeColor.secondary.color)
                  glyph.image(size: 42).foregroundStyle(GnomeColor.secondary.color)
                }
              }
            }
          }
        }
      })
    #expect(rep.pixelsWide == 420 && rep.pixelsHigh == 160)
    #expect(rep.inkedPixelCount > 1_000)
    // the green of In Review is drawn whatever the surrounding foregroundStyle says: it is the SVG's own fill
    var greens = 0
    for y in 0..<rep.pixelsHigh {
      for x in 0..<rep.pixelsWide where rep.rgba(x: x, y: y)?.isClose(to: RGBA(hex: 0x4cb782), tolerance: 6) == true {
        greens += 1
      }
    }
    #expect(greens > 100, "In Review is green in \(look)")
  }
}
