import Foundation

struct SemanticSearchHit: Identifiable, Equatable {
    var id: String { note.uuid }
    let note: Note
    let score: Double
}

actor VectorIndex {
    static let shared = VectorIndex()

    func search(query: String, notes: [Note], topK: Int) async -> [SemanticSearchHit] {
        let queryVector = HashEmbedding.embed(text: query)
        let embeddings = await EmbeddingStore.shared.fetchAllEmbeddings()
        let byUUID = Dictionary(embeddings.map { ($0.noteUUID, $0.vector) }, uniquingKeysWith: { _, last in last })

        let scored: [SemanticSearchHit] = notes.compactMap { note in
            guard let vector = byUUID[note.uuid], !vector.isEmpty,
                  Self.sharesWord(query: query, text: note.effectiveTitle + "\n" + note.content) else { return nil }
            let lexical = lexicalScore(query: query, note: note)
            let semantic = HashEmbedding.cosineSimilarity(queryVector, vector)
            let score = (0.65 * semantic) + (0.35 * lexical)
            guard score > 0.05 else { return nil }
            return SemanticSearchHit(note: note, score: score)
        }

        return Array(scored.sorted { $0.score > $1.score }.prefix(max(1, topK)))
    }

    /// Garde-fou du hachage sur 64 cases, qui rapproche des notes sans
    /// rapport : un mot de la recherche (3 lettres ou plus, accents et pluriel
    /// simple ignorés, mots vides exclus) doit commencer un mot du texte.
    nonisolated static func sharesWord(query: String, text: String) -> Bool {
        let wanted = Set(ThemeSorter.tokens(query))
        guard !wanted.isEmpty else { return false }
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "fr_FR")).lowercased()
        let words = Set(folded.split { !$0.isLetter && !$0.isNumber }.map { ThemeSorter.stem(String($0)) })
        return wanted.contains { token in words.contains { $0.hasPrefix(token) } }
    }

    private func lexicalScore(query: String, note: Note) -> Double {
        let q = query.lowercased()
        let text = (note.effectiveTitle + "\n" + note.content).lowercased()
        guard !q.isEmpty else { return 0 }
        if text.contains(q) { return 1.0 }

        let tokens = q.split { !$0.isLetter && !$0.isNumber }
        guard !tokens.isEmpty else { return 0 }
        let matched = tokens.filter { text.contains($0) }.count
        return Double(matched) / Double(tokens.count)
    }
}
