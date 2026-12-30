// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcChatKit/ContextPopoverView.swift, Apache License 2.0. Changed: reads the engine's kinds and titles instead of names, menu-card look, scrolling lists, deferred total; bridge, stored disclosure state and measured time dropped.
import AppKit
import ShuttleCore
import SwiftUI

nonisolated struct ContextPopoverModel: Equatable {
    struct Row: Equatable, Identifiable {
        let id: String
        let name: String
        let tokens: Int
        let share: String
        /// The category's place among the used ones, in the agent's order; nil outside the total.
        let swatch: Int?
    }

    let summary: String
    let compactLine: String?
    let breakdownLine: String?
    let used: [Row]
    let unused: [Row]
    let lists: [ContextBreakdown.ItemList]
    let deferredTokens: Int?

    init(_ usage: ContextUsage) {
        let window = usage.windowTokens
        summary = "\(ActivityFormat.tokens(usage.usedTokens)) of \(ActivityFormat.tokens(window)) · "
            + ActivityFormat.percent(usage.fraction)
        compactLine = usage.autoCompactTokens.map { "Compacts automatically at \(ActivityFormat.tokens($0))" }
        breakdownLine = usage.breakdownNeedsSession ? "The breakdown appears once this session is running." : nil

        let categories = usage.breakdown?.categories ?? []
        func rows(_ kind: ContextBreakdown.Category.Kind) -> [Row] {
            categories.filter { $0.kind == kind }.enumerated().compactMap { index, category in
                guard category.tokens > 0 else { return nil }
                return Row(id: category.id, name: category.name, tokens: category.tokens,
                           share: Self.share(category.tokens, of: window), swatch: kind == .used ? index : nil)
            }
        }
        used = rows(.used).sorted { $0.tokens > $1.tokens }
        unused = rows(.free) + rows(.buffer)
        lists = usage.breakdown?.lists.filter { !$0.items.isEmpty } ?? []
        let deferred = rows(.deferred).map(\.tokens).reduce(0, +)
        deferredTokens = deferred > 0 ? deferred : nil
    }

    static func share(_ tokens: Int, of window: Int) -> String {
        guard window > 0 else { return "—" }
        let percent = Double(tokens) / Double(window) * 100
        return tokens > 0 && percent < 0.05 ? "<0.1%" : String(format: "%.1f%%", percent)
    }

    static func shortened(_ text: String) -> String {
        guard text.hasPrefix("/") || text.hasPrefix("~/") else { return text }
        let parts = text.split(separator: "/")
        return parts.count > 3 ? "…/" + parts.suffix(3).joined(separator: "/") : text
    }
}

// See docs/notes/implementation-notes.md#context-meter
public struct ContextPopover: View {
    private let usage: ContextUsage?
    @State private var openLists: Set<String>
    @Environment(\.menuRoom) private var room

    private static let width: CGFloat = 320
    private static let padding: CGFloat = 14
    private static let contentWidth = width - 2 * padding
    private static let listHeight: CGFloat = 320
    private static let itemHeight: CGFloat = 20

    public init(usage: ContextUsage?) {
        self.init(usage: usage, openLists: [])
    }

    init(usage: ContextUsage?, openLists: Set<String>) {
        self.usage = usage
        _openLists = State(initialValue: openLists)
    }

