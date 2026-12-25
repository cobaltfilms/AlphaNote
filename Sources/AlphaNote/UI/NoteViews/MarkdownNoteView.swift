import SwiftUI

/// « Brut | Interprété » : le même texte, tel qu'écrit ou mis en forme (macOS et iOS).
struct MarkdownSwitch: View {
    @Binding var isInterpreted: Bool
    /// Place comptée (petite fenêtre du Mac) : un seul bouton, allumé quand c'est interprété.
    var compact = false
    var font: Font = .system(size: 10.5, weight: .semibold)

    var body: some View {
        if compact {
            Button { isInterpreted.toggle() } label: {
                Image(systemName: "textformat")
                    .font(font)
                    .foregroundStyle(isInterpreted ? Palette.onPastelColor : Palette.secondaryColor)
                    .padding(.horizontal, 7)
                    .frame(height: 20)
                    .background(Capsule(style: .continuous).fill(isInterpreted ? Palette.accent2Pastel : Palette.fieldColor))
                    .overlay(Capsule(style: .continuous).strokeBorder(Palette.lineColor))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel("Markdown interprété")
            .accessibilityAddTraits(isInterpreted ? .isSelected : [])
            .help(isInterpreted ? "Revenir au texte brut (⌥⌘I)" : "Interpréter le Markdown (⌥⌘I)")
        } else {
            segments
        }
    }

    private var segments: some View {
        HStack(spacing: 0) {
            segment("Brut", interpreted: false)
            segment("Interprété", interpreted: true)
        }
        .padding(2)
        .background(Capsule(style: .continuous).fill(Palette.fieldColor))
        .overlay(Capsule(style: .continuous).strokeBorder(Palette.lineColor))
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Affichage du Markdown")
    }

    private func segment(_ title: String, interpreted: Bool) -> some View {
        let selected = isInterpreted == interpreted
        return Button { isInterpreted = interpreted } label: {
            Text(title)
                .font(font)
                .foregroundStyle(selected ? Palette.onPastelColor : Palette.secondaryColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 2.5)
                .frame(minHeight: 17)
                .background(Capsule(style: .continuous).fill(selected ? Palette.accent2Pastel : .clear))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(interpreted ? "Markdown interprété" : "Texte brut")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(interpreted ? "markdownInterpreted" : "markdownRaw")
        .help(interpreted ? "Markdown interprété (⌥⌘I)" : "Texte brut, à modifier (⌥⌘I)")
    }
}

/// Une note de texte, son Markdown interprété. Lecture seule, sauf les cases.
struct MarkdownNoteView: View, Equatable {
    let text: String
    let fontSize: Double
    /// Case touchée : la ligne du texte où elle se trouve.
    let onToggle: (Int) -> Void

    /// Rien n'est relu tant que le texte et la taille ne changent pas.
    static func == (a: Self, b: Self) -> Bool { a.text == b.text && a.fontSize == b.fontSize }

    var body: some View {
        let blocks = NoteMarkdown.blocks(text)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in
                    row(block).padding(.top, index == 0 ? 0 : gap(blocks[index - 1], block))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
        .textSelection(.enabled)
        .tint(Palette.accent2Color)
        .background(Palette.contentColor)
        .accessibilityIdentifier("markdownView")
    }

    private func gap(_ before: NoteMarkdown.Block, _ block: NoteMarkdown.Block) -> CGFloat {
        if before.isListItem, block.isListItem { return fontSize * 0.3 }
        if block.kind == .heading { return fontSize * 1.3 }
        return before.kind == .heading ? fontSize * 0.45 : fontSize * 0.75
    }

    private func headingSize(_ level: Int) -> CGFloat {
        fontSize * [1.65, 1.35, 1.15, 1.05, 1, 1][min(max(level, 1), 6) - 1]
    }

    @ViewBuilder
    private func row(_ block: NoteMarkdown.Block) -> some View {
        switch block.kind {
        case .heading:
            styled(block.text, size: headingSize(block.level), weight: .bold)
                .accessibilityAddTraits(.isHeader)
        case .paragraph:
            styled(block.text)
        case .bullet:
            item(block) {
                // Un rond plein, puis un cercle pour les sous-listes, à mi-hauteur des minuscules.
                Circle()
                    .strokeBorder(Palette.accentColor, lineWidth: 1.2)
                    .background(Circle().fill(block.level % 2 == 0 ? Palette.accentColor : .clear))
                    .frame(width: fontSize * 0.36, height: fontSize * 0.36)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + fontSize * 0.27 }
                    .accessibilityHidden(true)
            }
        case .ordered:
            item(block) { Text(block.marker).monospacedDigit().foregroundStyle(Palette.accentColor) }
        case .task:
            item(block) {
                Button { onToggle(block.line) } label: {
                    Image(systemName: block.checked ? "checkmark.square.fill" : "square")
                        .foregroundStyle(block.checked ? Palette.accent2Color : Palette.secondaryColor)
                        .contentShape(Rectangle().inset(by: -8))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(block.text)
                .accessibilityValue(block.checked ? "Coché" : "À faire")
            }
        case .quote:
            HStack(spacing: 10) {
                ForEach(0..<min(block.level, 4), id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 1.5).fill(Palette.accent2Pastel).frame(width: 3)
                }
                styled(block.text, color: Palette.secondaryColor)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .code:
            Text(verbatim: block.text)
                .font(.system(size: fontSize * 0.9, design: .monospaced))
                .foregroundStyle(Palette.textColor)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.sidebarColor))
        case .rule:
            Rectangle().fill(Palette.lineColor).frame(height: 1)
        case .table:
            #if os(iOS)
            // Large tableau sur un petit écran : il défile de côté.
            ScrollView(.horizontal, showsIndicators: false) { table(block, maxCell: 220) }
            #else
            // Sur Mac, un balayage de côté change de note : les cellules passent à la ligne.
            table(block, maxCell: nil)
            #endif
        }
    }

