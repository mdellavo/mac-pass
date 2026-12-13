import AppKit
import PassCore
import PDFKit
import SwiftUI

/// A binary entry (an image, PDF or other file stored with pass). The preview is drawn from
/// memory and stays hidden until revealed, like any other secret: a scan of recovery codes is
/// as sensitive as a password. Nothing is written to disk.
struct BinaryEntryView: View {
    @Environment(AppModel.self) private var model
    let content: BinaryContent

    var body: some View {
        let revealed = model.isRevealed(RevealKey.attachment)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.title2).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(content.format.description).fontWeight(.semibold)
                    Text(details).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { model.toggleReveal(RevealKey.attachment) } label: {
                    Label(revealed ? "Hide Preview" : "Show Preview", systemImage: revealed ? "eye.slash" : "eye")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
            Divider()
            Group {
                if revealed {
                    preview
                } else {
                    ContentUnavailableView("Preview Hidden", systemImage: "eye.slash",
                                           description: Text("Show the preview to see this \(content.format.description.lowercased()). It hides again like other secrets."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var preview: some View {
        switch content.format {
        case .image:
            if let image = NSImage(data: content.data) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .padding(16)
                    .accessibilityLabel("Image preview")
            } else {
                unavailable("This image couldn’t be read.")
            }
        case .pdf:
            if let document = PDFDocument(data: content.data) {
                PDFPreview(document: document)
            } else {
                unavailable("This PDF couldn’t be read.")
            }
        case .archive, .unknown:
            ScrollView {
                Text(HexDump.lines(content.data.prefix(512)))
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(16)
                if content.data.count > 512 {
                    Text("First 512 of \(content.data.count.formatted()) bytes")
                        .font(.caption).foregroundStyle(.secondary).padding(.bottom, 12)
                }
            }
        }
    }

    private func unavailable(_ message: String) -> some View {
        ContentUnavailableView("No Preview", systemImage: "questionmark.square.dashed", description: Text(message))
    }

    private var icon: String {
        switch content.format {
        case .image: "photo"
        case .pdf: "doc.richtext"
        case .archive: "doc.zipper"
        case .unknown: "doc"
        }
    }

    private var details: String {
        var parts = [content.data.count.formatted(.byteCount(style: .file))]
        if case .image = content.format, let rep = NSBitmapImageRep(data: content.data) {
            parts.append("\(rep.pixelsWide) × \(rep.pixelsHigh) pixels")
        }
        if case .pdf = content.format, let document = PDFDocument(data: content.data) {
            parts.append("\(document.pageCount) page\(document.pageCount == 1 ? "" : "s")")
        }
        return parts.joined(separator: " · ")
    }
}

private struct PDFPreview: NSViewRepresentable {
    let document: PDFDocument

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.document = document
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        if view.document !== document { view.document = document }
    }
}

/// `00000000  89 50 4e 47 0d 0a 1a 0a  00 00 00 0d 49 48 44 52  |.PNG........IHDR|`
enum HexDump {
    static func lines(_ data: Data) -> String {
        let bytes = [UInt8](data)
        return stride(from: 0, to: bytes.count, by: 16).map { offset in
            let row = bytes[offset..<min(offset + 16, bytes.count)]
            let hex = row.enumerated().map { i, b in (i == 8 ? " " : "") + String(format: "%02x", b) }
                .joined(separator: " ")
            let ascii = String(row.map { (0x20..<0x7F).contains($0) ? Character(UnicodeScalar($0)) : "." })
            return String(format: "%08x  ", offset) + hex.padding(toLength: 49, withPad: " ", startingAt: 0) + " |\(ascii)|"
        }.joined(separator: "\n")
    }
}