    public var body: some View {
        ComposerMenuCard(width: Self.width, padding: 0) {
            ScrollView {
                content
                    .font(.system(size: TypeSize.small))
                    .monospacedDigit()
                    .padding(Self.padding)
                    .frame(width: Self.width, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: room)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Context")
    }

    @ViewBuilder private var content: some View {
        if let usage {
            let model = ContextPopoverModel(usage)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    title
                    Spacer(minLength: 8)
                    Text(model.summary)
                        .foregroundStyle(ShuttleTheme.secondaryText)
                }
                bar(usage, model)
                    .padding(.top, 10)
                ForEach([model.compactLine, model.breakdownLine].compactMap(\.self), id: \.self) { line in
                    Text(line)
                        .foregroundStyle(ShuttleTheme.secondaryText)
                        .padding(.top, 8)
                }
                if !model.used.isEmpty || !model.unused.isEmpty {
                    table(model)
                        .padding(.top, 12)
                }
                if !model.lists.isEmpty {
                    rule
                    ForEach(model.lists) { list($0) }
                }
                if let deferredTokens = model.deferredTokens {
                    rule
                    HStack(spacing: 8) {
                        Text("Loaded on demand")
                        Spacer(minLength: 8)
                        Text(ActivityFormat.tokens(deferredTokens))
                    }
                    .foregroundStyle(ShuttleTheme.secondaryText)
                    .padding(.vertical, 3)
                    .accessibilityElement(children: .combine)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                title
                Text("No reading yet. It appears once this session is running.")
                    .foregroundStyle(ShuttleTheme.secondaryText)
            }
        }
    }

    private var title: some View {
        Text("Context")
            .font(.heading(TypeSize.body))
            .accessibilityAddTraits(.isHeader)
    }

    private var rule: some View {
        MenuDivider()
            .padding(.horizontal, -4)
            .padding(.vertical, 2)
    }

    // MARK: - Bar

    private func bar(_ usage: ContextUsage, _ model: ContextPopoverModel) -> some View {
        let total = max(usage.windowTokens, model.used.map(\.tokens).reduce(0, +), 1)
        return HStack(spacing: 0) {
            if model.used.isEmpty {
                Rectangle()
                    .fill(ContextLevel(fraction: usage.fraction).color)
                    .frame(width: Self.contentWidth * usage.fraction)
            } else {
                ForEach(model.used) { row in
                    let width = Self.contentWidth * CGFloat(row.tokens) / CGFloat(total)
                    Rectangle()
                        .fill(ContextSwatch.color(row.swatch))
                        .padding(.trailing, min(1, width / 4))
                        .frame(width: width)
                }
            }
        }
        .frame(width: Self.contentWidth, height: 6, alignment: .leading)
        .background(ShuttleTheme.hairline)
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }

    // MARK: - Categories

    private func table(_ model: ContextPopoverModel) -> some View {
        VStack(spacing: 0) {
            ForEach(model.used) { categoryRow($0) }
            ForEach(model.unused) { categoryRow($0) }
                .foregroundStyle(ShuttleTheme.secondaryText)
        }
    }

    private func categoryRow(_ row: ContextPopoverModel.Row) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(row.swatch == nil ? ShuttleTheme.hairline : ContextSwatch.color(row.swatch))
                .frame(width: 8, height: 8)
            Text(verbatim: row.name)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(ActivityFormat.tokens(row.tokens))
                .foregroundStyle(ShuttleTheme.secondaryText)
            Text(row.share)
                .frame(width: 44, alignment: .trailing)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Lists

    private func list(_ list: ContextBreakdown.ItemList) -> some View {
        let isOpen = openLists.contains(list.id)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if isOpen { openLists.remove(list.id) } else { openLists.insert(list.id) }
            } label: {
                HStack(spacing: 8) {
                    MenuChevron()
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .frame(width: 8)
                    Text(verbatim: "\(list.title) · \(list.items.count)")
                        .font(.system(size: TypeSize.small))
                        .lineLimit(1)
                }
            }
            .buttonStyle(MenuRowStyle(verticalPadding: 4))
            .padding(.horizontal, -10)
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            if isOpen {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(list.items.enumerated()), id: \.offset) { itemRow($1) }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(CGFloat(list.items.count) * Self.itemHeight, Self.listHeight))
                .padding(.bottom, 4)
            }
        }
    }

    private func itemRow(_ item: ContextBreakdown.Item) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: ContextPopoverModel.shortened(item.name))
                .truncationMode(.middle)
                .layoutPriority(1)
            if let detail = item.detail, !detail.isEmpty {
                Text(verbatim: ContextPopoverModel.shortened(detail))
                    .foregroundStyle(ShuttleTheme.secondaryText)
            }
            Spacer(minLength: 8)
            Text(ActivityFormat.tokens(item.tokens))
                .foregroundStyle(ShuttleTheme.secondaryText)
                .fixedSize()
                .layoutPriority(2)
        }
        .font(.system(size: TypeSize.small))
        .lineLimit(1)
        .padding(.leading, 16)
        .frame(height: Self.itemHeight)
        .contentShape(Rectangle())
        .help([item.name, item.detail].compactMap(\.self).joined(separator: "\n"))
        .accessibilityElement(children: .combine)
    }
}

enum ContextSwatch {
    nonisolated static let values: [(light: UInt32, dark: UInt32)] = [
        (0x1B3A57, 0xF5E6C8), (0xD9622B, 0xE07A45), (0x0F9A80, 0x2FAE93), (0xB07C00, 0xC08E25),
        (0xD0568A, 0xDD6B9C), (0x3F8A2E, 0x5FAE4A), (0x7A58D6, 0xA384EA), (0x6E6658, 0xA8A294),
    ]

    private static let colors = values.map { value in
        Color(nsColor: NSColor(name: nil) { appearance in
            rgb(appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? value.dark : value.light)
        })
    }

    static func color(_ index: Int?) -> Color {
        guard let index, colors.indices.contains(index) else { return ShuttleTheme.tertiaryText }
        return colors[index]
    }

    nonisolated static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
