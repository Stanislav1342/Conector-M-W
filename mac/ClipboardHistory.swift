import AppKit
import CryptoKit
import SwiftUI

struct ClipboardHistoryEntry: Identifiable {
    enum Kind {
        case text(String)
        case image(Data, NSImage)
    }

    let id = UUID()
    let kind: Kind
    let digest: Data
    let source: String
    let timestamp: Date
    var pinned = false

    var previewText: String {
        switch kind {
        case .text(let str):
            let singleLine = str
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\t", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return singleLine.count > 120 ? String(singleLine.prefix(120)) + "…" : singleLine
        case .image(_, let img):
            let w = Int(img.size.width)
            let h = Int(img.size.height)
            return "Изображение (\(w)×\(h))"
        }
    }
}

final class ClipboardHistory: ObservableObject {
    static let maxUnpinned = 15

    @Published private(set) var entries: [ClipboardHistoryEntry] = []

    func recordText(_ text: String, source: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let digest = Data(SHA256.hash(data: Data(("text:" + text).utf8)))
        insert(kind: .text(text), digest: digest, source: source)
    }

    func recordImage(_ pngData: Data, source: String) {
        guard !pngData.isEmpty, let image = NSImage(data: pngData) else { return }
        let digest = Data(SHA256.hash(data: pngData))
        insert(kind: .image(pngData, image), digest: digest, source: source)
    }

    func togglePin(_ id: UUID) {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[idx].pinned.toggle()
        sortEntries()
    }

    func remove(_ id: UUID) {
        entries.removeAll { $0.id == id }
    }

    func clearUnpinned() {
        entries.removeAll { !$0.pinned }
    }

    private func insert(kind: ClipboardHistoryEntry.Kind, digest: Data, source: String) {
        var wasPinned = false
        if let existing = entries.firstIndex(where: { $0.digest == digest }) {
            wasPinned = entries[existing].pinned
            entries.remove(at: existing)
        }
        var entry = ClipboardHistoryEntry(kind: kind, digest: digest, source: source, timestamp: Date())
        entry.pinned = wasPinned
        entries.insert(entry, at: 0)
        sortEntries()
        trimUnpinned()
    }

    private func sortEntries() {
        let pinned = entries.filter(\.pinned)
        let regular = entries.filter { !$0.pinned }
        entries = pinned + regular
    }

    private func trimUnpinned() {
        var unpinnedCount = 0
        entries.removeAll { entry in
            if entry.pinned { return false }
            unpinnedCount += 1
            return unpinnedCount > Self.maxUnpinned
        }
    }
}

private final class ClipboardHistoryPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class ClipboardHistoryController: ObservableObject {
    let history: ClipboardHistory
    @Published var selectedIndex = 0
    var onSelect: ((ClipboardHistoryEntry) -> Void)?

    private var panel: ClipboardHistoryPanel?
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?

    init(history: ClipboardHistory) {
        self.history = history
    }

    var isVisible: Bool {
        panel?.isVisible ?? false
    }

