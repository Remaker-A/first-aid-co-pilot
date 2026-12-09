#if os(iOS)
import FirstAidDomain
import FirstAidReport
import SwiftUI
import UniformTypeIdentifiers

/// The handover report, in both of the forms it is generated in.
///
/// Two tabs because they have two different readers. The narrative is what gets
/// read aloud to the arriving paramedic; the structured object is what a reviewer
/// or a downstream system wants, and it is also the only way to see fields the
/// narrative deliberately omits. Sharing always exports the tab on screen, so the
/// rescuer never has to guess which one they just sent.
///
/// Note there is no 「保存到本地」 button, unlike Android. Over there it is wired
/// to the same closure as 「关闭」, so it dismisses the sheet and discards the
/// record while telling the rescuer it saved one. `ShareLink` actually shares.
struct HandoverReportSheet: View {
    let report: HandoverReportGenerator.HandoverReport
    let gemmaNarrative: String?

    @State private var tab = Tab.narrative
    @State private var exporting = false
    @Environment(\.dismiss) private var dismiss

    private enum Tab: String, CaseIterable {
        case narrative = "交接口述"
        case structured = "结构化"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding([.horizontal, .top])

                ScrollView {
                    Text(shownText)
                        .font(tab == .narrative ? .body : .caption.monospaced())
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding()
                }
            }
            .navigationTitle("交接报告")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    ShareLink(item: shownText) { Image(systemName: "square.and.arrow.up") }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        exporting = true
                    } label: {
                        Image(systemName: "square.and.arrow.down")
                    }
                    .accessibilityLabel("导出报告文件")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            // Saves the tab on screen, so what lands on disk is what was being
            // read. Unlike Android's 「保存到本地」, which shares its closure with
            // 「关闭」 and therefore discards the record while claiming to keep it.
            .fileExporter(
                isPresented: $exporting,
                document: TextFileDocument(text: shownText, isJSON: tab == .structured),
                contentType: tab == .structured ? .json : .plainText,
                defaultFilename: defaultFilename
            ) { _ in }
        }
    }

    /// Timestamped so two sessions never overwrite each other in Files.
    private var defaultFilename: String {
        let stamp = ISO8601DateFormatter.filenameSafe.string(from: Date())
        return tab == .structured ? "handover-\(stamp)" : "handover-口述-\(stamp)"
    }

    private var shownText: String {
        switch tab {
        case .narrative:
            guard let gemmaNarrative, !gemmaNarrative.isEmpty else {
                return "确定性交接报告\n\n\(report.text)\n\nGemma 口头交接\n\n本地生成与安全校验中…"
            }
            return "确定性交接报告\n\n\(report.text)\n\nGemma 口头交接\n\n\(gemmaNarrative)"
        case .structured: return structuredText
        }
    }

    /// `.sortedKeys` because `JSONValue.object` is a dictionary -- the wire order
    /// is already gone by the time it gets here, and sorting at least makes two
    /// reports of the same session diff cleanly.
    private var structuredText: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard
            let data = try? encoder.encode(JSONValue.encodingOrEmpty(report.json)),
            let text = String(data: data, encoding: .utf8)
        else { return "（结构化报告无法序列化）" }
        return text
    }
}

/// Carries either report form out to Files.
///
/// Export-only: `init(configuration:)` is unreachable in practice because
/// nothing in this app opens a handover report back up, but `FileDocument`
/// requires it.
private struct TextFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText, .json] }

    let text: String
    let isJSON: Bool

    init(text: String, isJSON: Bool) {
        self.text = text
        self.isJSON = isJSON
    }

    init(configuration: ReadConfiguration) throws {
        let data = configuration.file.regularFileContents ?? Data()
        text = String(data: data, encoding: .utf8) ?? ""
        isJSON = false
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

extension ISO8601DateFormatter {
    /// Colons are legal in a filename on iOS and shown as slashes in Files, which
    /// makes a timestamped export look like a folder path.
    static let filenameSafe: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withYear, .withMonth, .withDay, .withTime]
        formatter.timeZone = .current
        return formatter
    }()
}
#endif
