import AssistantDocuments
import AssistantModels
import AssistantSkills
import Foundation

/// The device side of file_create: AssistantDocuments' writers and the
/// export's PDF renderer, writing into the created-files folder
/// (ChatCreatedFileStore). Nothing here saves, shares or sends a file; the
/// person does that from the file's card. Without Office files (the App
/// Store app, like Play's create_document: AppEditionFeatures.officeFiles) it
/// makes PDF, HTML and CSV only.
enum ChatFileCreation {
    static func tool(store: ChatCreatedFileStore, officeFiles: Bool = AppEditionFeatures.officeFiles) -> ChatFileTool {
        ChatFileTool(offer: officeFiles ? DocumentCreationPrompts.offer : DocumentCreationPrompts.storeOffer,
                     inStep: officeFiles ? DocumentCreationPrompts.inStep : DocumentCreationPrompts.storeInStep,
                     accepts: { accepts($0) },
                     limitResult: DocumentCreationResult.refused("file_limit",
                        "No file was made: one request makes at most \(ChatCreatedFileLimits.maximumPerRequest) files. Tell the user which files are ready."),
                     make: { command, earlier, language in
                         await make(command, earlier: earlier, language: language, store: store, officeFiles: officeFiles)
                     })
    }

    /// A reply asking for file_create, with each top-level key once, as the
    /// chat's other commands. Its arguments are checked when it runs.
    static func accepts(_ text: String) -> Bool {
        DocumentCreationCommand.isCommand(text) && (try? RawCommandEnvelope.fields(in: ChatSkillCommand.unfenced(text))) != nil
    }

    static func make(_ command: String, earlier: [String: URL], language: String,
                     store: ChatCreatedFileStore, officeFiles: Bool) async -> ChatFileToolOutcome {
        // Off the main actor: a long PDF takes seconds to draw.
        await Task.detached(priority: .userInitiated) {
            let parsed: DocumentCreationCommand
            do { parsed = try DocumentCreationCommand.parse(command) }
            catch { return .failed(result: officeFiles ? DocumentCreationResult.failed(error) : storeResult(error)) }
            // A model that asks for another format anyway gets no file, whatever the offer said.
            guard officeFiles || storeFormats.contains(parsed.format) else {
                return .failed(result: DocumentCreationResult.refused("unsupported_format",
                    "No file was made: this app makes PDF, HTML and CSV files only. Tell the user and offer one of these instead."))
            }
            // A name the conversation already has gets a number, so the cards and a ZIP tell them apart.
            let name = DocumentFileName.unique(parsed.fileName, taken: Set(earlier.keys.map { $0.lowercased() }))
            do {
                let data = try DocumentCreation.make(parsed, language: language,
                    pdf: { try DocumentPDFRenderer.render($0, marks: .boldItalicCode) },
                    file: { earlier[$0].flatMap { try? Data(contentsOf: $0) } })
                let file = try store.save(data, name: name, format: parsed.format.rawValue)
                return .created(file, result: DocumentCreationResult.created(fileName: name, format: parsed.format, bytes: data.count))
            } catch ChatCreatedFileError.storageFull {
                return .failed(result: DocumentCreationResult.refused("storage_full",
                    "No file was made: the app's space for files waiting to be saved or shared is full. Ask the user to save, share or remove earlier files first."))
            } catch let error as DocumentPDFError {
                return .failed(result: DocumentCreationResult.failed(error == .pageLimitExceeded ? "too_large" : "pdf_failed",
                    error == .pageLimitExceeded ? "No file was made: a PDF has at most \(DocumentPDFRenderer.maximumPages) pages. Make it shorter or split it."
                        : officeFiles ? "No file was made: the PDF could not be drawn. Try a docx instead."
                            : "No file was made: the PDF could not be drawn. Make it simpler or shorter and try again."))
            } catch {
                return .failed(result: DocumentCreationResult.failed(error))
            }
        }.value
    }

    /// What the App Store app makes, as Play's create_document (DocumentToolDefinition.kt:16).
    static let storeFormats: Set<DocumentCreationFormat> = [.pdf, .html, .csv]

    /// A parse failure explained without the formats this app does not make.
    private static func storeResult(_ error: Error) -> String {
        switch error as? DocumentCreationError {
        case .invalidFormat?:
            return DocumentCreationResult.failed("invalid_format", "No file was made: format must be pdf, html or csv.")
        case .commandTooLarge?:
            return DocumentCreationResult.failed("command_too_large",
                "No file was made: the command is longer than \(DocumentCreationLimits.maximumCommandBytes / 1_024) KB. Make the file shorter.")
        default:
            return DocumentCreationResult.failed(error)
        }
    }
}
