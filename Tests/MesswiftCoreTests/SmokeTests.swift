import MesswiftCore
import Testing

@Test func versionIsNonEmpty() {
    #expect(!MesswiftVersion.current.isEmpty)
}
