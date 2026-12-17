import SwiftUI

struct ItemCell: View {
    @ObservedObject var model: VaultModel
    let item: VaultItem
    let selecting: Bool
    let selected: Bool
    @State private var thumbnail: UIImage?

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { content }
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(alignment: .bottomTrailing) {
                if selecting {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selected ? Theme.accent : .white)
                        .background(Circle().fill(.black.opacity(0.35)))
                        .padding(6)
                }
            }
            .overlay {
                if selected { RoundedRectangle(cornerRadius: 4).stroke(Theme.accent, lineWidth: 3) }
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(item.name))
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityIdentifier("item.\(item.name)")
            .task(id: item.id) {
                guard item.hasThumbnail else { return }
                thumbnail = model.cachedThumbnail(item.id)
                if thumbnail == nil { thumbnail = await model.loadThumbnail(item.id) }
            }
    }

    @ViewBuilder
    private var content: some View {
        if item.isFolder {
            VStack(spacing: 8) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(Theme.accent)
                Text(item.name)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                Text("\(model.count(in: item.id))")
                    .font(.caption2)
                    .foregroundStyle(Theme.secondaryText)
            }
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.surface)
        } else if let thumbnail {
            Image(uiImage: thumbnail)
                .resizable()
                .scaledToFill()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .overlay(alignment: .bottomLeading) {
                    if item.kind == .video {
                        Image(systemName: "play.fill")
                            .font(.caption)
                            .foregroundStyle(.white)
                            .shadow(radius: 2)
                            .padding(6)
                    }
                }
        } else {
            VStack(spacing: 8) {
                Image(systemName: Self.symbol(item.kind))
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(Theme.secondaryText)
                Text(item.name)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.surface)
        }
    }

    static func symbol(_ kind: ItemKind) -> String {
        switch kind {
        case .folder: return "folder"
        case .image: return "photo"
        case .video: return "film"
        case .audio: return "waveform"
        case .pdf: return "doc.richtext"
        case .document: return "doc"
        }
    }
}

/// Pick a destination folder.
struct MoveSheet: View {
    @ObservedObject var model: VaultModel
    let moving: [UUID]
    let onPick: (UUID?) -> Void
    @Environment(\.dismiss) private var dismiss

    private struct Row: Identifiable {
        let item: VaultItem
        let depth: Int
        var id: UUID { item.id }
    }

    /// Folder tree, without the folders being moved (or anything inside them).
    private var rows: [Row] {
        var out: [Row] = []
        func walk(_ parent: UUID?, _ depth: Int) {
            for child in model.children(of: parent) where child.isFolder && !moving.contains(child.id) {
                out.append(Row(item: child, depth: depth))
                walk(child.id, depth + 1)
            }
        }
        walk(nil, 0)
        return out
    }

    var body: some View {
        NavigationStack {
            List {
                Button { onPick(nil) } label: {
                    Label(String(localized: "Vault (top level)"), systemImage: "lock.shield")
                }
                ForEach(rows) { row in
                    Button { onPick(row.item.id) } label: {
                        Label(row.item.name, systemImage: "folder")
                            .padding(.leading, CGFloat(row.depth) * 18)
                    }
                    .accessibilityIdentifier("move.\(row.item.name)")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle(Text("Move to"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel")) { dismiss() }
                }
            }
        }
        .tint(Theme.accent)
        .preferredColorScheme(.dark)
    }
}
