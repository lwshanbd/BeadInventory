//
//  PatternJSONImportButton.swift
//  BeadInventory
//
//  Debug 版工作台上的「导入图纸 JSON」。网站接口做好之前拿它选本地文件试导入，
//  Release 里没有这个按钮，用户看不到。
//

#if DEBUG
import SwiftUI
import UniformTypeIdentifiers

struct PatternJSONImportButton: View {
    @EnvironmentObject private var inventoryManager: InventoryManager

    @State private var picksFile = false
    @State private var isImporting = false
    @State private var errorText: String?
    @State private var patternLaunch: PatternLaunchRequest?

    var body: some View {
        Button { picksFile = true } label: {
            Group {
                if isImporting {
                    ProgressView().tint(.white)
                } else {
                    Label { Text(verbatim: "导入图纸 JSON") } icon: { Image(systemName: "square.and.arrow.down") }
                }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Theme.ColorToken.Fill.mauve, in: Capsule())
        }
        .disabled(isImporting)
        .fileImporter(isPresented: $picksFile, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url): run(url)
            case .failure(let error): errorText = error.localizedDescription
            }
        }
        .alert(Text(verbatim: "导入失败"), isPresented: .init(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorText ?? "")
        }
        .patternModeLauncher($patternLaunch)
    }

    private func run(_ url: URL) {
        isImporting = true
        Task {
            defer { isImporting = false }
            do {
                let data = try await Task.detached {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return try Data(contentsOf: url)
                }.value
                let id = try await PatternJSONImporter.importProject(from: data, into: inventoryManager)
                patternLaunch = PatternLaunchRequest(projectId: id)
            } catch {
                errorText = error.localizedDescription
            }
        }
    }
}
#endif
