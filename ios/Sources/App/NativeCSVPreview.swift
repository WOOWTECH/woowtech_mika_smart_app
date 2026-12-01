import Foundation

/// Validate the complete bounded input while retaining only a bounded table.
/// Values are literal text; formulas are never evaluated.
struct NativeCSVPreviewTable: Sendable {
    static let maximumBytes = 64 * 1024
    static let maximumRows = 50
    static let maximumColumns = 32
    static let maximumCellBytes = 8 * 1024
    let rows: [[String]]
    let truncated: Bool

    private enum FieldState { case start, unquoted, quoted, closedQuote }

    static func parse(_ data: Data, isCancelled: () -> Bool = { Task<Never, Never>.isCancelled }) -> NativeCSVPreviewTable? {
        guard data.count <= 8 * 1024 * 1024, !data.contains(0), String(data: data, encoding: .utf8) != nil else { return nil }
        let bytes = [UInt8](data)
        var index = bytes.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0
        var nextCancellationCheck = index
        var state = FieldState.start, rows: [[String]] = [], row: [String] = []
        var column = 0, retained = 0, field = Data(), truncated = false, rowOpen = false

        func append(_ byte: UInt8) {
            if rows.count < maximumRows, column < maximumColumns,
               field.count < maximumCellBytes, retained < maximumBytes {
                field.append(byte); retained += 1
            } else { truncated = true }
        }
        func finishField() {
            if rows.count < maximumRows, column < maximumColumns {
                // A retained prefix may end inside a UTF-8 scalar.
                while !field.isEmpty && String(data: field, encoding: .utf8) == nil { field.removeLast() }
                row.append(String(decoding: field, as: UTF8.self))
            } else { truncated = true }
            field.removeAll(keepingCapacity: true)
            column += 1
        }
        func finishRow() {
            finishField()
            if rows.count < maximumRows { rows.append(row) } else { truncated = true }
            row.removeAll(keepingCapacity: true)
            column = 0; state = .start; rowOpen = false
        }

        while index < bytes.count {
            if index >= nextCancellationCheck {
                if isCancelled() { return nil }
                nextCancellationCheck = index + 4096
            }
            let byte = bytes[index]
            switch state {
            case .quoted:
                if byte == 0x22 { state = .closedQuote } else { append(byte) }
            case .closedQuote:
                if byte == 0x22 { append(byte); state = .quoted }
                else if byte == 0x2c { finishField(); state = .start; rowOpen = true }
                else if byte == 0x0d || byte == 0x0a {
                    finishRow()
                    if byte == 0x0d, index + 1 < bytes.count, bytes[index + 1] == 0x0a { index += 1 }
                } else { return nil }
            case .start, .unquoted:
                if byte == 0x22 {
                    guard state == .start else { return nil }
                    state = .quoted; rowOpen = true
                } else if byte == 0x2c {
                    finishField(); state = .start; rowOpen = true
                } else if byte == 0x0d || byte == 0x0a {
                    finishRow()
                    if byte == 0x0d, index + 1 < bytes.count, bytes[index + 1] == 0x0a { index += 1 }
                } else { append(byte); state = .unquoted; rowOpen = true }
            }
            index += 1
        }
        guard state != .quoted else { return nil }
        if rowOpen || column > 0 || state != .start { finishRow() }
        return NativeCSVPreviewTable(rows: rows, truncated: truncated)
    }
}

#if WOOWTECHBOT && os(iOS)
import AssistantPersistence
import SwiftUI
import UIKit
import Darwin

