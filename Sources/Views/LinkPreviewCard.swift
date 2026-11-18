import SwiftUI

/// Carte de résumé du lien survolé, à côté du curseur.
struct LinkPreviewOverlay: View {
    @ObservedObject var previewer: LinkPreviewer
    @ObservedObject var tab: BrowserTab

    private static let width: CGFloat = 330

    var body: some View {
        GeometryReader { geo in
            if let preview = previewer.preview, tab.hoveredLink != nil {
                let x = min(max(8, preview.point.x + 14), max(8, geo.size.width - Self.width - 8))
                // Sous le curseur ; au-dessus s'il est dans le bas de la page.
                let below = preview.point.y + 22
                let room = geo.size.height - below
                LinkPreviewCard(preview: preview)
                    .frame(width: Self.width)
                    .fixedSize(horizontal: false, vertical: true)
                    .alignmentGuide(.leading) { _ in -x }
                    .alignmentGuide(.top) { size in
                        room >= size.height + 8 ? -below : -max(8, preview.point.y - size.height - 12)
                    }
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .topLeading)))
            }
        }
        .allowsHitTesting(false)
    }
}

private struct LinkPreviewCard: View {
    let preview: LinkPreviewer.Preview

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Favicon(url: preview.url, size: 14)
                Text(AddressLabel.short(preview.url))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "sparkles")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AssistantPanel.violet)
            }
            if let title = preview.title {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(2)
            }
            if preview.summary.isEmpty && preview.loading {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(preview.title == nil ? "Lecture de la page…" : "Résumé…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            } else if !preview.summary.isEmpty {
                Text(LocalizedStringKey(preview.summary))
                    .font(.system(size: 12.5))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note = preview.note {
                Text(note)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .cardBackground(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.22), radius: 12, y: 4)
    }
}
