import SwiftUI
import PhotosUI

struct VaultView: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject var model: VaultModel
    @State private var path: [UUID] = []
    @State private var newRecoveryKey: String?
    /// One file importer for the whole stack (nested ones don't always show).
    @State private var fileImportFolder: UUID??
    @State private var fileOriginals: [URL]?
    @State private var fileImportFailed = 0

    var body: some View {
        NavigationStack(path: $path) {
            FolderView(model: model, folder: nil, openFolder: { path.append($0) },
                       importFiles: { fileImportFolder = .some($0) })
                .navigationDestination(for: UUID.self) { id in
                    FolderView(model: model, folder: id, openFolder: { path.append($0) },
                               importFiles: { fileImportFolder = .some($0) })
                }
        }
        .tint(Theme.accent)
        .fileImporter(isPresented: Binding(get: { fileImportFolder != nil }, set: { if !$0 { fileImportFolder = nil } }),
                      allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            let target = fileImportFolder ?? nil
            guard case .success(let urls) = result, !urls.isEmpty else { return }
            Task {
                let imported = await model.importFiles(urls, into: target)
                if !imported.sourceURLs.isEmpty, await model.verify(imported.itemIDs) {
                    fileImportFailed = imported.failed
                    fileOriginals = imported.sourceURLs
                } else if imported.failed > 0 {
                    model.notice = String(localized: "\(imported.failed) item(s) could not be added.")
                }
            }
        }
        .confirmationDialog(String(localized: "Remove \(fileOriginals?.count ?? 0) original(s) from Files?"),
                            isPresented: Binding(get: { fileOriginals != nil }, set: { if !$0 { fileOriginals = nil } }),
                            titleVisibility: .visible) {
            Button(String(localized: "Delete Originals"), role: .destructive) {
                let urls = fileOriginals ?? []
                fileOriginals = nil
                if model.deleteOriginalFiles(urls) < urls.count {
                    model.notice = String(localized: "Some originals couldn't be deleted. Delete them in the Files app.")
                }
            }
            .accessibilityIdentifier("originals.delete")
            Button(String(localized: "Keep Originals"), role: .cancel) { fileOriginals = nil }
        } message: {
            Text(fileImportFailed > 0
                 ? String(localized: "Your encrypted copies are safe in the vault. \(fileImportFailed) other item(s) could not be added.")
                 : String(localized: "Your encrypted copies are safe in the vault."))
        }
        .task {
            // Setup was interrupted before the recovery key was confirmed:
            // that key may never have been seen, so issue a new one now.
            guard app.keys.recoveryPending else { return }
            let keys = app.keys, unlocked = model.keys
            newRecoveryKey = await Task.detached { try? keys.regenerateRecoveryKey(keys: unlocked) }.value
        }
        .fullScreenCover(isPresented: Binding(get: { newRecoveryKey != nil }, set: { if !$0 { newRecoveryKey = nil } })) {
            VStack(spacing: 0) {
                Text("Your previous recovery key was never confirmed, so here is a new one. Older keys no longer work.")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                    .padding(.bottom, 12)
                RecoveryKeyStep(key: newRecoveryKey ?? "", buttonTitle: String(localized: "Done")) {
                    app.keys.acknowledgeRecoveryKey()
                    newRecoveryKey = nil
                }
            }
            .padding(.vertical, 16)
            .vaultPage()
            .preferredColorScheme(.dark)
        }
        .overlay {
            if let progress = model.progress {
                ProgressCard(progress: progress)
            }
        }
        .alert(model.notice ?? "", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button(String(localized: "OK")) { model.notice = nil }
        }
        .alert(app.notice ?? "", isPresented: Binding(get: { app.notice != nil }, set: { if !$0 { app.notice = nil } })) {
            Button(String(localized: "OK")) { app.notice = nil }
        }
    }
}

private struct ProgressCard: View {
    let progress: VaultModel.Progress

