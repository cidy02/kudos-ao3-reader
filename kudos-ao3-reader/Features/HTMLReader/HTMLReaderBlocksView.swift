import SwiftUI

/// One block's words as the author styled them, for the Mac's HTML reader.
nonisolated enum HTMLReaderStyledText {
    static func text(for block: HTMLReaderDocument.Block, size: Double) -> AttributedString {
        let size = blockSize(block.kind, body: size)
        var whole = AttributedString(block.prefix)
        whole.swiftUI.font = Font.system(size: size)
        for run in block.runs {
            let isShifted = run.superscript || run.subscriptText
            let isFixed = run.monospace || block.kind == .preformatted
            var font = Font.system(
                size: isShifted ? size * 0.75 : size,
                weight: run.bold ? .bold : .regular,
                design: isFixed ? .monospaced : .default
            )
            if run.italic { font = font.italic() }
            var piece = AttributedString(run.text)
            piece.swiftUI.font = font
            if run.underline || run.link { piece.swiftUI.underlineStyle = Text.LineStyle.single }
            if run.strike { piece.swiftUI.strikethroughStyle = Text.LineStyle.single }
            if run.superscript { piece.swiftUI.baselineOffset = CGFloat(size * 0.35) }
            if run.subscriptText { piece.swiftUI.baselineOffset = CGFloat(-size * 0.15) }
            whole += piece
        }
        return whole
    }

    private static func blockSize(_ kind: HTMLReaderDocument.BlockKind, body: Double) -> Double {
        guard case let .heading(level) = kind else { return body }
        return body * (level <= 1 ? 1.5 : level == 2 ? 1.3 : 1.12)
    }
}

#if os(macOS)
/// A part of a chapter on the Mac: its blocks in one scroll view, opened at a place and
/// saying where it is scrolled to. A new part needs a new view (`id`), or the next chapter
/// would open as far down as the last one was read.
struct HTMLReaderBlocksView: View {
    let blocks: ArraySlice<HTMLReaderDocument.Block>
    let size: Double
    /// How far down it opens, 0…1 of what can be scrolled.
    let start: Double
    /// Called with 0…1 as the reader scrolls, and with nil once all of it is in the window.
    let onScroll: (Double?) -> Void

    private nonisolated enum Reach: Equatable, Sendable { case unknown, fits, scrolled(Double) }

    /// The scroll view says where it is before it has gone to `start`. That isn't the reader.
    @State private var isPlaced = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: size * 0.9) {
                ForEach(blocks.indices, id: \.self) { row(blocks[$0]) }
            }
            .padding()
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(UnitPoint(x: 0.5, y: start), for: .initialOffset)
        .onScrollGeometryChange(for: Reach.self) { geometry in
            guard geometry.containerSize.height > 0, geometry.contentSize.height > 0 else { return .unknown }
            let range = geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom
                - geometry.containerSize.height
            guard range > 1 else { return .fits }
            // The last line in view is the end, whatever the insets add below it.
            if geometry.visibleRect.maxY >= geometry.contentSize.height - 1 { return .scrolled(1) }
            return .scrolled(min(max((geometry.contentOffset.y + geometry.contentInsets.top) / range, 0), 1))
        } action: { _, reach in
            if reach == .fits { return onScroll(nil) }
            guard case let .scrolled(value) = reach else { return }
            if !isPlaced {
                guard abs(value - start) < 0.02 else { return }
                isPlaced = true
            }
            onScroll(value)
        }
        .task {
            // A place that can't be reached exactly mustn't stop scrolling from counting.
            try? await Task.sleep(for: .seconds(1))
            isPlaced = true
        }
    }

    @ViewBuilder private func row(_ block: HTMLReaderDocument.Block) -> some View {
        if block.kind == .rule {
            Divider().padding(.vertical, size * 0.5)
        } else {
            let isRightToLeft = block.rightToLeft == true
            Text(HTMLReaderStyledText.text(for: block, size: size))
                .multilineTextAlignment(alignment(of: block))
                .lineSpacing(size * 0.3)
                .textSelection(.enabled)
                .padding(.leading, Double(min(block.indent, 3)) * size * 1.4)
                .frame(maxWidth: .infinity, alignment: frameAlignment(of: block))
                .environment(\.layoutDirection, isRightToLeft ? .rightToLeft : .leftToRight)
                .accessibilityAddTraits(isHeading(block) ? .isHeader : [])
        }
    }

    private func isHeading(_ block: HTMLReaderDocument.Block) -> Bool {
        if case .heading = block.kind { return true }
        return false
    }

    /// `left` and `right` are the page's sides, whichever way the text runs.
    private func alignment(of block: HTMLReaderDocument.Block) -> TextAlignment {
        switch block.alignment {
        case .natural, .justified: .leading
        case .center: .center
        case .left: block.rightToLeft == true ? .trailing : .leading
        case .right: block.rightToLeft == true ? .leading : .trailing
        }
    }

    private func frameAlignment(of block: HTMLReaderDocument.Block) -> SwiftUI.Alignment {
        switch alignment(of: block) {
        case .center: .center
        case .trailing: .trailing
        case .leading: .leading
        }
    }
}
#endif
