import AppKit
import UniformTypeIdentifiers
import VeltoCore

/// Save panel for the Alerts page's Export…: a CSV/JSON popup under the file browser, and the file name's
/// extension follows the popup.
@MainActor
enum ExportPanel {
    /// `prefix` names the file, e.g. "velto-history" becomes velto-history-2026-11-30.csv.
    static func save(prefix: String, content: (Export.Format) -> String) {
        let panel = NSSavePanel()
        let chooser = FormatChooser(panel: panel)
        let stamp = Date().formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        panel.nameFieldStringValue = "\(prefix)-\(stamp).csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.accessoryView = chooser.view
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(content(chooser.format).utf8).write(to: url, options: .atomic)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    @MainActor private final class FormatChooser: NSObject {
        let panel: NSSavePanel
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        private(set) var format = Export.Format.csv
        lazy var view: NSView = {
            popup.addItems(withTitles: ["CSV", "JSON"])
            popup.target = self
            popup.action = #selector(changed)
            let label = NSTextField(labelWithString: "Format:")
            let stack = NSStackView(views: [label, popup])
            stack.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
            return stack
        }()

        init(panel: NSSavePanel) { self.panel = panel }

        @objc private func changed() {
            format = popup.indexOfSelectedItem == 1 ? .json : .csv
            panel.allowedContentTypes = [format == .json ? .json : .commaSeparatedText]
            let base = (panel.nameFieldStringValue as NSString).deletingPathExtension
            panel.nameFieldStringValue = base + "." + format.fileExtension
        }
    }
}
