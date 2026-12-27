import SwiftUI
import UIKit

// Stage A share-in skeleton (12/27): simulator preview only (project-share-preview.yml). The App Store app does not
// embed this extension until Play has share-in (owner 12/25, iOS question 4). The extension cannot open the app; the
// app reads the inbox when it comes to the foreground (not written yet).

/// The extension's principal class (Configuration/ShareExtension/Info.plist NSExtensionPrincipalClass).
final class ShareViewController: UIViewController {
    private let model = ShareConfirmModel()
    private var inbox: ShareInbox?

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

    private func prepare() {
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        Task { @MainActor in
            do {
                let inbox = try ShareInbox.shared()
                inbox.removeExpired()
                self.inbox = inbox
                let prepared = try await ShareItemLoader(inbox: inbox).prepare(items)
                model.state = .ready(prepared)
            } catch {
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

    /// Cancel: nothing is kept.
    private func cancel() {
        if case .ready(let prepared) = model.state, let inbox {
            inbox.discardIncoming(folder: prepared.folder)
        }
        extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
    }
}
