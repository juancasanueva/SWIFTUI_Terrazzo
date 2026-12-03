import SwiftUI

/// A workspace's layout buttons and window-count buttons, used by the menu bar panel and by Settings.
/// The window counts move to a line of their own when both don't fit side by side.
struct LayoutChoiceControls: View {
    let choice: LayoutChoice
    let onKind: (LayoutKind) -> Void
    let onCount: (Int) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                kinds
                Spacer(minLength: 12)
                counts
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack { kinds }
                HStack { counts }
            }
        }
    }

    private var kinds: some View {
        ForEach(LayoutKind.allCases, id: \.self) { option in
            Button {
                onKind(option)
            } label: {
                Image(systemName: option.symbol).frame(width: 26, height: 20)
            }
            .buttonStyle(.bordered)
            .tint(option == choice.kind ? .accentColor : nil)
            .disabled(choice.isVertical && option == .columns)
            .help(Text(option.title))
            .accessibilityLabel(Text(option.title))
        }
    }

    /// The scrolling and dwindle layouts have no window limit, so they show no counts.
    @ViewBuilder private var counts: some View {
        if choice.kind != .scrolling, choice.kind != .dwindle {
            ForEach(1...(choice.maxCount == 5 ? 5 : 4), id: \.self) { count in
                Button("\(count)") { onCount(count) }
                    .buttonStyle(.bordered)
                    .tint(count == choice.count ? .accentColor : nil)
                    .disabled(count > choice.maxCount)
                    .fixedSize()
            }
        }
    }
}