    func toggle() {
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    func show() {
        selectedIndex = 0
        let panel = ensurePanel()
        let width: CGFloat = 360
        let height: CGFloat = 400
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main ?? NSScreen.screens.first
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let posX = max(vf.minX + 12, min(mouse.x - width / 2, vf.maxX - width - 12))
        let posY = max(vf.minY + 12, min(mouse.y - height + 24, vf.maxY - height - 12))
        panel.setFrame(NSRect(x: posX, y: posY, width: width, height: height), display: true)
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        installMonitors()
    }

    func hide() {
        removeMonitors()
        panel?.orderOut(nil)
    }

    func select(_ entry: ClipboardHistoryEntry) {
        hide()
        onSelect?(entry)
    }

    private func ensurePanel() -> ClipboardHistoryPanel {
        if let panel { return panel }
        let frame = NSRect(x: 0, y: 0, width: 360, height: 400)
        let next = ClipboardHistoryPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                         backing: .buffered, defer: false)
        next.isOpaque = false
        next.backgroundColor = .clear
        next.hasShadow = true
        next.level = .floating
        next.hidesOnDeactivate = false
        next.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let rootView = ClipboardHistoryView(controller: self, history: history)
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = frame
        hosting.autoresizingMask = [.width, .height]

        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: frame)
            glass.cornerRadius = 16
            glass.contentView = hosting
            next.contentView = glass
            next.hasShadow = false
        } else {
            let material = NSVisualEffectView(frame: frame)
            material.material = .popover
            material.blendingMode = .behindWindow
            material.state = .active
            material.wantsLayer = true
            material.layer?.cornerRadius = 16
            material.layer?.masksToBounds = true
            material.addSubview(hosting)
            next.contentView = material
        }
        self.panel = next
        return next
    }

    private func installMonitors() {
        removeMonitors()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, let panel = self.panel, panel.isVisible else { return }
            if !panel.frame.contains(NSEvent.mouseLocation) {
                self.hide()
            }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible else { return event }
            let count = self.history.entries.count
            switch event.keyCode {
            case 53: // Esc
                self.hide()
                return nil
            case 125: // Down
                if count > 0 { self.selectedIndex = min(count - 1, self.selectedIndex + 1) }
                return nil
            case 126: // Up
                if count > 0 { self.selectedIndex = max(0, self.selectedIndex - 1) }
                return nil
            case 36, 76: // Return / Enter
                if self.history.entries.indices.contains(self.selectedIndex) {
                    self.select(self.history.entries[self.selectedIndex])
                } else {
                    self.hide()
                }
                return nil
            default:
                if let chars = event.charactersIgnoringModifiers, let digit = Int(chars),
                   digit >= 1 && digit <= 9, self.history.entries.indices.contains(digit - 1) {
                    self.select(self.history.entries[digit - 1])
                    return nil
                }
                return event
            }
        }
    }

    private func removeMonitors() {
        if let m = globalClickMonitor { NSEvent.removeMonitor(m); globalClickMonitor = nil }
        if let m = localKeyMonitor { NSEvent.removeMonitor(m); localKeyMonitor = nil }
    }
}

private struct ClipboardHistoryView: View {
    @ObservedObject var controller: ClipboardHistoryController
    @ObservedObject var history: ClipboardHistory

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "doc.on.clipboard")
                    .foregroundStyle(.secondary)
                Text("История буфера")
                    .font(.headline)
                Spacer()
                if history.entries.contains(where: { !$0.pinned }) {
                    Button("Очистить") {
                        history.clearUnpinned()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Button {
                    controller.hide()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            if history.entries.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "clipboard")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text("История буфера пуста")
                        .font(.subheadline.weight(.medium))
                    Text("Скопируйте текст или скриншот на Mac или Windows — они появятся здесь.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    Spacer()
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(Array(history.entries.enumerated()), id: \.element.id) { idx, entry in
                            row(entry: entry, index: idx)
                        }
                    }
                    .padding(8)
                }
            }
        }
        .frame(width: 360, height: 400)
    }

    private func row(entry: ClipboardHistoryEntry, index: Int) -> some View {
        let isSelected = index == controller.selectedIndex
        return HStack(spacing: 10) {
            if index < 9 {
                Text("\(index + 1)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 14)
            } else {
                Spacer().frame(width: 14)
            }

            switch entry.kind {
            case .text:
                Text(entry.previewText)
                    .font(.callout)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            case .image(_, let img):
                HStack(spacing: 8) {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 44, height: 30)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                    Text(entry.previewText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            VStack(alignment: .trailing, spacing: 2) {
                Text(entry.source)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Button {
                    history.togglePin(entry.id)
                } label: {
                    Image(systemName: entry.pinned ? "pin.fill" : "pin")
                        .font(.caption2)
                        .foregroundStyle(entry.pinned ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.04))
        )
        .contentShape(Rectangle())
        .onTapGesture {
            controller.select(entry)
        }
    }
}
