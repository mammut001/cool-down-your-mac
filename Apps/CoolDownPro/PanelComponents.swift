import SwiftUI
import AppKit
import CoolDownKit

/// Opaque, static colors: readable over any desktop, and nothing to recomposite
/// on every sensor update.
struct PanelCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(CoolDownTheme.cardBackground, in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12).strokeBorder(CoolDownTheme.cardBorder, lineWidth: 1)
            }
    }
}

/// A card with a small heading.
struct PanelSection<Content: View>: View {
    private let title: String
    private let icon: String
    private let content: Content

    init(_ title: String, icon: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.content = content()
    }

    var body: some View {
        PanelCard {
            VStack(alignment: .leading, spacing: 8) {
                Label(title, systemImage: icon)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(CoolDownTheme.secondaryText)
                content
            }
        }
    }
}

struct PanelFootnote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.body)
            .foregroundStyle(CoolDownTheme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Reports whether the hosting window is actually on screen. The menu bar panel
/// stays mounted after it closes, so `onDisappear` is not enough.
struct WindowVisibilityReader: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ view: Probe, context: Context) {
        view.onChange = onChange
        view.report()
    }

    final class Probe: NSView {
        var onChange: ((Bool) -> Void)?
        private var observer: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = window.map { window in
                NotificationCenter.default.addObserver(
                    forName: NSWindow.didChangeOcclusionStateNotification,
                    object: window,
                    queue: .main
                ) { [weak self] _ in self?.report() }
            }
            report()
        }

        /// Deferred because SwiftUI state cannot change during a view update.
        func report() {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.onChange?(self.window?.occlusionState.contains(.visible) ?? false)
            }
        }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
    }
}
