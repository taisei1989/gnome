import Testing

extension Tag {
  /// Tests whose outcome depends on real elapsed time or scheduling latency. `make test` runs them alone, serially, after
  /// the parallel pass (scripts/test.sh), so nothing starves them.
  @Tag static var timing: Self
}

/// The root of every GnomeUI suite. The suites drive AppKit windows and spin the run loop, which lets other
/// main-actor tests start mid-capture; `.serialized` is recursive, so nesting every suite here runs them one at a time.
@MainActor
@Suite("GnomeUI", .serialized)
struct GnomeUISuite {}