    var body: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()
            VStack(spacing: 14) {
                Text("\(progress.title) \(min(progress.done + 1, progress.total)) of \(progress.total)")
                    .font(.headline)
                    .foregroundStyle(.white)
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                    .tint(Theme.accent)
                    .frame(width: 200)
            }
            .padding(24)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .accessibilityIdentifier("vault.progress")
        }
    }
}

struct FolderView: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject var model: VaultModel
    let folder: UUID?
    let openFolder: (UUID) -> Void
    let importFiles: (UUID?) -> Void

    private enum Sheet: Identifiable {
        case photos, settings, move([UUID]), share([URL])
        var id: String {
            switch self {
            case .photos: return "photos"
            case .settings: return "settings"
            case .move(let ids): return "move" + ids.map(\.uuidString).joined()
            case .share(let urls): return "share" + urls.map(\.path).joined()
            }
        }
    }

    private struct ViewerTarget: Identifiable {
        let id = UUID()
        let items: [VaultItem]
        let index: Int
    }

    private struct PendingOriginals {
        var assetIDs: [String] = []
        var livePhotos = 0
        var failed = 0
        var count: Int { assetIDs.count }
    }

    @State private var sheet: Sheet?
    @State private var showCamera = false
    @State private var sharedURLs: [URL] = []
    @State private var selecting = false
    @State private var selection = Set<UUID>()
    @State private var newFolderPrompt = false
    @State private var newFolderName = ""
    @State private var renameTarget: VaultItem?
    @State private var renameText = ""
    @State private var deleteTargets: [UUID]?
    @State private var viewer: ViewerTarget?
    @State private var originals: PendingOriginals?

    private var items: [VaultItem] {
        _ = model.revision
        return model.children(of: folder)
    }

    private var title: String {
        _ = model.revision
        guard let folder else { return String(localized: "Vault") }
        return model.repo.item(folder)?.name ?? String(localized: "Folder")
    }

    var body: some View {
        let items = self.items
        ScrollView {
            if items.isEmpty {
                emptyState
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 180), spacing: 3)], spacing: 3) {
                    ForEach(items) { item in
                        ItemCell(model: model, item: item, selecting: selecting, selected: selection.contains(item.id))
                            .onTapGesture { tap(item, in: items) }
                            .contextMenu { contextMenu(for: item, in: items) }
                    }
                }
                .padding(.horizontal, 3)
                .padding(.bottom, 80)
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(folder == nil ? .large : .inline)
        .toolbarBackground(Theme.background, for: .navigationBar)
        .toolbar { toolbar }
        .toolbar(selecting ? .visible : .hidden, for: .bottomBar)
        .sheet(item: $sheet, onDismiss: cleanShared) { sheet in sheetView(sheet) }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { data, url in
                showCamera = false
                guard data != nil || url != nil else { return }
                Task { await model.importCapture(imageData: data, movieURL: url, into: folder) }
            }
            .ignoresSafeArea()
        }
        .fullScreenCover(item: $viewer) { target in
            ViewerView(model: model, items: target.items, startIndex: target.index)
                .environmentObject(app)
        }
        .alert(String(localized: "New Folder"), isPresented: $newFolderPrompt) {
            TextField(String(localized: "Name"), text: $newFolderName)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .accessibilityIdentifier("folder.name")
            Button(String(localized: "Cancel"), role: .cancel) {}
            Button(String(localized: "Create")) { model.createFolder(newFolderName, in: folder) }
                .accessibilityIdentifier("folder.create")
        }
        .alert(String(localized: "Rename"), isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })) {
            TextField(String(localized: "Name"), text: $renameText)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Button(String(localized: "Cancel"), role: .cancel) { renameTarget = nil }
            Button(String(localized: "Save")) {
                if let target = renameTarget { model.rename(target.id, to: renameText) }
                renameTarget = nil
            }
        }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { deleteTargets != nil }, set: { if !$0 { deleteTargets = nil } }),
                            titleVisibility: .visible) {
            Button(String(localized: "Delete"), role: .destructive) {
                if let ids = deleteTargets { model.delete(ids) }
                deleteTargets = nil
                endSelection()
            }
            .accessibilityIdentifier("delete.confirm")
        } message: {
            Text("Deleted items are removed from this iPhone for good.")
        }
        .confirmationDialog(originalsTitle, isPresented: Binding(get: { originals != nil }, set: { if !$0 { originals = nil } }),
                            titleVisibility: .visible) {
            Button(String(localized: "Delete Originals"), role: .destructive) { deleteOriginals() }
                .accessibilityIdentifier("originals.delete")
            Button(String(localized: "Keep Originals"), role: .cancel) { originals = nil }
        } message: {
            Text(originalsMessage)
        }
    }

    private var originalsMessage: String {
        guard let originals else { return "" }
        var text = String(localized: "Your encrypted copies are safe in the vault. Photos you delete go to Recently Deleted in the Photos app, so empty that album too.")
        if originals.livePhotos > 0 {
            text += " " + String(localized: "Live Photos are kept in the vault as still photos; their motion is not saved.")
        }
        if originals.failed > 0 {
            text += " " + String(localized: "\(originals.failed) other item(s) could not be added.")
        }
        return text
    }

    private var deleteTitle: String {
        let ids = deleteTargets ?? []
        let folders = ids.compactMap { model.repo.item($0) }.filter(\.isFolder)
        if !folders.isEmpty {
            return ids.count == 1
                ? String(localized: "Delete this folder and everything in it?")
                : String(localized: "Delete \(ids.count) items, including folders and everything in them?")
        }
        return ids.count == 1 ? String(localized: "Delete this item?") : String(localized: "Delete \(ids.count) items?")
    }

    private var originalsTitle: String {
        String(localized: "Remove \(originals?.count ?? 0) original(s) from Photos?")
    }

    // MARK: Pieces

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: folder == nil ? "lock.shield" : "folder")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(Theme.accent)
            Text(folder == nil ? "Your vault is empty" : "This folder is empty")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
            Text("Add photos, videos or files. They're encrypted and kept only inside this app.")
                .font(.subheadline)
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
            HStack(spacing: 12) {
                Button { sheet = .photos } label: { Label(String(localized: "Photos"), systemImage: "photo.on.rectangle") }
                    .accessibilityIdentifier("empty.photos")
                Button { importFiles(folder) } label: { Label(String(localized: "Files"), systemImage: "folder") }
                    .accessibilityIdentifier("empty.files")
            }
            .buttonStyle(.bordered)
            .tint(Theme.accent)
            .padding(.top, 6)
        }
        .padding(.top, 120)
        .frame(maxWidth: .infinity)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button { app.lock() } label: { Image(systemName: "lock") }
                .accessibilityLabel(Text("Lock"))
                .accessibilityIdentifier("vault.lock")
        }
        if selecting {
            ToolbarItem(placement: .topBarTrailing) {
                Button(String(localized: "Done")) { endSelection() }
                    .accessibilityIdentifier("vault.selectDone")
            }
            ToolbarItemGroup(placement: .bottomBar) {
                Button { share(Array(selection)) } label: { Image(systemName: "square.and.arrow.up") }
                    .disabled(selection.isEmpty)
                    .accessibilityLabel(Text("Share"))
                Spacer()
                Text(selection.isEmpty ? String(localized: "Select Items") : String(localized: "\(selection.count) Selected"))
                    .font(.subheadline)
                Spacer()
                Button { sheet = .move(Array(selection)) } label: { Image(systemName: "folder") }
                    .disabled(selection.isEmpty)
                    .accessibilityLabel(Text("Move"))
                Button { deleteTargets = Array(selection) } label: { Image(systemName: "trash") }
                    .disabled(selection.isEmpty)
                    .accessibilityLabel(Text("Delete"))
                    .accessibilityIdentifier("vault.deleteSelected")
            }
        } else {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Button { sheet = .photos } label: { Label(String(localized: "From Photos"), systemImage: "photo.on.rectangle") }
                    if CameraPicker.isAvailable {
                        Button { showCamera = true } label: { Label(String(localized: "Take Photo or Video"), systemImage: "camera") }
                    }
                    Button { importFiles(folder) } label: { Label(String(localized: "From Files"), systemImage: "folder") }
                    Divider()
                    Button {
                        newFolderName = ""
                        newFolderPrompt = true
                    } label: { Label(String(localized: "New Folder"), systemImage: "folder.badge.plus") }
                        .accessibilityIdentifier("add.folder")
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel(Text("Add"))
                .accessibilityIdentifier("vault.add")
                if !items.isEmpty {
                    Button(String(localized: "Select")) { selecting = true }
                        .accessibilityIdentifier("vault.select")
                }
                if folder == nil {
                    Button { sheet = .settings } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel(Text("Settings"))
                        .accessibilityIdentifier("vault.settings")
                }
            }
        }
    }

    @ViewBuilder
    private func contextMenu(for item: VaultItem, in items: [VaultItem]) -> some View {
        if !item.isFolder {
            Button { tap(item, in: items) } label: { Label(String(localized: "Open"), systemImage: "eye") }
            Button { share([item.id]) } label: { Label(String(localized: "Share or Save"), systemImage: "square.and.arrow.up") }
        }
        Button {
            renameText = item.name
            renameTarget = item
        } label: { Label(String(localized: "Rename"), systemImage: "pencil") }
        Button { sheet = .move([item.id]) } label: { Label(String(localized: "Move"), systemImage: "folder") }
        Button(role: .destructive) { deleteTargets = [item.id] } label: { Label(String(localized: "Delete"), systemImage: "trash") }
    }

    @ViewBuilder
    private func sheetView(_ sheet: Sheet) -> some View {
        switch sheet {
        case .photos:
            PhotoPicker { results in
                self.sheet = nil
                guard !results.isEmpty else { return }
                Task {
                    let imported = await model.importPhotos(results, into: folder)
                    if !imported.assetIDs.isEmpty, await model.verify(imported.itemIDs) {
                        originals = PendingOriginals(assetIDs: imported.assetIDs, livePhotos: imported.livePhotos,
                                                     failed: imported.failed)
                    } else if imported.failed > 0 {
                        model.notice = String(localized: "\(imported.failed) item(s) could not be added.")
                    }
                }
            }
            .ignoresSafeArea()
        case .settings:
            SettingsView(model: model).environmentObject(app)
        case .move(let ids):
            MoveSheet(model: model, moving: ids) { destination in
                model.move(ids, to: destination)
                self.sheet = nil
                endSelection()
            }
        case .share(let urls):
            ShareSheet(urls: urls) { self.sheet = nil }
            .presentationDetents([.medium, .large])
        }
    }

    // MARK: Actions

    private func tap(_ item: VaultItem, in items: [VaultItem]) {
        if selecting {
            if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
        } else if item.isFolder {
            openFolder(item.id)
        } else {
            let files = items.filter { !$0.isFolder }
            viewer = ViewerTarget(items: files, index: files.firstIndex(of: item) ?? 0)
        }
    }

    private func share(_ ids: [UUID]) {
        Task {
            let urls = await model.exportToTemp(ids)
            if !urls.isEmpty {
                sharedURLs = urls
                sheet = .share(urls)
            }
        }
    }

    /// Decrypted copies made for the share sheet go as soon as it closes,
    /// however it was closed.
    private func cleanShared() {
        for url in sharedURLs { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        sharedURLs = []
    }

    private func endSelection() {
        selecting = false
        selection = []
    }

    private func deleteOriginals() {
        guard let pending = originals else { return }
        originals = nil
        Task {
            if !(await model.deleteFromLibrary(pending.assetIDs)) && model.notice == nil {
                model.notice = String(localized: "The originals were not deleted. You can delete them in the Photos app.")
            }
        }
    }
}
