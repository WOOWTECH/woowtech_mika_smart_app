import SwiftUI
import UIKit

// Stage A share-in skeleton (12/27): simulator preview only (project-share-preview.yml). The App Store app does not
// embed this extension until Play has share-in (owner 12/25, iOS question 4). The extension cannot open the app; the
// app reads the inbox when it comes to the foreground (not written yet).

/// The extension's principal class (Configuration/ShareExtension/Info.plist NSExtensionPrincipalClass).
final class ShareViewController: UIViewController {
    private let model = ShareConfirmModel()
    private var inbox: ShareInbox?
    /// This share's `incoming/<id>/` folder, kept as soon as it exists so Cancel can drop it even while still loading.
    private var incomingFolder: URL?
    private var loadTask: Task<Void, Never>?
    private var isCancelled = false

    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: ShareConfirmView(
            model: model,
            onDone: { [weak self] in self?.finish() },
            onCancel: { [weak self] in self?.cancel() }
        ))
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        host.didMove(toParent: self)
        prepare()
    }

    /// Runs on the main actor, like `cancel()`, so `isCancelled` is checked after every suspension point.
    private func prepare() {
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        loadTask = Task { @MainActor in
            var folder: URL?
            do {
                let inbox = try ShareInbox.shared()
                inbox.removeExpired()
                self.inbox = inbox
                guard !isCancelled else { return }
                let id = UUID().uuidString
                let newFolder = try inbox.beginItem(id: id)
                folder = newFolder
                incomingFolder = newFolder
                let prepared = try await ShareItemLoader(inbox: inbox).prepare(items, id: id, folder: newFolder)
                guard !isCancelled else {
                    // Cancel came while copying: drop whatever the loader wrote after cancel() removed the folder.
                    inbox.discardIncoming(folder: newFolder)
                    return
                }
                model.state = .ready(prepared)
            } catch {
                // Nothing half-written is left for removeExpired; a cancelled load ends here too (CancellationError).
                if let folder, let inbox = self.inbox {
                    inbox.discardIncoming(folder: folder)
                }
                guard !isCancelled else { return }
                model.state = .failed
            }
        }
    }

    /// Done: make the share visible to the app, or drop it when nothing could be kept.
    private func finish() {
        if case .ready(let prepared) = model.state, let inbox {
            if prepared.manifest.isEmpty {
                inbox.discardIncoming(folder: prepared.folder)
            } else {
                do {
                    try inbox.commit(prepared.manifest, folder: prepared.folder)
                } catch {
                    inbox.discardIncoming(folder: prepared.folder)
                    model.state = .failed
                    return
                }
            }
        }
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }

    /// Cancel: nothing is kept, also while the items are still loading. The loader stops before its next item; a copy
    /// already in progress fails because its folder is gone, and the load task removes anything left over.
    private func cancel() {
        isCancelled = true
        loadTask?.cancel()
        if let inbox, let incomingFolder {
            inbox.discardIncoming(folder: incomingFolder)
        }
        extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
    }
}
