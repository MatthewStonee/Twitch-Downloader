import AppKit
import SwiftUI

/// Monospaced CLI output for one job, following the newest line.
struct LogPanel: View {
    let job: DownloadJob?

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            ScrollViewReader { proxy in
                // Vertical only, with wrapped lines: horizontal scrolling would hide the short
                // status lines whenever a long command line is scrolled into view.
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if let job {
                            ForEach(job.log) { line in
                                Text(line.text)
                                    .foregroundStyle(line.isError ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .id(line.id)
                            }
                        } else {
                            Text("No output yet.").foregroundStyle(.secondary)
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
                .onChange(of: job?.log.last) {
                    if let last = job?.log.last { proxy.scrollTo(last.id, anchor: .bottomLeading) }
                }
            }
            Button("Copy Log") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(job?.logText ?? "", forType: .string)
            }
            .controlSize(.small)
            .disabled(job?.log.isEmpty ?? true)
        }
        .accessibilityIdentifier("log.panel")
    }
}
