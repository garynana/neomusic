import SwiftUI
import UniformTypeIdentifiers

extension EnvironmentValues {
    @Entry var authorizedLibrarySource: AuthorizedLibrarySource? = nil
}

struct AuthorizedLibrarySourceSection: View {
    let source: AuthorizedLibrarySource
    let currentCatalogID: Int64?
    let onChange: () -> Void
    @State private var link = ""
    @State private var importingFile = false
    @State private var importingLink = false
    @State private var message: String?
    @State private var confirmsRemoval = false

    var body: some View {
        Section {
            LabeledContent("当前音源", value: source.manifest?.name ?? "网易云音乐")
            if let manifest = source.manifest {
                LabeledContent("曲目映射", value: "\(manifest.tracks.count) 首")
            }
            TextField("HTTPS 音源清单链接", text: $link)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .accessibilityIdentifier("source.manifest.link")
            Button(importingLink ? "正在读取…" : "从链接导入音源") {
                let requestedLink = link
                importingLink = true
                message = nil
                Task { @MainActor in
                    defer { importingLink = false }
                    do {
                        let data = try await AuthorizedLibraryManifestLoader.load(link: requestedLink)
                        try source.replace(with: data)
                        link = ""
                        onChange()
                        message = "已保存音源。只会播放你已导入到资料库中的授权音频文件。"
                    } catch { message = error.localizedDescription }
                }
            }
            .disabled(importingLink || link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("source.import.link")
            Button("导入 JSON 音源清单", systemImage: "document") { importingFile = true }
                .disabled(importingLink)
                .accessibilityIdentifier("source.import.file")
            if source.manifest != nil {
                Button("移除音源", role: .destructive) { confirmsRemoval = true }
                    .disabled(importingLink)
            }
        } header: {
            Text("授权曲库音源")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("使用你已导入至 NeoMusic 音乐目录的授权文件。清单仅记录曲目和音质文件的对应关系，不执行脚本，也不会从外部音乐平台提取受限音频。")
                if let message { Text(message).foregroundStyle(.secondary) }
            }
        }
        .fileImporter(isPresented: $importingFile, allowedContentTypes: [.json], allowsMultipleSelection: false) { result in
            do {
                guard let url = try result.get().first else { return }
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size > 0, size <= AuthorizedLibraryManifest.maximumBytes else { throw AuthorizedLibraryError.invalidManifest }
                try source.replace(with: Data(contentsOf: url))
                onChange()
                message = "已保存音源。"
            } catch { message = error.localizedDescription }
        }
        .confirmationDialog("移除当前音源？", isPresented: $confirmsRemoval, titleVisibility: .visible) {
            Button("移除", role: .destructive) {
                source.remove()
                onChange()
                message = "已移除。恢复网易云正常播放权限。"
            }
        }

        if source.manifest != nil, let id = currentCatalogID {
            let variants = source.variants(for: id)
            Section("本曲可用音质") {
                if variants.isEmpty {
                    Text("授权曲库没有匹配的本地音频文件").foregroundStyle(.secondary)
                } else {
                    Picker("选择音质", selection: Binding(get: { source.selectedID(for: id) }, set: { value in
                        do {
                            try source.select(value, for: id)
                            onChange()
                        } catch { message = error.localizedDescription }
                    })) {
                        ForEach(variants) { variant in
                            Text(variant.label).tag(variant.id)
                        }
                    }
                    .pickerStyle(.navigationLink)
                    .accessibilityIdentifier("source.current.quality")
                }
            }
        }
    }
}
