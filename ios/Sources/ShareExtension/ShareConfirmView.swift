import SwiftUI

// Stage A share-in skeleton (12/27): simulator preview only (project-share-preview.yml).
// System-native look (owner 12/25, iOS question 1: system layers follow iOS). Strings: ShareExtension *.lproj.

@MainActor
final class ShareConfirmModel: ObservableObject {
    enum State {
        case loading
        case ready(PreparedShare)
        case failed
    }

    @Published var state: State = .loading
}

struct ShareConfirmView: View {
    @ObservedObject var model: ShareConfirmModel
    let onDone: () -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(Text("share.title"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("share.cancel", action: onCancel)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("share.done", action: onDone)
                            .disabled(isLoading)
                    }
                }
        }
    }

    private var isLoading: Bool {
        if case .loading = model.state { return true }
        return false
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .loading:
            ProgressView()
        case .failed:
            Text("share.failed")
                .padding()
        case .ready(let prepared):
            List {
                Section {
                    if prepared.manifest.isEmpty {
                        Text("share.empty")
                    } else {
                        Text("share.received \(prepared.manifest.acceptedCount)")
                        Text("share.hint")
                            .foregroundStyle(.secondary)
                    }
                }
                if !prepared.manifest.rejected.isEmpty {
                    Section {
                        ForEach(Array(prepared.manifest.rejected.enumerated()), id: \.offset) { _, rejection in
                            VStack(alignment: .leading, spacing: 2) {
                                if !rejection.name.isEmpty {
                                    Text(verbatim: rejection.name)
                                }
                                Text(LocalizedStringKey("share.reason." + rejection.reason.rawValue))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } header: {
                        Text("share.rejected")
                    }
                }
            }
        }
    }
}
