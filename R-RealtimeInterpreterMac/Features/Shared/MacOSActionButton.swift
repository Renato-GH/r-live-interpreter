import SwiftUI
import AppKit

// MARK: - macOS Action Button
/// AppKit `NSButton` 桥接：会话页高频控制绕开 SwiftUI `_ButtonGesture` 崩溃路径；翻译官、影子跟读共用
struct MacOSActionButton: NSViewRepresentable {
    let title: String
    let systemImageName: String?
    let fontSize: CGFloat
    let foregroundColor: NSColor
    var isEnabled: Bool = true
    let action: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(action: action)
    }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: title, target: context.coordinator, action: #selector(Coordinator.performAction(_:)))
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.setButtonType(.momentaryPushIn)
        button.imagePosition = .imageLeading
        button.alignment = .center
        button.focusRingType = .none
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        update(button)
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.action = action
        update(button)
    }

    private func update(_ button: NSButton) {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .left
        paragraphStyle.lineSpacing = 1

        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let textColor = isEnabled ? foregroundColor : .secondaryLabelColor
        button.font = font
        button.isEnabled = isEnabled
        button.attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: font,
                .foregroundColor: textColor,
                .paragraphStyle: paragraphStyle
            ]
        )

        if let systemImageName {
            let image = NSImage(systemSymbolName: systemImageName, accessibilityDescription: title)
            image?.isTemplate = true
            button.image = image
            button.contentTintColor = textColor
        } else {
            button.image = nil
        }
    }

    final class Coordinator: NSObject {
        var action: () -> Void

        init(action: @escaping () -> Void) {
            self.action = action
        }

        @objc func performAction(_ sender: NSButton) {
            action()
        }
    }
}
