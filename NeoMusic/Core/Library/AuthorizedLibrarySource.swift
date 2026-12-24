import Foundation
import Observation
import AVFoundation

/// A single manifest that maps catalogue entries to files already imported into the
/// user's own music library. Never executes downloaded code or obtains audio from
/// a metadata service. The manifest's HTTPS URL, if any, supplies metadata only.
nonisolated struct AuthorizedLibraryManifest: Codable, Equatable, Sendable {
    struct Track: Codable, Equatable, Sendable {
        var catalogID: Int64
        var variants: [Variant]
    }
    struct Variant: Codable, Equatable, Identifiable, Sendable {
        var label: String
        var relativePath: String
        var id: String { relativePath }
    }
    var version: Int = 1
    var name: String
    var tracks: [Track]

    static let maximumBytes = 1024 * 1024
    static let supportedExtensions: Set<String> = ["mp3", "aac", "m4a", "alac", "flac", "wav", "aiff", "aif"]

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= maximumBytes else { throw AuthorizedLibraryError.invalidManifest }
        let manifest = try JSONDecoder().decode(Self.self, from: data)
        guard manifest.version == 1, !manifest.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              manifest.name.count <= 100, !manifest.tracks.isEmpty,
              Set(manifest.tracks.map(\.catalogID)).count == manifest.tracks.count else {
            throw AuthorizedLibraryError.invalidManifest
        }
        for track in manifest.tracks {
            guard track.catalogID > 0, !track.variants.isEmpty,
                  Set(track.variants.map(\.id)).count == track.variants.count else {
                throw AuthorizedLibraryError.invalidManifest
            }
            for variant in track.variants {
                guard !variant.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      variant.label.count <= 100, validRelativePath(variant.relativePath) else {
                    throw AuthorizedLibraryError.invalidManifest
                }
            }
        }
        return manifest
    }

    static func validRelativePath(_ path: String) -> Bool {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        return !path.isEmpty && path.count <= 1024 && !path.contains("\\") && !path.contains(":") &&
            !path.contains("%") && !path.contains("\0") &&
            components.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." } &&
            supportedExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    static func localURL(for variant: Variant, root: URL) -> URL? {
        guard validRelativePath(variant.relativePath) else { return nil }
        let base = root.resolvingSymlinksInPath().standardizedFileURL
        let url = base.appending(path: variant.relativePath).resolvingSymlinksInPath().standardizedFileURL
        guard url.path.hasPrefix(base.path + "/"),
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return url
    }
}

nonisolated enum AuthorizedLibraryError: LocalizedError {
    case invalidManifest, invalidLink, unavailable, selectionUnavailable
    var errorDescription: String? {
        switch self {
        case .invalidManifest: "音源清单无效。请使用第 1 版 JSON 音源清单，不能导入或执行任意脚本。"
        case .invalidLink: "请输入 HTTPS 音源清单链接。链接必须返回 JSON 元数据，而不是音频或脚本。"
        case .unavailable: "当前授权曲库中没有这首歌。请导入你有权访问的音乐文件。"
        case .selectionUnavailable: "所选音质文件不可用，请重新选择。"
        }
    }
}

/// Only fetches a JSON manifest after an explicit user action. No credentials,
/// audio requests, arbitrary code execution, or automatic refresh.
nonisolated enum AuthorizedLibraryManifestLoader {
    static func load(link: String) async throws -> Data {
        guard let url = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", url.host != nil,
              url.user == nil, url.password == nil else { throw AuthorizedLibraryError.invalidLink }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              response.url?.scheme?.lowercased() == "https",
              response.mimeType?.lowercased() == "application/json" ||
                response.mimeType?.lowercased() == "text/json" else { throw AuthorizedLibraryError.invalidLink }
        var data = Data()
        for try await byte in bytes {
            if data.count >= AuthorizedLibraryManifest.maximumBytes { throw AuthorizedLibraryError.invalidManifest }
            data.append(byte)
        }
        return data
    }
}

@MainActor @Observable final class AuthorizedLibrarySource {
    static let qualityPrefix = "authorized-library:"
    private let defaults: UserDefaults
    private let manifestKey = "authorizedLibrary.source.v1"
    private let selectionKey = "authorizedLibrary.selections.v1"
    private(set) var manifest: AuthorizedLibraryManifest?
    private(set) var selections: [String: String] = [:]
    let musicRoot: URL

    init(defaults: UserDefaults = .standard, musicRoot: URL = AppStoragePaths.music) {
        self.defaults = defaults
        self.musicRoot = musicRoot
        if let data = defaults.data(forKey: manifestKey) { manifest = try? AuthorizedLibraryManifest.decode(data) }
        selections = defaults.dictionary(forKey: selectionKey) as? [String: String] ?? [:]
    }

    func replace(with data: Data) throws {
        let validated = try AuthorizedLibraryManifest.decode(data)
        // Save only the validated metadata, never the raw document or its link.
        defaults.set(try JSONEncoder().encode(validated), forKey: manifestKey)
        defaults.removeObject(forKey: selectionKey)
        manifest = validated
        selections = [:]
    }

    func remove() {
        defaults.removeObject(forKey: manifestKey)
        defaults.removeObject(forKey: selectionKey)
        manifest = nil
        selections = [:]
    }

    func variants(for catalogID: Int64) -> [AuthorizedLibraryManifest.Variant] {
        (manifest?.tracks.first { $0.catalogID == catalogID }?.variants ?? []).filter {
            AuthorizedLibraryManifest.localURL(for: $0, root: musicRoot) != nil
        }
    }

    func selectedID(for catalogID: Int64) -> String {
        let choices = variants(for: catalogID)
        return selections[String(catalogID)].flatMap { selected in
            choices.first { $0.id == selected }?.id
        } ?? choices.first?.id ?? ""
    }

    func select(_ variantID: String, for catalogID: Int64) throws {
        guard variants(for: catalogID).contains(where: { $0.id == variantID }) else {
            throw AuthorizedLibraryError.selectionUnavailable
        }
        selections[String(catalogID)] = variantID
        defaults.set(selections, forKey: selectionKey)
    }

    func resource(for catalogID: Int64, trackID: String) throws -> PlaybackResource {
        let choices = variants(for: catalogID)
        guard let variant = choices.first(where: { $0.id == selectedID(for: catalogID) }),
              let url = AuthorizedLibraryManifest.localURL(for: variant, root: musicRoot) else {
            throw AuthorizedLibraryError.unavailable
        }
        // Use the actual file format and sample rate, rather than trusting the label.
        var detail = url.pathExtension.uppercased()
        if let audio = try? AVAudioFile(forReading: url) {
            let rate = audio.fileFormat.sampleRate / 1000
            detail += " · \(rate.formatted(.number.precision(.fractionLength(0...1)))) kHz"
        }
        return PlaybackResource(url: url, quality: Self.qualityPrefix + detail, songID: trackID)
    }

    static func actualQuality(_ value: String?) -> String? {
        guard let value, value.hasPrefix(qualityPrefix) else { return nil }
        return String(value.dropFirst(qualityPrefix.count))
    }
}
