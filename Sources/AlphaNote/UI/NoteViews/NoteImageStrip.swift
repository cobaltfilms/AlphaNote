import SwiftUI
import AppKit
import ImageIO

/// Les images d'une note sur le Mac (lot F, 22 décembre 2026 : avant, le Mac
/// gardait les images venues d'un téléphone sans les montrer). Vignettes sous
/// l'éditeur, comme sur iPhone (ImageStrip) et Android (NoteImages.kt). Clic :
/// l'image s'ouvre dans l'app par défaut ; menu : Afficher dans le Finder,
/// Retirer l'image. Une image absente (pas encore arrivée par la synchro
/// Nextcloud) apparaît en gris.
struct NoteImageStrip: View {
    let noteUUID: String
    let names: [String]
    let onRemove: (String) -> Void

    @State private var pendingRemove: String?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(names, id: \.self) { name in
                    tile(name)
                }
            }
            .padding(.horizontal, 12)
        }
        .frame(height: 96)
        .padding(.vertical, 6)
        .background(Palette.fieldColor)
        .overlay(alignment: .top) { Rectangle().fill(Palette.lineColor).frame(height: 1) }
        .confirmationDialog("Retirer cette image de la note ?", isPresented: Binding(
            get: { pendingRemove != nil }, set: { if !$0 { pendingRemove = nil } })) {
            Button("Retirer l'image", role: .destructive) {
                if let name = pendingRemove { onRemove(name) }
                pendingRemove = nil
            }
        } message: {
            Text("Le fichier est supprimé de cet appareil. Le texte reconnu, devenu du texte de la note, reste.")
        }
    }

    private func url(_ name: String) -> URL? {
        NoteAttachments.fileURL(noteUUID: noteUUID, name: name)
    }

    @ViewBuilder
    private func tile(_ name: String) -> some View {
        let file = url(name).flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        Button {
            if let file { NSWorkspace.shared.open(file) }
        } label: {
            ThumbnailView(file: file)
                .frame(width: 120, height: 84)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Palette.lineColor, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help(file == nil ? "Image pas encore arrivée sur ce Mac (synchro Nextcloud)" : "Ouvrir l'image")
        .contextMenu {
            if let file {
                Button("Ouvrir") { NSWorkspace.shared.open(file) }
                Button("Afficher dans le Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
            }
            Button("Retirer l'image…", role: .destructive) { pendingRemove = name }
        }
    }
}

/// Une vignette, faite hors du fil principal et gardée en cache.
private struct ThumbnailView: View {
    let file: URL?
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 2).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").foregroundStyle(Palette.secondaryColor)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: file) {
            guard let file else { image = nil; return }
            image = await ThumbnailCache.shared.thumbnail(for: file)
        }
    }
}

/// Vignettes des images de note : une par fichier et date de modification
/// (une image remplacée par la synchro a sa nouvelle vignette), faites par
/// ImageIO à 240 px au plus, jamais sur le fil principal. Partagé par les
/// fenêtres ; au plus `limit` vignettes gardées.
actor ThumbnailCache {
    static let shared = ThumbnailCache()
    static let maxPixelSize = 240
    private let limit = 200
    private var cache: [String: CGImage] = [:]
    private var order: [String] = []

    nonisolated static func key(for file: URL) -> String {
        let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return "\(file.path)|\(date?.timeIntervalSince1970 ?? 0)"
    }

    func thumbnail(for file: URL) async -> CGImage? {
        let key = Self.key(for: file)
        if let hit = cache[key] { return hit }
        let made = await Task.detached(priority: .utility) { Self.make(file) }.value
        guard let made else { return nil }
        cache[key] = made
        order.append(key)
        if order.count > limit { cache[order.removeFirst()] = nil }
        return made
    }

    nonisolated static func make(_ file: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
