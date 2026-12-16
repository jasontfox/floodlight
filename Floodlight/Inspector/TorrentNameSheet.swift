import SwiftUI
import UIKit

struct TorrentNameSheet: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss

    let currentName: () -> String

    var body: some View {
        let palette = BrandPalette(scheme: scheme)
        let name = currentName()

        NavigationStack {
            ScrollView {
                Text(verbatim: name)
                    .textSelection(.enabled)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .accessibilityIdentifier("torrent-name-sheet-name")
            }
            .foregroundStyle(palette.primaryText)
            .background(palette.background.ignoresSafeArea())
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button {
                    UIPasteboard.general.string = name
                } label: {
                    Text("Copy name")
                        .font(.body.weight(.semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.accent)
                .background(palette.surface)
                .accessibilityIdentifier("torrent-name-sheet-copy")
            }
            .navigationTitle("Original name")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("torrent-name-sheet-done")
                }
            }
        }
        .tint(palette.accent)
    }
}
