import AppKit
import ShuttleCore
import SwiftUI
import Testing
@testable import ShuttleUI

@MainActor
@Suite struct UserBubbleTests {
    private static let column: CGFloat = 680
    private static let long = String(repeating: "A long message that wraps over several lines. ", count: 3)
    private static let sentAt = Date(timeIntervalSince1970: 1_797_799_841)

    // MARK: - Time

    @Test func timeText() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour,
                                                            minute: minute)))
        }
        func text(_ date: Date, now: Date) -> String {
            MessageTime.text(for: date, now: now, calendar: calendar, locale: Locale(identifier: "en_US"))
        }
        let sent = try date(12, 20, 15, 42)
        #expect(text(sent, now: try date(12, 20, 23, 59)) == "3:42 PM")
        #expect(text(sent, now: try date(12, 21, 0, 1)) == "Dec 20, 3:42 PM")
        #expect(text(sent, now: try date(12, 22, 9, 0)) == "Dec 20, 3:42 PM")
    }

    // MARK: - Layout

    private static func message(_ text: String, attachments: [ThreadAttachment] = [], isQueued: Bool = false,
                                sentAt: Date? = sentAt, sendNow: SendNowState? = nil,
                                hovered: Bool = false) -> UserMessageView {
        UserMessageView(text: text, attachments: attachments, isQueued: isQueued, sentAt: sentAt, sendNow: sendNow,
                        hover: MessageHover(isOver: hovered))
    }

    private static func host(_ view: some View) -> NSView {
        let host = NSHostingView(rootView: view.frame(width: column).background(Color.white))
        host.appearance = NSAppearance(named: .aqua)
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        return host
    }

    /// What is drawn on the white column, in points from the top left: the bubble, and the footer when it shows.
    private static func drawn(_ message: UserMessageView, below top: Int = 0) async throws -> CGRect {
        let picture = try picture(of: host(message))
        await Task.yield()
        return try #require(await picture.drawn(below: top), "nothing drawn")
    }

    private static func picture(of host: NSView) throws -> Picture {
        let size = host.bounds.size
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
            bitsPerPixel: 0))
        bitmap.size = size
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let bytes = Data(bytes: try #require(bitmap.bitmapData), count: bitmap.bytesPerRow * bitmap.pixelsHigh)
        return Picture(bytes: bytes, wide: bitmap.pixelsWide, high: bitmap.pixelsHigh, rowBytes: bitmap.bytesPerRow)
    }

    /// RGBA at two pixels a point, scanned off the main actor so other suites' tests get their turns.
    private nonisolated struct Picture: Sendable {
        let bytes: Data
        let wide, high, rowBytes: Int

        @concurrent func drawn(below top: Int) async -> CGRect? {
            bytes.withUnsafeBytes { (pixels: UnsafeRawBufferPointer) in
                var (minX, minY, maxX, maxY) = (Int.max, Int.max, -1, -1)
                for y in (top * 2)..<high {
                    let blues = stride(from: y * rowBytes + 2, to: y * rowBytes + wide * 4, by: 4)
                    guard let first = blues.first(where: { pixels[$0] < 247 }),
                          let last = blues.reversed().first(where: { pixels[$0] < 247 }) else { continue }
                    minX = min(minX, (first - y * rowBytes) / 4)
                    maxX = max(maxX, (last - y * rowBytes) / 4)
                    (minY, maxY) = (min(minY, y), y)
                }
                guard maxX >= 0 else { return nil }
                return CGRect(x: Double(minX) / 2, y: Double(minY) / 2, width: Double(maxX - minX + 1) / 2,
                              height: Double(maxY - minY + 1) / 2)
            }
        }
    }

    @Test func aLongMessageStopsAtEightyPercent() async throws {
        let bubble = try await Self.drawn(Self.message(Self.long))
        #expect(bubble.width <= 544)
        #expect(bubble.width > 544 - 40, "a wrapped line ends within a word of the limit: \(bubble.width)")
        #expect(abs(bubble.maxX - Self.column) <= 0.5)

        let unbroken = try await Self.drawn(Self.message(String(repeating: "m", count: 100)))
        #expect(unbroken.width <= 544 && unbroken.width > 544 - 16, "\(unbroken.width)")
    }

    @Test func aShortMessageHugsItsText() async throws {
        let bubble = try await Self.drawn(Self.message("ok"))
        #expect(bubble.width < 100, "\(bubble.width)")
        #expect(bubble.width > 28)
        #expect(abs(bubble.maxX - Self.column) <= 0.5)
    }

    @Test func theLayoutOffersEightyPercent() async {
        final class Seen { var frame = CGRect.zero }
        let seen = Seen()
        let host = NSHostingView(rootView: TrailingBubbleLayout {
            Color.gray.frame(height: 30)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("column")) } action: { seen.frame = $0 }
        }.frame(width: Self.column).coordinateSpace(.named("column")))
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(seen.frame == CGRect(x: 136, y: 0, width: 544, height: 30))
    }

    @Test func hoveringMovesNothing() async throws {
        for text in ["ok", Self.long] {
            let still = Self.host(Self.message(text))
            let height = still.fittingSize.height
            for other in [Self.message(text, isQueued: true), Self.message(text, isQueued: true, hovered: true),
                          Self.message(text, sentAt: nil, hovered: true)] {
                #expect(Self.host(other).fittingSize.height == height)
                await Task.yield()
            }
            let hovered = Self.host(Self.message(text, hovered: true))
            #expect(hovered.fittingSize.height == height)
            let bubble = try #require(await Self.picture(of: still).drawn(below: 0))
            let withFooter = try #require(await Self.picture(of: hovered).drawn(below: 0))
            #expect(abs(height - bubble.maxY - 20) <= 0.5, "the footer's room is always there")
            #expect(withFooter.minY == bubble.minY)
            #expect(withFooter.maxY > bubble.maxY, "the footer shows on hover")
        }
    }

    private struct Turns: View {
        let hovers: [MessageHover]

        var body: some View {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    ForEach(hovers.indices, id: \.self) { index in
                        UserMessageView(text: "ok", isQueued: false, sentAt: sentAt, hover: hovers[index])
                        Text(verbatim: String(repeating: long, count: 1 + index * 7 % 5))
                    }
                }
            }
            .frame(height: 400)
        }
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        view as? NSScrollView ?? view.subviews.lazy.compactMap(scrollView(in:)).first
    }

    /// Tests can't move the pointer, so this sets the state a hover sets.
    @Test func hoveringNeverMovesTheThread() async throws {
        let hovers = (0..<12).map { _ in MessageHover() }
        let host = Self.host(Turns(hovers: hovers))
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        let scrollView = try #require(Self.scrollView(in: host))
        let document = try #require(scrollView.documentView)
        var height: CGFloat = 0
        for _ in 0..<100 where height == 0 || height != document.frame.height {
            height = document.frame.height
            try await Task.sleep(for: .milliseconds(20))
        }
        for isOver in [true, false, true] {
            hovers.forEach { $0.isOver = isOver }
            try await Task.sleep(for: .milliseconds(20))
            #expect(document.frame.height == height)
        }
        let texts = try await AccessibilityText.read(in: host) { $0.contains("Copy message") }
        #expect(texts.contains("Copy message"), "no footer changed")
        #expect(document.frame.height == height)
    }

    @Test func copyingPutsTheTextOnThePasteboard() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setString("before", forType: .string)
        UserMessageView.copy("/plan two\nlines", to: pasteboard)
        #expect(pasteboard.string(forType: .string) == "/plan two\nlines")
    }

    @MainActor @Observable final class Copies {
        var mark = CopyMark() {
            didSet { if !mark.isShown, hiddenAt == nil { hiddenAt = .now } }
        }
        @ObservationIgnored var hiddenAt: ContinuousClock.Instant?
        @ObservationIgnored var isOnScreen = false
    }

    private struct CopyMarkHost: View {
        @Bindable var copies: Copies
        let delay: Duration

        var body: some View {
            Text(verbatim: copies.mark.isShown ? "Copied" : "Copy")
                .hidesCopyMark($copies.mark, after: delay)
                .onAppear { copies.isOnScreen = true }
        }
    }

    @Test func copyingAgainStartsTheCopiedMarkOver() async throws {
        let copies = Copies()
        let delay = Duration.milliseconds(400)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 100, height: 40), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: CopyMarkHost(copies: copies, delay: delay))
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        for _ in 0..<500 where !copies.isOnScreen { try await Task.sleep(for: .milliseconds(10)) }
        copies.mark.show()
        try await Task.sleep(for: .milliseconds(200))
        copies.hiddenAt = nil
        let copiedAgain = ContinuousClock.now
        copies.mark.show()
        for _ in 0..<500 where copies.hiddenAt == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(try #require(copies.hiddenAt) - copiedAgain >= delay)
    }

    @Test func knownSkillsAreColoredInTheBubble() {
        let text = "👩‍💻 /plan-it, then /other and /tools:lint"
        let colored = UserBubble.colored(text, skillNames: ["plan-it", "tools:lint"])
        #expect(String(colored.characters) == text)
        let names = colored.runs.filter { $0.foregroundColor == ActivityPalette.link }
            .map { String(colored[$0.range].characters) }
        #expect(names == ["/plan-it", "/tools:lint"])
    }

    // MARK: - VoiceOver

    @Test func voiceOverSaysTheMessageIsYours() async throws {
        let file = ThreadAttachment(ShuttleCore.Attachment(kind: .file, name: "a.txt", mediaType: nil, fileURL: nil,
                                                           data: nil))
        let texts = try await AccessibilityText.read(in: Self.host(Self.message("Look at this", attachments: [file])))
        #expect(texts.contains("You said: Look at this"), "\(texts)")
        #expect(texts.contains("You attached"), "\(texts)")
    }

    @Test func footerShowsTheTimeQueuedAndCopy() async throws {
        let host = Self.host(VStack {
            Self.message("still")
            Self.message("hovered", hovered: true)
            Self.message("queued", isQueued: true)
            Self.message("both", isQueued: true, hovered: true)
            Self.message("untimed", sentAt: nil, hovered: true)
        })
        let time = MessageTime.text(for: Self.sentAt, now: Date())
        #expect(try await AccessibilityText.read(in: host) == [
            "You said: still", time,
            "You said: hovered", time, time, "Copy message",
            "You said: queued", time, "Queued",
            "You said: both", time, time, "Copy message", "Queued",
            "You said: untimed", "Copy message",
        ])
    }

    @Test func aWaitingMessageOffersSendNow() async throws {
        let host = Self.host(VStack {
            Self.message("waits", isQueued: true, sendNow: .offered)
            Self.message("pressed", isQueued: true, sendNow: .sending)
        })
        let time = MessageTime.text(for: Self.sentAt, now: Date())
        #expect(try await AccessibilityText.read(in: host) == [
            "You said: waits", time, "Queued", "Send now", "You said: pressed", time, "Sending…",
        ])
        #expect(Self.host(Self.message("ok", isQueued: true, sendNow: .offered)).fittingSize.height
            == Self.host(Self.message("ok")).fittingSize.height)
    }

    // MARK: - Attachments

    @Test func attachmentsAlignRightOnEveryLine() async throws {
        let files = (1...3).map { number in
            ThreadAttachment(ShuttleCore.Attachment(kind: .file, name: "a rather long file name to cut \(number).txt",
                                                    mediaType: nil, fileURL: nil, data: nil))
        }
        let picture = try Self.picture(of: Self.host(Self.message("", attachments: files)))
        let all = try #require(await picture.drawn(below: 0))
        let lastLine = try #require(await picture.drawn(below: 50))
        #expect(all.width > 400 && lastLine.width < 300)
        #expect(abs(all.maxX - Self.column) <= 0.5)
        #expect(abs(lastLine.maxX - Self.column) <= 0.5)
    }
}