/// Reads only a user-selected local file, without uploading it or retaining its URL.
enum NativeCSVLocalReader {
    static func read(_ url: URL) async throws -> NativeAttachmentPayload {
        let coordinator = NSFileCoordinator()
        let task = Task.detached(priority: .userInitiated) { () throws -> NativeAttachmentPayload in
            let granted = url.startAccessingSecurityScopedResource()
            defer { if granted { url.stopAccessingSecurityScopedResource() } }
            try Task.checkCancellation()
            var coordinationError: NSError?
            var result: Result<Data, Error>?
            coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { resolved in
                result = Result {
                    let fd = open(resolved.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                    guard fd >= 0 else { throw BotNativeAttachmentError.unavailable }
                    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                    defer { try? handle.close() }
                    var metadata = stat()
                    guard fstat(fd, &metadata) == 0, (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG)
                    else { throw BotNativeAttachmentError.unavailable }
                    let limit = 8 * 1024 * 1024
                    guard metadata.st_size <= Int64(limit) else { throw BotNativeAttachmentError.tooLarge }
                    var data = Data()
                    while true {
                        try Task.checkCancellation()
                        let chunk = try handle.read(upToCount: min(64 * 1024, limit + 1 - data.count)) ?? Data()
                        if chunk.isEmpty { break }
                        data.append(chunk)
                        guard data.count <= limit else { throw BotNativeAttachmentError.tooLarge }
                    }
                    try Task.checkCancellation()
                    return data
                }
            }
            try Task.checkCancellation()
            if coordinationError != nil { throw BotNativeAttachmentError.unavailable }
            guard let result else { throw BotNativeAttachmentError.unavailable }
            let data = try result.get()
            try Task.checkCancellation()
            return NativeAttachmentPayload(data: data, typeIdentifier: "public.comma-separated-values-text",
                                           suggestedName: url.lastPathComponent)
        }
        return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: {
            task.cancel(); coordinator.cancel()
        })
    }
}

struct NativeCSVPreviewView: View {
    let item: NativeCSVPreviewData
    let localizer: AppLocalizer
    @Environment(\.dismiss) private var dismiss
    @State private var sharing = false
    private func t(_ zh: String, _ en: String) -> String { localizer.language == .english ? en : zh }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 8) {
                Text(t("首列為欄位名稱；內容以文字顯示，不計算公式。分享使用完整原檔。",
                       "The first row is the header. Values are text; formulas are not evaluated. Sharing uses the complete original."))
                    .font(.caption).padding(.horizontal)
                if item.table.truncated {
                    Text(t("預覽已截短；分享保留完整內容。", "Preview is limited; sharing retains the complete file."))
                        .font(.caption).padding(.horizontal).accessibilityIdentifier("bot.native.csv.truncated")
                }
                if item.table.rows.isEmpty {
                    Text(t("CSV 沒有內容。", "The CSV is empty.")).padding()
                } else {
                    ScrollView([.horizontal, .vertical]) {
                        VStack(alignment: .leading, spacing: 1) {
                            ForEach(item.table.rows.indices, id: \.self) { row in
                                HStack(alignment: .top, spacing: 1) {
                                    ForEach(item.table.rows[row].indices, id: \.self) { column in
                                        Text(verbatim: item.table.rows[row][column].isEmpty ? " " : item.table.rows[row][column])
                                            .font(row == 0 ? .body.bold() : .body)
                                            .textSelection(.enabled)
                                            .frame(width: 150, alignment: .leading).padding(8)
                                            .background(Color.secondary.opacity(row == 0 ? 0.16 : 0.07))
                                            .accessibilityIdentifier("bot.native.csv.cell.\(row).\(column)")
                                    }
                                }
                            }
                        }.padding(.horizontal)
                    }.accessibilityIdentifier("bot.native.csv.table")
                }
            }
            .navigationTitle(t("CSV 表格預覽", "CSV table preview"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(t("關閉", "Close")) { dismiss() }.accessibilityIdentifier("bot.native.csv.close")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(t("分享原檔", "Share original")) { sharing = true }
                        .accessibilityIdentifier("bot.native.csv.share")
                }
            }
        }
        .sheet(isPresented: $sharing) { NativeAttachmentActivity(payload: item.payload) }
    }
}
#endif