    private func item(_ block: NoteMarkdown.Block, @ViewBuilder marker: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            marker().font(.system(size: fontSize, weight: .medium)).frame(minWidth: fontSize)
            styled(block.text, color: block.checked ? Palette.secondaryColor : Palette.textColor, strike: block.checked)
        }
        .padding(.leading, CGFloat(min(block.level, 6)) * fontSize * 1.4)
    }

    private func table(_ block: NoteMarkdown.Block, maxCell: CGFloat?) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 6) {
            ForEach(Array(block.rows.enumerated()), id: \.offset) { index, cells in
                GridRow {
                    ForEach(Array(cells.enumerated()), id: \.offset) { column, cell in
                        let alignment = block.alignments[column]
                        Text(attributed(cell, size: fontSize, weight: index == 0 ? .semibold : .regular, strike: false))
                            .foregroundStyle(Palette.textColor)
                            .multilineTextAlignment(alignment == .center ? .center : alignment == .trailing ? .trailing : .leading)
                            .frame(maxWidth: maxCell)
                            .gridColumnAlignment(alignment == .center ? .center : alignment == .trailing ? .trailing : .leading)
                    }
                }
                Rectangle().fill(Palette.lineColor).frame(height: index == 0 ? 1.5 : 0.5).gridCellUnsizedAxes(.horizontal)
            }
        }
    }

    private func styled(_ text: String, size: CGFloat? = nil, weight: Font.Weight = .regular,
                        color: Color = Palette.textColor, strike: Bool = false) -> some View {
        Text(attributed(text, size: size ?? fontSize, weight: weight, strike: strike))
            .foregroundStyle(color)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func attributed(_ text: String, size: CGFloat, weight: Font.Weight, strike: Bool) -> AttributedString {
        NoteMarkdown.spans(text).reduce(into: AttributedString()) { result, span in
            var part = AttributedString(span.text)
            var font = Font.system(size: span.style.code ? size * 0.92 : size, weight: span.style.bold && weight == .regular ? .bold : weight,
                                   design: span.style.code ? .monospaced : .default)
            if span.style.italic { font = font.italic() }
            part.font = font
            if span.style.code { part.backgroundColor = Palette.sidebarColor }
            if strike || span.style.strike { part.strikethroughStyle = .single }
            if let link = span.style.link, let url = URL(string: link) {
                part.link = url
                part.foregroundColor = Palette.accent2Color
                part.underlineStyle = .single
            }
            result += part
        }
    }
}
