import AssistantDocuments
import AssistantModels
import AssistantSkills
import Foundation

/// The device side of the App's file tool: AssistantDocuments' writers and the
/// export's PDF renderer, writing into the created-files folder
/// (ChatCreatedFileStore). Nothing here saves, shares or sends a file; the
/// person does that from the file's card. With Office files (the Bot app:
/// AppEditionFeatures.officeFiles) it is file_create, markdown into PDF, HTML,
/// CSV, Word, Excel, PowerPoint, ZIP or WAV. Without them (the App Store app) it
/// is Play's create_document (D8): a title and literal sections into PDF, HTML
/// or CSV, the title naming the file (CreateDocumentCommand).
enum ChatFileCreation {
    static func tool(store: ChatCreatedFileStore, officeFiles: Bool = AppEditionFeatures.officeFiles) -> ChatFileTool {
        ChatFileTool(name: officeFiles ? ChatFileTool.fileCreateName : ChatFileTool.createDocumentName,
                     offer: officeFiles ? DocumentCreationPrompts.offer : DocumentCreationPrompts.storeOffer,
                     inStep: officeFiles ? DocumentCreationPrompts.inStep : DocumentCreationPrompts.storeInStep,
                     accepts: { officeFiles ? accepts($0) : acceptsDocument($0) },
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

    /// A reply asking for create_document, likewise.
    static func acceptsDocument(_ text: String) -> Bool {
        CreateDocumentCommand.isCommand(text) && (try? RawCommandEnvelope.fields(in: ChatSkillCommand.unfenced(text))) != nil
    }

    static func make(_ command: String, earlier: [String: URL], language: String,
                     store: ChatCreatedFileStore, officeFiles: Bool) async -> ChatFileToolOutcome {
        guard officeFiles else { return await makeDocument(command, earlier: earlier, language: language, store: store) }
        // Off the main actor: a long PDF takes seconds to draw.
        return await Task.detached(priority: .userInitiated) {
            let parsed: DocumentCreationCommand
            do { parsed = try DocumentCreationCommand.parse(command) }
            catch { return .failed(result: DocumentCreationResult.failed(error)) }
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
                        : "No file was made: the PDF could not be drawn. Try a docx instead."))
            } catch {
                return .failed(result: DocumentCreationResult.failed(error))
            }
        }.value
    }

    /// What the App Store app makes: Play's create_document format enum (DocumentToolDefinition.kt:16).
    static let storeFormats: Set<DocumentCreationFormat> = CreateDocumentCommand.formats

    /// Play's create_document (SandboxTools.createDocument), with the App's card in place of Play's workspace file:
    /// Play's checks and messages, the title as the file's name, a PDF of at most Play's 200 pages.
    static func makeDocument(_ command: String, earlier: [String: URL], language: String,
                             store: ChatCreatedFileStore) async -> ChatFileToolOutcome {
        // file_create is the Bot app's; the App Store app offers no such tool.
        guard !DocumentCreationCommand.isCommand(command) else {
            return .failed(result: DocumentCreationResult.refused("unsupported_tool",
                "No file was made: this app has no file_create. Make PDF, HTML or CSV files with create_document."))
        }
        return await Task.detached(priority: .userInitiated) {
            let parsed: CreateDocumentCommand
            do { parsed = try CreateDocumentCommand.parse(command) }
            catch { return .failed(result: CreateDocument.failed(error)) }
            // A name the conversation already has gets a number, as Play's createNumbered: "name (2).ext".
            let name = DocumentFileName.unique(parsed.fileName, taken: Set(earlier.keys.map { $0.lowercased() }))
            do {
                let data = try CreateDocument.make(parsed, language: language, pdf: {
                    try DocumentPDFRenderer.render($0, pageLimit: CreateDocumentLimits.maximumPDFPages, marks: .plain)
                })
                let file = try store.save(data, name: name, format: parsed.format.rawValue)
                return .created(file, result: DocumentCreationResult.created(fileName: name, format: parsed.format, bytes: data.count))
            } catch ChatCreatedFileError.storageFull {
                return .failed(result: DocumentCreationResult.refused("storage_full",
                    "No file was made: the app's space for files waiting to be saved or shared is full. Ask the user to save, share or remove earlier files first."))
            } catch let error as DocumentPDFError {
                switch error {
                case .pageLimitExceeded:
                    return .failed(result: CreateDocument.failed(CreateDocumentError.argument(field: "document",
                        message: "PDF exceeds \(CreateDocumentLimits.maximumPDFPages) pages; split the document")))
                case .outputTooLarge:
                    return .failed(result: CreateDocument.failed(CreateDocumentError.fileTooLarge(
                        "Document exceeds \(DocumentPDFRenderer.maximumOutputBytes / 1_048_576) MB")))
                case .unrenderableText:
                    return .failed(result: DocumentCreationResult.failed("pdf_failed",
                        "No file was made: the PDF could not be drawn. Make it simpler or shorter and try again."))
                }
            } catch {
                return .failed(result: CreateDocument.failed(error))
            }
        }.value
    }
}
