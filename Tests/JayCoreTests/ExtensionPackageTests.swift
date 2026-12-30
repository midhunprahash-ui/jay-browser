import Foundation
import Testing
@testable import JayCore

struct ExtensionPackageTests {
    /// The smallest zip there is: stored files, with the modes given.
    static func zip(_ files: [(String, UInt32)]) -> Data {
        func le(_ n: Int, _ c: Int) -> [UInt8] { (0..<c).map { UInt8(n >> (8 * $0) & 255) } }
        var body: [UInt8] = [], list: [UInt8] = []
        for (name, mode) in files {
            let n = Array(name.utf8), at = body.count
            body += le(0x04034b50, 4) + le(0, 22) + le(n.count, 2) + le(0, 2) + n
            list += le(0x02014b50, 4) + le(0, 24) + le(n.count, 2) + le(0, 8) + le(Int(mode) << 16, 4) + le(at, 4) + n
        }
        return Data(body + list + le(0x06054b50, 4) + le(0, 4) + le(files.count, 2) + le(files.count, 2) + le(list.count, 4) + le(body.count, 4) + le(0, 2))
    }

    @Test func plainZipPassesThrough() throws {
        let z = Self.zip([("manifest.json", 0o100644)])
        #expect(try ExtensionPackage.zip(from: z) == z)
    }
    @Test func crxHeadersComeOff() throws {
        let z = Self.zip([("manifest.json", 0o100644)])
        #expect(try ExtensionPackage.zip(from: Data("Cr24".utf8) + Data([3, 0, 0, 0, 5, 0, 0, 0, 1, 2, 3, 4, 5]) + z) == z)
        #expect(try ExtensionPackage.zip(from: Data("Cr24".utf8) + Data([2, 0, 0, 0, 2, 0, 0, 0, 1, 0, 0, 0, 9, 9, 9]) + z) == z)
    }
    @Test func linksAndClimbingPathsAreRefused() {
        #expect(throws: ExtensionPackage.Problem.unsafe) { try ExtensionPackage.zip(from: Self.zip([("a", 0o120777)])) }
        #expect(throws: ExtensionPackage.Problem.unsafe) { try ExtensionPackage.zip(from: Self.zip([("x/../../a", 0o100644)])) }
        #expect(throws: ExtensionPackage.Problem.unsafe) { try ExtensionPackage.zip(from: Self.zip([("/etc/a", 0o100644)])) }
    }
    @Test func rubbishIsRefusedWithoutCrashing() {
        for d in [Data(), Data("Cr24".utf8), Data(repeating: 80, count: 500), Data("Cr24".utf8) + Data(repeating: 255, count: 60), Self.zip([("a", 0)]).dropLast(30), Data([0x50, 0x4B, 3, 4]) + Data(repeating: 0, count: 90)] {
            #expect(throws: (any Error).self) { try ExtensionPackage.zip(from: d) }
        }
    }
    @Test func permissionsReadPlainly() {
        #expect(ExtensionPackage.words(permissions: ["tabs", "storage"], sites: ["<all_urls>"]) == ["Read and change everything on every site you open", "See the address and title of your open tabs"])
        #expect(ExtensionPackage.words(permissions: [], sites: ["*://*.example.com/*", "https://a.org/x"]) == ["Read and change pages on a.org, example.com"])
        #expect(ExtensionPackage.words(permissions: [], sites: ["*://*.com/*"]) == ["Read and change everything on every site you open"])
        #expect(ExtensionPackage.words(permissions: ["storage"], sites: []) == [])
        #expect(ExtensionPackage.missing(["history", "tabs", "https://a.org/*", "bookmarks", "nativeMessaging"]) == ["bookmarks", "history", "nativeMessaging"])
    }
    @Test func versionsCompareByNumber() {
        #expect(Version.isNewer("v0.10.0", than: "0.9.3"))
        #expect(Version.isNewer("0.2", than: "0.1.9"))
        #expect(!Version.isNewer("0.2.0", than: "0.2"))
        #expect(!Version.isNewer("0.1.0", than: "0.1.1"))
        #expect(!Version.isNewer("nightly", than: "0.1.1"))
    }
}
