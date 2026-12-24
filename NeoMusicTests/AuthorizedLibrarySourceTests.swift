import XCTest
@testable import NeoMusic

@MainActor
final class AuthorizedLibrarySourceTests: XCTestCase {
    private let sample = #"{"version":1,"name":"私人音乐库","tracks":[{"catalogID":42,"variants":[{"label":"FLAC","relativePath":"Album/song.flac"},{"label":"AAC","relativePath":"Album/song.m4a"}]}]}"#

    func testManifestAcceptsOnlyRelativeAudioPathsAndUniqueTracks() throws {
        let decoded = try AuthorizedLibraryManifest.decode(Data(sample.utf8))
        XCTAssertEqual(decoded.tracks.first?.catalogID, 42)
        XCTAssertEqual(decoded.tracks.first?.variants.count, 2)
        for unsafe in ["../outside.mp3", "/tmp/outside.mp3", "https://example.invalid/song.mp3", "nested/../file.flac", "file.txt", "nested/%2e%2e/file.flac", "nested//file.flac"] {
            XCTAssertFalse(AuthorizedLibraryManifest.validRelativePath(unsafe), unsafe)
        }
        let duplicate = #"{"version":1,"name":"test","tracks":[{"catalogID":42,"variants":[{"label":"first","relativePath":"file.mp3"}]},{"catalogID":42,"variants":[{"label":"second","relativePath":"file2.mp3"}]}]}"#
        XCTAssertThrowsError(try AuthorizedLibraryManifest.decode(Data(duplicate.utf8)))
        XCTAssertThrowsError(try AuthorizedLibraryManifest.decode(Data("const apiKey = 'not-run'".utf8)))
    }

    func testOnlyExistingLocalVariantsAreSelectableAndReplacementIsAtomic() throws {
        let suite = "AuthorizedLibrarySourceTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let album = root.appending(path: "Album", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Empty placeholders test path and choice logic; no audio is fetched or played.
        try Data().write(to: album.appending(path: "song.flac"))
        let source = AuthorizedLibrarySource(defaults: defaults, musicRoot: root)
        try source.replace(with: Data(sample.utf8))
        XCTAssertEqual(source.variants(for: 42).map(\.id), ["Album/song.flac"])
        XCTAssertEqual(source.selectedID(for: 42), "Album/song.flac")
        XCTAssertThrowsError(try source.select("Album/song.m4a", for: 42))
        try Data().write(to: album.appending(path: "song.m4a"))
        try source.select("Album/song.m4a", for: 42)
        XCTAssertEqual(source.selectedID(for: 42), "Album/song.m4a")
        XCTAssertThrowsError(try source.replace(with: Data("not JSON".utf8)))
        XCTAssertEqual(source.selectedID(for: 42), "Album/song.m4a")
        XCTAssertThrowsError(try source.resource(for: 999, trackID: "missing"))
        let restored = AuthorizedLibrarySource(defaults: defaults, musicRoot: root)
        XCTAssertEqual(restored.selectedID(for: 42), "Album/song.m4a")
        restored.remove()
        XCTAssertNil(restored.manifest)
    }

    func testSymlinkOutsideMusicFolderIsRejected() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let root = directory.appending(path: "library", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let outside = directory.appending(path: "outside.mp3")
        try Data().write(to: outside)
        try FileManager.default.createSymbolicLink(at: root.appending(path: "link.mp3"), withDestinationURL: outside)
        let variant = AuthorizedLibraryManifest.Variant(label: "MP3", relativePath: "link.mp3")
        XCTAssertNil(AuthorizedLibraryManifest.localURL(for: variant, root: root))
    }
}
