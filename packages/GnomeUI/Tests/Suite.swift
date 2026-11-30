import Testing

/// The root of every GnomeUI suite. The suites drive AppKit windows and spin the run loop, which lets other
/// main-actor tests start mid-capture; `.serialized` is recursive, so nesting every suite here runs them one at a time.
@MainActor
@Suite("GnomeUI", .serialized)
struct GnomeUISuite {}
