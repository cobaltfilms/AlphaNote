import SwiftUI
import UIKit

/// Une image jointe : `attachments/<uuid de la note>/<nom>`.
struct AttachmentRef: Identifiable, Hashable {
    let noteUUID: String
    let name: String
    var id: String { "\(noteUUID)/\(name)" }
    /// nil : identifiant ou nom refusé (voir `NoteAttachments.fileURL`).
    var url: URL? { NoteAttachments.fileURL(noteUUID: noteUUID, name: name) }
    /// L'image, si elle est sur cet appareil.
    var image: UIImage? { url.flatMap { UIImage(contentsOfFile: $0.path) } }
}

/// Vignettes des images de la note, sous l'éditeur (Android : NoteImages.kt).
/// Une image référencée mais absente (ajoutée sur un autre appareil et
/// pas encore arrivée par la synchro Nextcloud) apparaît en gris.
struct ImageStrip: View {
    let noteUUID: String
    let names: [String]
    let onOpen: (String) -> Void

    // Une image : en grand, sur toute la largeur. Plusieurs : vignettes
    // plus grandes qu'avant, qu'on fait défiler.
    var body: some View {
        Group {
            if names.count == 1, let name = names.first {
                Button { onOpen(name) } label: {
                    tile(AttachmentRef(noteUUID: noteUUID, name: name))
                        .frame(maxWidth: .infinity)
                        .frame(height: 210)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 12)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(names, id: \.self) { name in
                            Button { onOpen(name) } label: {
                                tile(AttachmentRef(noteUUID: noteUUID, name: name))
                                    .frame(width: 150, height: 150)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                }
            }
        }
        .padding(.vertical, 10)
        .background(Palette.windowColor)
    }

    private func tile(_ ref: AttachmentRef) -> some View {
        Group {
            if let image = ref.image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Palette.fieldColor)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityLabel("Image jointe")
    }
}

/// Visionneuse plein écran : zoom au pincement, partage, suppression.
struct ImageViewer: View {
    let ref: AttachmentRef
    let onDelete: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let image = ref.image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(scale)
                        .gesture(MagnifyGesture()
                            .onChanged { scale = max(1, $0.magnification) }
                            .onEnded { _ in withAnimation { scale = 1 } })
                } else {
                    ContentUnavailableView("Image absente de cet appareil", systemImage: "photo",
                                           description: Text("Elle a été ajoutée sur un autre appareil et arrivera avec la synchronisation Nextcloud."))
                        .foregroundStyle(.white)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Fermer") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let url = ref.url, FileManager.default.fileExists(atPath: url.path) {
                        ShareLink(item: url)
                    }
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Image(systemName: "trash")
                    }
                }
            }
            .toolbarBackground(.visible, for: .navigationBar)
            .confirmationDialog("Retirer cette image de la note ?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Retirer", role: .destructive, action: onDelete)
            }
        }
    }
}
