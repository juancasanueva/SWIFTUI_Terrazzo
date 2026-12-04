import SwiftUI

/// A workspace's layout buttons and window-count buttons, or column-width buttons in the scrolling layout,
/// used by the menu bar panel and by Settings. The second group moves to a line of its own when both don't
/// fit side by side.
struct LayoutChoiceControls: View {
    let choice: LayoutChoice
    let onKind: (LayoutKind) -> Void
    let onCount: (Int) -> Void
    let onColumnWidth: (ScrollingColumnWidth) -> Void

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

    /// The scrolling and dwindle layouts have no window limit, so they show no counts; the scrolling layout
    /// shows how wide its columns start instead.
    @ViewBuilder private var counts: some View {
        if choice.kind == .scrolling {
            ForEach(ScrollingColumnWidth.allCases, id: \.self) { width in
                Button(width.shortLabel) { onColumnWidth(width) }
                    .buttonStyle(.bordered)
                    .tint(width == choice.columnWidth ? .accentColor : nil)
                    .fixedSize()
                    .help(Text(width.title))
                    .accessibilityLabel(Text(width.title))
            }
        } else if choice.kind != .dwindle {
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

extension ScrollingColumnWidth {
    /// The share of the screen, as the column-width buttons show it.
    var shortLabel: String {
        switch self {
        case .third: "1/3"
        case .half: "1/2"
        case .twoThirds: "2/3"
        case .full: "1"
        }
    }

    var title: LocalizedStringResource {
        switch self {
        case .third: "One-third"
        case .half: "Half"
        case .twoThirds: "Two-thirds"
        case .full: "Whole screen"
        }
    }
}
