import AppKit
import SwiftUI

/// Monospaced CLI output, following the newest line. Used for live jobs and for the
/// log tail saved with failed history entries.
struct LogPanel: View {
    let lines: [DownloadJob.LogLine]
    var placeholder = "No output yet."

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            ScrollViewReader { proxy in
                // Vertical only, with wrapped lines: horizontal scrolling would hide the short
                // status lines whenever a long command line is scrolled into view.
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if !lines.isEmpty {
                            ForEach(lines) { line in
                                Text(line.text)
                                    .foregroundStyle(line.isError ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .id(line.id)
                            }
                        } else {
                            Text(placeholder).foregroundStyle(.secondary)
                        }
                    }
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                .onChange(of: lines.last, initial: true) {
                    if let last = lines.last { proxy.scrollTo(last.id, anchor: .bottomLeading) }
                }
            }
            Button("Copy Log") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(lines.map(\.text).joined(separator: "\n"), forType: .string)
            }
            .controlSize(.small)
            .disabled(lines.isEmpty)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("log.panel")
    }
}
