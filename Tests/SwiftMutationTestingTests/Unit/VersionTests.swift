import Testing

@testable import SwiftMutationTesting

@Suite("Version")
struct VersionTests {
    @Test("Given name, then equals swift-mutation-testing")
    func nameIsCorrect() {
        #expect(Version.name == "swift-mutation-testing")
    }

    @Test("Given our build, then the number is 1.7.1-baller.1")
    func numberIsDevPlaceholder() {
        #expect(Version.number == "1.7.1-baller.1")
    }

    @Test("Given current, then starts with name and number")
    func currentStartsWithNameAndNumber() {
        #expect(Version.current.hasPrefix("swift-mutation-testing 1.7.1-baller.1 ["))
    }

    @Test("Given current, then ends with closing bracket")
    func currentEndsWithBracket() {
        #expect(Version.current.hasSuffix("]"))
    }

    @Test("Given current on macOS, then contains macos platform")
    func currentContainsMacosPlatform() {
        #expect(Version.current.contains("macos"))
    }

    @Test("Given current, then contains known architecture")
    func currentContainsKnownArchitecture() {
        let containsArch = Version.current.contains("arm64") || Version.current.contains("x86_64")
        #expect(containsArch)
    }
}
