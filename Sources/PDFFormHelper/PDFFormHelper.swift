///
/// `PDFFormHelper.swift`
///
/// A singleton-based PDFKit utility for managing editable AcroField PDF templates.
///
/// **Capabilities:**
/// - Load and preview PDF documents from bundle, URL, or raw `Data`.
/// - Add, remove, and update AcroField form fields (text, checkbox, radio, choice, signature).
/// - Save editable drafts (preserving all form fields) and reopen them for further editing.
/// - Export a final, flattened PDF (fields baked into the page content, no longer editable).
///
/// **Design:**
/// - Singleton access via `PDFFormHelper.shared` and protocol abstraction via `PDFFormHelperProtocol`.
/// - Thread-safe operations isolated to `@MainActor` for seamless UIKit and PDFKit compatibility.
/// - Main-thread delegate callbacks (`PDFFormHelperDelegate`).
/// - Coordinate-safe signature stamping with `ImageStampAnnotation`.
///
/// © 2026
///

import Foundation
import UIKit
import PDFKit

// MARK: - Enums

/// Enumerates the types of AcroForm fields the helper can create.
public enum PDFFormFieldType: Equatable {
    case text(isMultiline: Bool = false)
    case checkbox
    case radioButton(stateValue: String = "Yes")
    case choice(options: [String])
    case signature

    /// Convenience accessor for standard single-line text fields.
    public static var text: PDFFormFieldType {
        .text(isMultiline: false)
    }

    /// Convenience accessor for standard radio button fields with default state value "Yes".
    public static var radioButton: PDFFormFieldType {
        .radioButton(stateValue: "Yes")
    }
}

/// Errors specific to PDF form operations.
public enum PDFFormHelperError: LocalizedError {
    case documentNotLoaded
    case pageOutOfRange(index: Int, totalPages: Int)
    case fieldNotFound(name: String)
    case duplicateFieldName(name: String)
    case draftSaveFailed(underlyingError: Error?)
    case flattenedSaveFailed(underlyingError: Error?)
    case invalidFileURL
    case signatureStampFailed
    case noDraftAvailable
    case documentLocked
    case notASignatureField(name: String)
    case invalidFieldValue(name: String, value: String)
    case ambiguousFieldName(name: String)
    case downloadFailed(underlyingError: Error?)
    case downloadSuperseded
    case draftDeleteFailed(underlyingError: Error?)
    case stateValueCountMismatch(name: String, buttonCount: Int)
    case changesNotAllowed

    public var errorDescription: String? {
        switch self {
        case .documentNotLoaded:
            return "No PDF document is currently loaded."
        case .pageOutOfRange(let index, let total):
            return "Page index \(index) is out of range. Document has \(total) page(s)."
        case .fieldNotFound(let name):
            return "No form field found with name: \"\(name)\"."
        case .duplicateFieldName(let name):
            return "A field with name \"\(name)\" already exists."
        case .draftSaveFailed(let error):
            return "Failed to save draft: \(error?.localizedDescription ?? "Unknown error")."
        case .flattenedSaveFailed(let error):
            return "Failed to save flattened PDF: \(error?.localizedDescription ?? "Unknown error")."
        case .invalidFileURL:
            return "The provided file URL is invalid or inaccessible."
        case .signatureStampFailed:
            return "Failed to stamp signature image onto the annotation."
        case .noDraftAvailable:
            return "No draft has been saved in this session to reopen."
        case .documentLocked:
            return "The PDF is password-protected and the password is missing or wrong."
        case .notASignatureField(let name):
            return "The field \"\(name)\" is not a signature field."
        case .invalidFieldValue(let name, let value):
            return "\"\(value)\" is not a valid value for the field \"\(name)\"."
        case .ambiguousFieldName(let name):
            return "Several fields are named \"\(name)\". Pass the state value of a radio button, or the occurrence of any other field, to pick one."
        case .downloadFailed(let error):
            return "Failed to download PDF: \(error?.localizedDescription ?? "Unknown error")."
        case .downloadSuperseded:
            return "The download was ignored because another document was opened, requested or closed in the meantime."
        case .draftDeleteFailed(let error):
            return "Failed to delete draft: \(error?.localizedDescription ?? "Unknown error")."
        case .stateValueCountMismatch(let name, let count):
            return "The radio group \"\(name)\" has \(count) button(s), so it needs exactly as many state values."
        case .changesNotAllowed:
            return "The PDF's permissions do not allow adding, signing or removing fields."
        }
    }
}

// MARK: - Delegate Protocol

/// Delegate protocol for receiving lifecycle callbacks from `PDFFormHelper`.
/// All delegate callbacks are dispatched on the main thread.
@MainActor
public protocol PDFFormHelperDelegate: AnyObject {
    func pdfFormHelper(_ helper: PDFFormHelper, didLoadDocument document: PDFDocument)
    func pdfFormHelper(_ helper: PDFFormHelper, didSaveDraftTo url: URL)
    func pdfFormHelper(_ helper: PDFFormHelper, didSaveFlattenedTo url: URL)
    func pdfFormHelper(_ helper: PDFFormHelper, didFailWithError error: PDFFormHelperError)
    func pdfFormHelper(_ helper: PDFFormHelper, didAddFieldNamed name: String, onPage pageIndex: Int)
    func pdfFormHelper(_ helper: PDFFormHelper, didRemoveFieldNamed name: String)
    func pdfFormHelper(_ helper: PDFFormHelper, didUpdateFieldNamed name: String)
}

// MARK: - Default Delegate Implementations

public extension PDFFormHelperDelegate {
    func pdfFormHelper(_ helper: PDFFormHelper, didLoadDocument document: PDFDocument) {}
    func pdfFormHelper(_ helper: PDFFormHelper, didSaveDraftTo url: URL) {}
    func pdfFormHelper(_ helper: PDFFormHelper, didSaveFlattenedTo url: URL) {}
    func pdfFormHelper(_ helper: PDFFormHelper, didFailWithError error: PDFFormHelperError) {}
    func pdfFormHelper(_ helper: PDFFormHelper, didAddFieldNamed name: String, onPage pageIndex: Int) {}
    func pdfFormHelper(_ helper: PDFFormHelper, didRemoveFieldNamed name: String) {}
    func pdfFormHelper(_ helper: PDFFormHelper, didUpdateFieldNamed name: String) {}
}

// MARK: - Helper Protocol

/// Protocol defining the API surface for `PDFFormHelper`, enabling dependency injection and mockability.
@MainActor
public protocol PDFFormHelperProtocol: AnyObject {
    var currentDocument: PDFDocument? { get }
    var lastDraftURL: URL? { get }
    var isDocumentLoaded: Bool { get }
    var pageCount: Int { get }
    var delegate: PDFFormHelperDelegate? { get set }

    @discardableResult func loadDocument(from url: URL) throws -> PDFDocument
    @discardableResult func loadDocument(from data: Data) throws -> PDFDocument
    @discardableResult func loadBundledDocument(named fileName: String, withExtension ext: String, in bundle: Bundle) throws -> PDFDocument
    @discardableResult func downloadDocument(from remoteURL: URL) async throws -> PDFDocument
    @discardableResult func loadDocument(from url: URL, password: String?) throws -> PDFDocument
    @discardableResult func loadDocument(from data: Data, password: String?) throws -> PDFDocument
    @discardableResult func loadBundledDocument(named fileName: String, withExtension ext: String, in bundle: Bundle, password: String?) throws -> PDFDocument
    @discardableResult func downloadDocument(from remoteURL: URL, password: String?) async throws -> PDFDocument
    func unloadDocument()

    func previewView(displayMode: PDFDisplayMode, autoScales: Bool) throws -> PDFView
    func allFields() throws -> [PDFAnnotation]
    func fields(onPage pageIndex: Int) throws -> [PDFAnnotation]
    func field(named name: String) throws -> PDFAnnotation
    func allFieldNames() throws -> [String]
    func allFieldValues() throws -> [String: String]

    func addField(named name: String, type: PDFFormFieldType, bounds: CGRect, onPage pageIndex: Int, defaultValue: String?) throws
    func removeField(named name: String) throws
    func removeAllFields() throws
    func updateFieldValue(named name: String, value: String) throws
    func updateFieldBounds(named name: String, newBounds: CGRect) throws
    func updateFieldBounds(named name: String, stateValue: String, newBounds: CGRect) throws
    func updateFieldBounds(named name: String, occurrence: Int, newBounds: CGRect) throws
    func renameRadioButtons(named name: String, stateValues: [String]) throws
    @discardableResult func updateFieldValues(_ fieldValues: [String: String]) throws -> [String]

    @discardableResult func saveDraft(to url: URL?) throws -> URL
    @discardableResult func reopenLastDraft() throws -> PDFDocument
    @discardableResult func saveFlattened(to url: URL) throws -> URL

    func addSignatureImage(_ image: UIImage, toFieldNamed fieldName: String) throws
    func isSignatureApplied(toFieldNamed fieldName: String) -> Bool

    func listDrafts(fileManager: FileManager) -> [URL]
    func deleteDraft(at url: URL, fileManager: FileManager) throws
    func deleteAllDrafts(fileManager: FileManager) throws
}

// MARK: - Default Arguments

/// Protocols cannot declare default arguments, so these overloads offer the same short calls as `PDFFormHelper`.
public extension PDFFormHelperProtocol {
    @discardableResult
    func loadBundledDocument(named fileName: String) throws -> PDFDocument {
        try loadBundledDocument(named: fileName, withExtension: "pdf", in: .main)
    }

    func previewView() throws -> PDFView {
        try previewView(displayMode: .singlePageContinuous, autoScales: true)
    }

    func addField(named name: String, type: PDFFormFieldType, bounds: CGRect, onPage pageIndex: Int) throws {
        try addField(named: name, type: type, bounds: bounds, onPage: pageIndex, defaultValue: nil)
    }

    @discardableResult
    func saveDraft() throws -> URL {
        try saveDraft(to: nil)
    }

    func listDrafts() -> [URL] {
        listDrafts(fileManager: .default)
    }

    func deleteDraft(at url: URL) throws {
        try deleteDraft(at: url, fileManager: .default)
    }

    func deleteAllDrafts() throws {
        try deleteAllDrafts(fileManager: .default)
    }
}

// MARK: - Defaults for Existing Conformers

/// Lets types written for version 1.0.0, such as mocks, conform without changes. The loading methods
/// ignore the password. The others change the annotations directly, without notifying a delegate.
public extension PDFFormHelperProtocol {
    func updateFieldBounds(named name: String, stateValue: String, newBounds: CGRect) throws {
        try radioButton(named: name, stateValue: stateValue, in: allFields()).bounds = newBounds
    }

    func updateFieldBounds(named name: String, occurrence: Int, newBounds: CGRect) throws {
        try annotation(named: name, occurrence: occurrence, in: allFields()).bounds = newBounds
    }

    func renameRadioButtons(named name: String, stateValues: [String]) throws {
        try changeStateValues(ofRadioButtonsNamed: name, in: allFields(), to: stateValues)
    }

    @discardableResult
    func loadDocument(from url: URL, password: String?) throws -> PDFDocument {
        try loadDocument(from: url)
    }

    @discardableResult
    func loadDocument(from data: Data, password: String?) throws -> PDFDocument {
        try loadDocument(from: data)
    }

    @discardableResult
    func loadBundledDocument(named fileName: String, withExtension ext: String, in bundle: Bundle, password: String?) throws -> PDFDocument {
        try loadBundledDocument(named: fileName, withExtension: ext, in: bundle)
    }

    @discardableResult
    func downloadDocument(from remoteURL: URL, password: String?) async throws -> PDFDocument {
        try await downloadDocument(from: remoteURL)
    }
}

// MARK: - Finding and Changing Annotations

private func isRadioButton(_ annotation: PDFAnnotation) -> Bool {
    annotation.widgetFieldType == .button && annotation.widgetControlType == .radioButtonControl
}

/// Switches buttons off before switching one on, because clearing a button also clears the value it
/// shares with the rest of its group.
private func selectButtons(_ buttons: [PDFAnnotation], where isSelected: (PDFAnnotation) -> Bool) {
    let selected = buttons.filter(isSelected)
    buttons.filter { !selected.contains($0) }.forEach { $0.buttonWidgetState = .offState }
    selected.forEach { $0.buttonWidgetState = .onState }
}

private func radioButton(named name: String, stateValue: String, in fields: [PDFAnnotation]) throws -> PDFAnnotation {
    let matching = fields.filter { $0.fieldName == name && isRadioButton($0) && $0.buttonWidgetStateString == stateValue }
    guard let button = matching.first else { throw PDFFormHelperError.fieldNotFound(name: name) }
    guard matching.count == 1 else { throw PDFFormHelperError.ambiguousFieldName(name: name) }
    return button
}

private func annotation(named name: String, occurrence: Int, in fields: [PDFAnnotation]) throws -> PDFAnnotation {
    let matching = fields.filter { $0.fieldName == name }
    guard matching.indices.contains(occurrence) else { throw PDFFormHelperError.fieldNotFound(name: name) }
    return matching[occurrence]
}

private func changeStateValues(ofRadioButtonsNamed name: String, in fields: [PDFAnnotation], to stateValues: [String]) throws {
    let buttons = fields.filter { $0.fieldName == name && isRadioButton($0) }
    guard !buttons.isEmpty else { throw PDFFormHelperError.fieldNotFound(name: name) }
    guard buttons.count == stateValues.count else {
        throw PDFFormHelperError.stateValueCountMismatch(name: name, buttonCount: buttons.count)
    }

    // PDFKit knows the selected button if its name survived. Otherwise the value stored with each
    // button is its own state value if it was selected, so read them all before renaming any.
    var selected = buttons.filter { $0.buttonWidgetState == .onState }
    if selected.isEmpty {
        selected = zip(buttons, stateValues).filter { $0.widgetStringValue == $1 }.map(\.0)
    }
    for (button, state) in zip(buttons, stateValues) { button.buttonWidgetStateString = state }
    selectButtons(buttons) { selected.contains($0) }
}

// MARK: - PDFFormHelper

/// Singleton helper for AcroField PDF template manipulation.
/// Access via `PDFFormHelper.shared`.
@MainActor
public final class PDFFormHelper: PDFFormHelperProtocol {

    // MARK: - Singleton

    public static let shared = PDFFormHelper()

    // MARK: - Properties

    /// The currently loaded PDF document. `nil` when no document is open.
    public private(set) var currentDocument: PDFDocument?

    /// File URL of the most recently saved draft, enabling reopen workflows.
    public private(set) var lastDraftURL: URL?

    /// Delegate for lifecycle event callbacks. Held weakly to prevent retain cycles.
    public weak var delegate: PDFFormHelperDelegate?

    /// Indicates whether a document is currently loaded and ready for operations.
    public var isDocumentLoaded: Bool { currentDocument != nil }

    /// The number of pages in the currently loaded document, or `0` if none is loaded.
    public var pageCount: Int { currentDocument?.pageCount ?? 0 }

    /// Password that opened the current document, needed again to reopen a draft of it.
    private var documentPassword: String?
    private var lastDraftPassword: String?

    /// Whether PDFKit would drop the current document's encryption when writing it.
    private var losesProtectionWhenWritten = false

    /// The fields the current document had when it was opened, and those removed since. Saving uses
    /// them to remove what PDFKit leaves behind of a removed field.
    private var loadedFields: [(name: String, bounds: CGRect)] = []
    private var fieldsRemovedSinceLoading = RemovedFields()

    /// Changes whenever a document is opened, requested or closed, so a slow download can tell it is outdated.
    private var loadGeneration = 0

    // MARK: - Init

    /// Creates an independent helper. Most apps only need `shared`.
    public init() {}

    // MARK: - Delegate Notification Dispatch

    private func notifyDelegate(_ block: (PDFFormHelperDelegate) -> Void) {
        guard let delegate else { return }
        block(delegate)
    }

    /// Reports a failure to the delegate and returns it, ready to be thrown.
    private func fail(_ error: PDFFormHelperError) -> PDFFormHelperError {
        notifyDelegate { $0.pdfFormHelper(self, didFailWithError: error) }
        return error
    }

    /// Runs a step that is shared with the protocol's defaults and reports what it throws.
    private func reportingFailure<Result>(_ step: () throws -> Result) throws -> Result {
        do {
            return try step()
        } catch let error as PDFFormHelperError {
            throw fail(error)
        }
    }

    // MARK: - Document Loading

    /// Loads a PDF from a file URL.
    ///
    /// - Parameter url: Local file URL to the PDF.
    /// - Returns: The loaded `PDFDocument`.
    @discardableResult
    public func loadDocument(from url: URL) throws -> PDFDocument {
        try loadDocument(from: url, password: nil)
    }

    /// Loads a PDF from a file URL, unlocking it if it is password-protected.
    ///
    /// - Parameters:
    ///   - url: Local file URL to the PDF.
    ///   - password: The password that opens the PDF. Ignored if it is not locked.
    /// - Returns: The loaded `PDFDocument`.
    /// - Throws: `documentLocked` if the PDF is locked and the password is missing or wrong.
    @discardableResult
    public func loadDocument(from url: URL, password: String?) throws -> PDFDocument {
        guard url.isFileURL, FileManager.default.fileExists(atPath: url.path) else {
            throw fail(.invalidFileURL)
        }
        return try open(PDFDocument(url: url), password: password, source: try? Data(contentsOf: url, options: .alwaysMapped))
    }

    /// Loads a PDF from raw `Data`.
    ///
    /// - Parameter data: The raw PDF bytes.
    /// - Returns: The loaded `PDFDocument`.
    @discardableResult
    public func loadDocument(from data: Data) throws -> PDFDocument {
        try loadDocument(from: data, password: nil)
    }

    /// Loads a PDF from raw `Data`, unlocking it if it is password-protected.
    ///
    /// - Parameters:
    ///   - data: The raw PDF bytes.
    ///   - password: The password that opens the PDF. Ignored if it is not locked.
    /// - Returns: The loaded `PDFDocument`.
    /// - Throws: `documentLocked` if the PDF is locked and the password is missing or wrong.
    @discardableResult
    public func loadDocument(from data: Data, password: String?) throws -> PDFDocument {
        try open(PDFDocument(data: data), password: password, source: data)
    }

    private func open(_ candidate: PDFDocument?, password: String?, source: @autoclosure () -> Data?) throws -> PDFDocument {
        guard let document = candidate else { throw fail(.invalidFileURL) }
        let wasLocked = document.isLocked
        if wasLocked {
            guard let password, document.unlock(withPassword: password), !document.isLocked else {
                throw fail(.documentLocked)
            }
        }
        rehydrateCustomAnnotations(in: document)
        restoreButtonStates(in: document)
        documentPassword = wasLocked ? password : nil
        // PDFKit cannot write AES-256. The entry that names the encryption is never encrypted itself.
        losesProtectionWhenWritten = wasLocked && source()?.range(of: Data("/AESV3".utf8)) != nil
        loadedFields = annotations(in: document, where: isFormField).compactMap { field in
            field.annotation.fieldName.map { ($0, field.annotation.bounds) }
        }
        fieldsRemovedSinceLoading = RemovedFields()
        loadGeneration += 1
        currentDocument = document
        notifyDelegate { $0.pdfFormHelper(self, didLoadDocument: document) }
        return document
    }

    /// Loads a PDF bundled inside the app.
    ///
    /// - Parameters:
    ///   - fileName: The resource name (without extension).
    ///   - ext: The file extension (default: `"pdf"`).
    ///   - bundle: The bundle to search (default: `.main`).
    /// - Returns: The loaded `PDFDocument`.
    @discardableResult
    public func loadBundledDocument(
        named fileName: String,
        withExtension ext: String = "pdf",
        in bundle: Bundle = .main
    ) throws -> PDFDocument {
        try loadBundledDocument(named: fileName, withExtension: ext, in: bundle, password: nil)
    }

    /// Loads a PDF bundled inside the app, unlocking it if it is password-protected.
    ///
    /// - Parameters:
    ///   - fileName: The resource name (without extension).
    ///   - ext: The file extension (default: `"pdf"`).
    ///   - bundle: The bundle to search (default: `.main`).
    ///   - password: The password that opens the PDF. Ignored if it is not locked.
    /// - Returns: The loaded `PDFDocument`.
    /// - Throws: `documentLocked` if the PDF is locked and the password is missing or wrong.
    @discardableResult
    public func loadBundledDocument(
        named fileName: String,
        withExtension ext: String = "pdf",
        in bundle: Bundle = .main,
        password: String?
    ) throws -> PDFDocument {
        guard let url = bundle.url(forResource: fileName, withExtension: ext) else {
            throw fail(.invalidFileURL)
        }
        return try loadDocument(from: url, password: password)
    }

    /// Downloads a PDF from a remote URL and loads it as the current document.
    ///
    /// The result is discarded with `downloadSuperseded` if another document is opened, requested
    /// or closed before the download finishes, so a slow download never replaces newer work.
    ///
    /// - Parameter remoteURL: The HTTP/HTTPS URL to download from.
    /// - Returns: The loaded `PDFDocument`.
    @discardableResult
    public func downloadDocument(from remoteURL: URL) async throws -> PDFDocument {
        try await downloadDocument(from: remoteURL, password: nil)
    }

    /// Downloads a PDF like `downloadDocument(from:)`, unlocking it if it is password-protected.
    ///
    /// - Parameters:
    ///   - remoteURL: The HTTP/HTTPS URL to download from.
    ///   - password: The password that opens the PDF. Ignored if it is not locked. It is not sent anywhere.
    /// - Returns: The loaded `PDFDocument`.
    /// - Throws: `documentLocked` if the PDF is locked and the password is missing or wrong.
    @discardableResult
    public func downloadDocument(from remoteURL: URL, password: String?) async throws -> PDFDocument {
        loadGeneration += 1
        let generation = loadGeneration

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(from: remoteURL)
        } catch {
            // Cancelling is the caller's choice, not a failure to report.
            if Task.isCancelled { throw error }
            throw fail(.downloadFailed(underlyingError: error))
        }

        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            throw fail(.downloadFailed(underlyingError: URLError(.badServerResponse)))
        }
        guard generation == loadGeneration else { throw fail(.downloadSuperseded) }

        return try loadDocument(from: data, password: password)
    }

    /// Unloads the current document and resets document state.
    /// Preserves `lastDraftURL` so `reopenLastDraft()` continues to function.
    public func unloadDocument() {
        loadGeneration += 1
        documentPassword = nil
        currentDocument = nil
    }

    // MARK: - Preview

    /// Returns a `PDFView` pre-configured to display the current document.
    ///
    /// - Parameters:
    ///   - displayMode: Page display mode (default: `.singlePageContinuous`).
    ///   - autoScales: Whether to auto-scale to fit the view (default: `true`).
    /// - Returns: A configured `PDFView`.
    public func previewView(
        displayMode: PDFDisplayMode = .singlePageContinuous,
        autoScales: Bool = true
    ) throws -> PDFView {
        guard let document = currentDocument else {
            throw fail(.documentNotLoaded)
        }
        let pdfView = PDFView()
        pdfView.document = document
        pdfView.displayMode = displayMode
        pdfView.autoScales = autoScales
        return pdfView
    }

    // MARK: - Field Query

    /// Returns all annotation-based form fields across the entire document.
    public func allFields() throws -> [PDFAnnotation] {
        guard let document = currentDocument else {
            throw fail(.documentNotLoaded)
        }
        var fields: [PDFAnnotation] = []
        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex) else { continue }
            let formAnnotations = page.annotations.filter { isFormField($0) }
            fields.append(contentsOf: formAnnotations)
        }
        return fields
    }

    /// Returns all form field annotations on a specific page.
    ///
    /// - Parameter pageIndex: Zero-based page index.
    public func fields(onPage pageIndex: Int) throws -> [PDFAnnotation] {
        let page = try validatedPage(at: pageIndex)
        return page.annotations.filter { isFormField($0) }
    }

    /// Finds a field by its name across the entire document.
    ///
    /// - Parameter name: The unique field name.
    public func field(named name: String) throws -> PDFAnnotation {
        let allFormFields = try allFields()
        guard let match = allFormFields.first(where: { $0.fieldName == name }) else {
            throw fail(.fieldNotFound(name: name))
        }
        return match
    }

    /// Returns all unique field names present in the document.
    public func allFieldNames() throws -> [String] {
        let names = try allFields().compactMap { $0.fieldName }
        return Array(NSOrderedSet(array: names)).compactMap { $0 as? String }
    }

    // MARK: - Add Field

    /// Adds a new form field to a specific page.
    ///
    /// - Parameters:
    ///   - name: Field identifier (groups of radio buttons share the same name).
    ///   - type: The field type to create.
    ///   - bounds: The frame rectangle (in PDF page coordinates).
    ///   - pageIndex: Zero-based page index.
    ///   - defaultValue: Optional default value for the field. A radio button is selected if this is
    ///     its state value, so the same default can be passed for every button of a group.
    /// - Throws: `changesNotAllowed` if the PDF's permissions forbid adding fields.
    public func addField(
        named name: String,
        type: PDFFormFieldType,
        bounds: CGRect,
        onPage pageIndex: Int,
        defaultValue: String? = nil
    ) throws {
        guard currentDocument != nil else {
            throw fail(.documentNotLoaded)
        }

        let existingFields = (try? allFields()) ?? []
        let existingNames = existingFields.compactMap { $0.fieldName }

        if existingNames.contains(name) {
            // Radio buttons belonging to the same group can share the same fieldName
            if case .radioButton = type {
                let matchingFields = existingFields.filter { $0.fieldName == name }
                let allAreRadio = matchingFields.allSatisfy { $0.widgetControlType == .radioButtonControl }
                guard allAreRadio else {
                    throw fail(.duplicateFieldName(name: name))
                }
            } else {
                throw fail(.duplicateFieldName(name: name))
            }
        }

        let page = try validatedPage(at: pageIndex)
        try requirePermissionToAddOrRemove()

        let siblings = existingFields.filter { $0.fieldName == name }
        let annotation = createAnnotation(
            type: type, bounds: bounds, name: name, defaultValue: defaultValue,
            siblingStates: siblings.map(\.buttonWidgetStateString)
        )
        if case .choice(let options) = type, let defaultValue, !defaultValue.isEmpty, !options.isEmpty, !options.contains(defaultValue) {
            throw fail(.invalidFieldValue(name: name, value: defaultValue))
        }
        let isSelected = isRadioButton(annotation) && annotation.buttonWidgetState == .onState
        page.addAnnotation(annotation)
        if isSelected {
            // Only one button of a group can be selected.
            selectButtons(siblings + [annotation]) { $0 === annotation }
        }

        notifyDelegate { $0.pdfFormHelper(self, didAddFieldNamed: name, onPage: pageIndex) }
    }

    // MARK: - Remove Field

    /// Removes a form field by name from the document.
    ///
    /// - Parameter name: The field name to remove.
    /// - Throws: `changesNotAllowed` if the PDF's permissions forbid removing fields.
    public func removeField(named name: String) throws {
        guard let document = currentDocument else {
            throw fail(.documentNotLoaded)
        }
        let matching = annotations(in: document) { $0.fieldName == name }
        guard !matching.isEmpty else {
            throw fail(.fieldNotFound(name: name))
        }
        try requirePermissionToAddOrRemove()

        matching.forEach { remove($0.annotation, from: $0.page) }
        notifyDelegate { $0.pdfFormHelper(self, didRemoveFieldNamed: name) }
    }

    /// Removes all form fields from every page of the document.
    ///
    /// - Throws: `changesNotAllowed` if there are fields and the PDF's permissions forbid removing them.
    public func removeAllFields() throws {
        guard let document = currentDocument else {
            throw fail(.documentNotLoaded)
        }
        let fields = annotations(in: document, where: isFormField)
        guard !fields.isEmpty else { return }
        try requirePermissionToAddOrRemove()

        fields.forEach { remove($0.annotation, from: $0.page) }
    }

    private func remove(_ annotation: PDFAnnotation, from page: PDFPage) {
        if let name = annotation.fieldName { fieldsRemovedSinceLoading.names.insert(name) }
        fieldsRemovedSinceLoading.bounds.append(annotation.bounds)
        page.removeAnnotation(annotation)
    }

    // MARK: - Update Field

    /// Updates the value of an existing form field.
    ///
    /// - Parameters:
    ///   - name: The field name to update.
    ///   - value: The new value string. A checkbox accepts "true", "1", "yes", "on", "y" or its own
    ///     on-state name to be ticked. A radio group takes the state value of the button to select,
    ///     or an empty string to select none.
    /// - Throws: `invalidFieldValue` if a radio group or choice field has no such option.
    public func updateFieldValue(named name: String, value: String) throws {
        let matching = try allFields().filter { $0.fieldName == name }
        guard !matching.isEmpty else {
            throw fail(.fieldNotFound(name: name))
        }
        try validate(value, for: matching, named: name)
        apply(value, to: matching)
        notifyDelegate { $0.pdfFormHelper(self, didUpdateFieldNamed: name) }
    }

    /// Updates the bounds (position and size) of an existing form field.
    ///
    /// - Parameters:
    ///   - name: The field name to reposition.
    ///   - newBounds: The new frame rectangle in PDF page coordinates.
    /// - Throws: `ambiguousFieldName` if several fields share the name, as in a radio group.
    ///   Use `updateFieldBounds(named:stateValue:newBounds:)` to move one radio button, or
    ///   `updateFieldBounds(named:occurrence:newBounds:)` for any other field.
    public func updateFieldBounds(named name: String, newBounds: CGRect) throws {
        let matching = try allFields().filter { $0.fieldName == name }
        guard !matching.isEmpty else { throw fail(.fieldNotFound(name: name)) }
        guard matching.count == 1 else { throw fail(.ambiguousFieldName(name: name)) }
        move(matching[0], to: newBounds)
    }

    /// Updates the bounds (position and size) of one button in a radio group.
    ///
    /// - Parameters:
    ///   - name: The name shared by the group.
    ///   - stateValue: The state value of the button to reposition.
    ///   - newBounds: The new frame rectangle in PDF page coordinates.
    public func updateFieldBounds(named name: String, stateValue: String, newBounds: CGRect) throws {
        let fields = try allFields()
        move(try reportingFailure { try radioButton(named: name, stateValue: stateValue, in: fields) }, to: newBounds)
    }

    /// Updates the bounds (position and size) of one of several fields that share a name.
    ///
    /// - Parameters:
    ///   - name: The name shared by the fields.
    ///   - occurrence: Which of them to reposition, counting from 0 in the order of `allFields()`.
    ///   - newBounds: The new frame rectangle in PDF page coordinates.
    public func updateFieldBounds(named name: String, occurrence: Int, newBounds: CGRect) throws {
        let fields = try allFields()
        move(try reportingFailure { try annotation(named: name, occurrence: occurrence, in: fields) }, to: newBounds)
    }

    private func move(_ annotation: PDFAnnotation, to bounds: CGRect) {
        annotation.bounds = bounds
        notifyDelegate { $0.pdfFormHelper(self, didUpdateFieldNamed: annotation.fieldName ?? "") }
    }

    /// Gives the buttons of a radio group new state values.
    ///
    /// Drafts saved by version 1.0.0 lost these values, so every button in them is called "Yes" and
    /// none can be selected by name. Calling this once after loading such a draft repairs the group.
    /// The selection is kept.
    ///
    /// - Parameters:
    ///   - name: The name shared by the group.
    ///   - stateValues: One value per button, in the order of `allFields()`.
    /// - Throws: `stateValueCountMismatch` if there are more or fewer values than buttons.
    public func renameRadioButtons(named name: String, stateValues: [String]) throws {
        let fields = try allFields()
        try reportingFailure { try changeStateValues(ofRadioButtonsNamed: name, in: fields, to: stateValues) }
        notifyDelegate { $0.pdfFormHelper(self, didUpdateFieldNamed: name) }
    }

    /// Batch-updates multiple field values in a single pass.
    ///
    /// - Parameter fieldValues: A dictionary mapping field names to their new values.
    /// - Returns: An array of field names that were not found (partial-success model).
    /// - Throws: `invalidFieldValue` if a radio group or choice field has no such option. No field
    ///   is changed in that case.
    @discardableResult
    public func updateFieldValues(_ fieldValues: [String: String]) throws -> [String] {
        let fieldsByName = Dictionary(grouping: try allFields()) { $0.fieldName }

        for (name, value) in fieldValues {
            try validate(value, for: fieldsByName[name] ?? [], named: name)
        }

        var missingFields: [String] = []
        for (name, value) in fieldValues {
            guard let matching = fieldsByName[name] else {
                missingFields.append(name)
                continue
            }
            apply(value, to: matching)
            notifyDelegate { $0.pdfFormHelper(self, didUpdateFieldNamed: name) }
        }
        return missingFields
    }

    /// Returns a dictionary of all current field names mapped to their values.
    public func allFieldValues() throws -> [String: String] {
        let fields = try allFields()
        var result: [String: String] = [:]
        for annotation in fields {
            guard let name = annotation.fieldName else { continue }
            if isRadioButton(annotation) {
                if annotation.buttonWidgetState == .onState {
                    result[name] = annotation.buttonWidgetStateString.isEmpty ? (annotation.widgetStringValue ?? "") : annotation.buttonWidgetStateString
                } else if result[name] == nil {
                    result[name] = ""
                }
            } else {
                result[name] = annotation.widgetStringValue ?? ""
            }
        }
        return result
    }

    // MARK: - Save as Draft (Editable)

    /// Saves the current document as an editable draft, preserving all form fields.
    ///
    /// The saved file can be reopened and further edited.
    ///
    /// - Parameter url: Destination file URL. If `nil`, saves to a default drafts directory.
    /// - Returns: The URL where the draft was saved.
    @discardableResult
    public func saveDraft(to url: URL? = nil) throws -> URL {
        guard let document = currentDocument else {
            throw fail(.documentNotLoaded)
        }

        let destinationURL = try resolvedDraftURL(from: url)

        do {
            try write(document, to: destinationURL)
        } catch {
            throw fail(.draftSaveFailed(underlyingError: error))
        }

        lastDraftURL = destinationURL
        lastDraftPassword = documentPassword
        notifyDelegate { $0.pdfFormHelper(self, didSaveDraftTo: destinationURL) }
        return destinationURL
    }

    /// Reopens the most recently saved draft.
    ///
    /// - Returns: The reloaded `PDFDocument`.
    @discardableResult
    public func reopenLastDraft() throws -> PDFDocument {
        guard let draftURL = lastDraftURL else {
            throw fail(.noDraftAvailable)
        }
        return try loadDocument(from: draftURL, password: lastDraftPassword)
    }

    // MARK: - Save Flattened (Non-Editable)

    /// Saves the document as a flattened PDF — all field values and stamps are baked into
    /// the page content and are no longer interactive.
    ///
    /// - Parameter url: Destination file URL for the flattened output.
    /// - Returns: The URL where the flattened PDF was saved.
    @discardableResult
    public func saveFlattened(to url: URL) throws -> URL {
        guard let document = currentDocument else {
            throw fail(.documentNotLoaded)
        }

        let pdfData = NSMutableData()
        guard let consumer = CGDataConsumer(data: pdfData as CFMutableData) else {
            throw fail(.flattenedSaveFailed(underlyingError: nil))
        }

        guard let context = CGContext(consumer: consumer, mediaBox: nil, nil) else {
            throw fail(.flattenedSaveFailed(underlyingError: nil))
        }

        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex) else { continue }

            // PDFPage.draw(with:to:) applies the page's rotation and moves the crop box to the
            // origin, so the output page needs the size as displayed and a zero origin.
            let cropSize = page.bounds(for: .cropBox).size
            let isSideways = page.rotation % 180 != 0
            var pageRect = CGRect(
                x: 0,
                y: 0,
                width: isSideways ? cropSize.height : cropSize.width,
                height: isSideways ? cropSize.width : cropSize.height
            )

            context.beginPage(mediaBox: &pageRect)
            context.saveGState()
            page.draw(with: .cropBox, to: context)
            context.restoreGState()
            context.endPage()
        }

        context.closePDF()

        do {
            try (pdfData as Data).write(to: url, options: .atomic)
        } catch {
            throw fail(.flattenedSaveFailed(underlyingError: error))
        }

        notifyDelegate { $0.pdfFormHelper(self, didSaveFlattenedTo: url) }
        return url
    }

    // MARK: - Signature

    /// Stamps a signature image onto the annotation field with the given name.
    ///
    /// The image is rendered as a stamp annotation that replaces the placeholder
    /// signature widget, preserving the same bounds and page location. It is scaled to fit the
    /// field without changing its proportions.
    ///
    /// - Parameters:
    ///   - image: The signature `UIImage` captured from a canvas.
    ///   - fieldName: The name of the signature field to stamp onto.
    /// - Throws: `notASignatureField` if the name belongs to another kind of field, or
    ///   `changesNotAllowed` if the PDF's permissions forbid signing.
    public func addSignatureImage(_ image: UIImage, toFieldNamed fieldName: String) throws {
        guard let document = currentDocument else {
            throw fail(.documentNotLoaded)
        }

        let candidates = annotations(in: document) { $0.fieldName == fieldName }

        guard let (page, annotation) = candidates.first(where: { isSignatureField($0.annotation) }) else {
            throw fail(candidates.isEmpty ? .fieldNotFound(name: fieldName) : .notASignatureField(name: fieldName))
        }

        let normalized = image.normalizedImage()
        guard normalized.cgImage != nil else {
            throw fail(.signatureStampFailed)
        }
        try requirePermissionToAddOrRemove()

        let signatureBounds = annotation.bounds
        remove(annotation, from: page)

        let imageAnnotation = ImageStampAnnotation(
            bounds: signatureBounds,
            image: normalized,
            fieldName: fieldName
        )

        page.addAnnotation(imageAnnotation)
        notifyDelegate { $0.pdfFormHelper(self, didUpdateFieldNamed: fieldName) }
    }

    /// Checks whether a signature has been applied to the named field.
    ///
    /// - Parameter fieldName: The signature field name.
    /// - Returns: `true` if the field exists as a stamp (signed), `false` otherwise.
    public func isSignatureApplied(toFieldNamed fieldName: String) -> Bool {
        guard let document = currentDocument else { return false }
        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex) else { continue }
            if let annotation = page.annotations.first(where: { $0.fieldName == fieldName }),
               annotation.type == "Stamp" || annotation is ImageStampAnnotation || annotation.value(forAnnotationKey: .signatureImage) != nil {
                return true
            }
        }
        return false
    }

    /// Convenience alias maintaining backward compatibility.
    public func isSignatureApplied(fieldName: String) -> Bool {
        isSignatureApplied(toFieldNamed: fieldName)
    }

    // MARK: - Draft Management

    /// Returns the default drafts directory URL.
    public func draftsDirectoryURL(fileManager: FileManager = .default) -> URL {
        let documentsDir = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return documentsDir.appendingPathComponent("PDFDrafts", isDirectory: true)
    }

    /// Property shortcut for the default drafts directory.
    public var draftsDirectoryURL: URL {
        draftsDirectoryURL(fileManager: .default)
    }

    /// Lists all saved draft PDFs from the drafts directory.
    ///
    /// - Parameter fileManager: File manager instance (default: `.default`).
    /// - Returns: An array of file URLs sorted by modification date (newest first).
    public func listDrafts(fileManager: FileManager = .default) -> [URL] {
        let draftsDir = draftsDirectoryURL(fileManager: fileManager)

        guard fileManager.fileExists(atPath: draftsDir.path) else { return [] }

        do {
            let contents = try fileManager.contentsOfDirectory(
                at: draftsDir,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )

            return contents
                .filter { $0.pathExtension.lowercased() == "pdf" }
                .sorted { lhs, rhs in
                    let lhsDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]))?
                        .contentModificationDate ?? .distantPast
                    let rhsDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]))?
                        .contentModificationDate ?? .distantPast
                    return lhsDate > rhsDate
                }
        } catch {
            return []
        }
    }

    /// Deletes a draft file at the given URL.
    ///
    /// - Parameters:
    ///   - url: The file URL of the draft to delete.
    ///   - fileManager: File manager instance (default: `.default`).
    public func deleteDraft(at url: URL, fileManager: FileManager = .default) throws {
        guard fileManager.fileExists(atPath: url.path) else {
            throw fail(.invalidFileURL)
        }
        try removeDrafts([url], fileManager: fileManager)
    }

    /// Deletes all drafts from the drafts directory.
    ///
    /// - Parameter fileManager: File manager instance (default: `.default`).
    public func deleteAllDrafts(fileManager: FileManager = .default) throws {
        try removeDrafts(listDrafts(fileManager: fileManager), fileManager: fileManager)
    }

    private func removeDrafts(_ urls: [URL], fileManager: FileManager) throws {
        defer {
            // Asking the disk works for any spelling of the path and keeps a draft saved elsewhere.
            if let lastDraftURL, !fileManager.fileExists(atPath: lastDraftURL.path) {
                self.lastDraftURL = nil
                lastDraftPassword = nil
            }
        }
        do {
            for url in urls { try fileManager.removeItem(at: url) }
        } catch {
            throw fail(.draftDeleteFailed(underlyingError: error))
        }
    }

    // MARK: - Utilities

    /// Returns the raw `Data` of the current document, or `nil` if not loaded.
    public func currentDocumentData() -> Data? {
        currentDocument.flatMap(serializedData(of:))
    }

    /// Prints a summary of all fields to the console for debugging.
    public func debugPrintFields() {
        guard let document = currentDocument else {
            print("[PDFFormHelper] No document loaded.")
            return
        }
        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex) else { continue }
            let formAnnotations = page.annotations.filter { isFormField($0) }
            guard !formAnnotations.isEmpty else { continue }
            for annotation in formAnnotations {
                let name = annotation.fieldName ?? "(unnamed)"
                let value = annotation.widgetStringValue ?? "(empty)"
                let type = annotation.widgetFieldType.rawValue
                print("[PDFFormHelper] Page \(pageIndex + 1): \(name) [type=\(type)] = \"\(value)\"")
            }
        }
    }
}

// MARK: - Private Helpers

private extension PDFFormHelper {

    /// Validates a page index and returns the `PDFPage`.
    func validatedPage(at index: Int) throws -> PDFPage {
        guard let document = currentDocument else {
            throw fail(.documentNotLoaded)
        }
        guard index >= 0, index < document.pageCount else {
            throw fail(.pageOutOfRange(index: index, totalPages: document.pageCount))
        }
        guard let page = document.page(at: index) else {
            throw fail(.pageOutOfRange(index: index, totalPages: document.pageCount))
        }
        return page
    }

    /// Every annotation that matches, with the page it is on.
    func annotations(in document: PDFDocument, where isMatch: (PDFAnnotation) -> Bool) -> [(page: PDFPage, annotation: PDFAnnotation)] {
        (0..<document.pageCount)
            .compactMap { document.page(at: $0) }
            .flatMap { page in page.annotations.filter(isMatch).map { (page: page, annotation: $0) } }
    }

    /// PDFKit silently refuses to add or remove annotations if the PDF's permissions do not allow
    /// commenting, even if they allow filling in forms.
    func requirePermissionToAddOrRemove() throws {
        guard currentDocument?.allowsCommenting == true else { throw fail(.changesNotAllowed) }
    }

    /// Determines whether an annotation is an interactive form field or a signature stamp.
    func isFormField(_ annotation: PDFAnnotation) -> Bool {
        if annotation is ImageStampAnnotation {
            return true
        }
        if annotation.value(forAnnotationKey: .signatureImage) != nil {
            return true
        }
        if let type = annotation.type?.replacingOccurrences(of: "/", with: "").lowercased(),
           type == "widget" {
            return true
        }
        if annotation.fieldName != nil && !annotation.widgetFieldType.rawValue.isEmpty {
            return true
        }
        return false
    }

    /// Rehydrates custom ImageStampAnnotations from PDF annotation dictionaries when loading documents.
    func rehydrateCustomAnnotations(in document: PDFDocument) {
        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex) else { continue }
            let annotations = page.annotations
            for annotation in annotations {
                if !(annotation is ImageStampAnnotation),
                   let image = ImageStampAnnotation.storedImage(in: annotation),
                   let fieldName = annotation.fieldName {
                    let stamp = ImageStampAnnotation(bounds: annotation.bounds, image: image, fieldName: fieldName)
                    page.removeAnnotation(annotation)
                    page.addAnnotation(stamp)
                }
            }
        }
    }

    func isCheckbox(_ annotation: PDFAnnotation) -> Bool {
        annotation.widgetFieldType == .button && annotation.widgetControlType == .checkBoxControl
    }

    /// Whether a signature can go here: an empty signature field, or one that is already signed.
    /// Drafts saved by version 1.0.0 hold signatures as plain stamps with a field name.
    func isSignatureField(_ annotation: PDFAnnotation) -> Bool {
        annotation is ImageStampAnnotation || annotation.type == "Stamp" || annotation.widgetFieldType == .signature
    }

    /// Whether `value` stands for a ticked checkbox or selected radio button. General words such as
    /// "yes" do not count if they are the name of another button in the group.
    func isOnValue(_ value: String, stateName: String, siblingStates: [String] = []) -> Bool {
        if value == stateName { return true }
        func simplified(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        return ["true", "1", "yes", "on", "y"].contains(simplified(value))
            && !siblingStates.contains { simplified($0) == simplified(value) }
    }

    /// Checks that a radio group or choice field offers `value`. Other fields accept anything.
    func validate(_ value: String, for annotations: [PDFAnnotation], named name: String) throws {
        guard !value.isEmpty else { return }

        let radioButtons = annotations.filter(isRadioButton)
        if !radioButtons.isEmpty, value != "Off", !radioButtons.contains(where: { $0.buttonWidgetStateString == value }) {
            throw fail(.invalidFieldValue(name: name, value: value))
        }

        for annotation in annotations where annotation.widgetFieldType == .choice {
            let flags = (annotation.value(forAnnotationKey: .widgetFieldFlags) as? NSNumber)?.intValue ?? 0
            let allowsCustomValue = flags & (1 << 18) != 0
            let options = (annotation.choices ?? []) + (annotation.values ?? [])
            // A form may come with a value outside its options, which must survive reading and writing it back.
            if !allowsCustomValue, !options.isEmpty, !options.contains(value), annotation.widgetStringValue != value {
                throw fail(.invalidFieldValue(name: name, value: value))
            }
        }
    }

    /// Writes a validated value to every widget of a field.
    func apply(_ value: String, to annotations: [PDFAnnotation]) {
        selectButtons(annotations.filter(isRadioButton)) { $0.buttonWidgetStateString == value }
        for annotation in annotations where !isRadioButton(annotation) {
            if isCheckbox(annotation) {
                let isOn = isOnValue(value, stateName: annotation.buttonWidgetStateString)
                annotation.buttonWidgetState = isOn ? .onState : .offState
            } else {
                annotation.widgetStringValue = value
            }
        }
    }

    /// The document as PDF bytes, with the details PDFKit does not save by itself.
    func serializedData(of document: PDFDocument) -> Data? {
        storeButtonStates(in: document)
        guard var data = protectedData(of: document) else { return nil }
        AcroFormRepair.repair(for: data, removed: removedFields(in: document)).apply(to: &data)
        return data
    }

    private func protectedData(of document: PDFDocument) -> Data? {
        guard let options = protectionOptions(for: document) else { return document.dataRepresentation() }
        if !losesProtectionWhenWritten, let data = document.dataRepresentation(), PDFDocument(data: data)?.isLocked == true {
            return data
        }
        guard let data = document.dataRepresentation(options: options), PDFDocument(data: data)?.isLocked == true else { return nil }
        return data
    }

    private func writeProtected(_ document: PDFDocument, to url: URL) -> Bool {
        guard let options = protectionOptions(for: document) else { return document.write(to: url) }
        if !losesProtectionWhenWritten, document.write(to: url), PDFDocument(url: url)?.isLocked == true { return true }
        return document.write(to: url, withOptions: options) && PDFDocument(url: url)?.isLocked == true
    }

    /// The fields that were in the opened file but have been removed or replaced since.
    private func removedFields(in document: PDFDocument) -> RemovedFields {
        let present = Set(annotations(in: document, where: isFormField).compactMap(\.annotation.fieldName))
        var removed = fieldsRemovedSinceLoading
        removed.names.formUnion(loadedFields.map(\.name).filter { !present.contains($0) })
        removed.bounds += loadedFields.filter { removed.names.contains($0.name) }.map(\.bounds)
        return removed
    }

    /// Writes the document with the same details as `serializedData(of:)`. It goes through a temporary
    /// file instead of memory, because scanned documents can be very large.
    func write(_ document: PDFDocument, to url: URL) throws {
        let files = FileManager.default
        let destination = url.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        let exists = files.fileExists(atPath: destination.path, isDirectory: &isDirectory)
        guard !isDirectory.boolValue else { throw CocoaError(.fileWriteFileExists) }

        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
        defer { try? files.removeItem(at: folder) }
        let draft = folder.appendingPathComponent("draft.pdf")

        storeButtonStates(in: document)
        guard writeProtected(document, to: draft) else { throw CocoaError(.fileWriteUnknown) }

        let repair = AcroFormRepair.repair(for: try Data(contentsOf: draft, options: .alwaysMapped), removed: removedFields(in: document))
        if !repair.isEmpty {
            let handle = try FileHandle(forUpdating: draft)
            defer { try? handle.close() }
            try repair.apply(to: handle)
        }

        if exists {
            _ = try files.replaceItemAt(destination, withItemAt: draft)
        } else {
            try files.moveItem(at: draft, to: destination)
        }
    }

    /// Options that protect a document again after it was opened with a password, or `nil` if it was
    /// not. PDFKit keeps older kinds of encryption by itself but drops AES-256 when it writes a file.
    func protectionOptions(for document: PDFDocument) -> [PDFDocumentWriteOption: Any]? {
        guard let password = documentPassword else { return nil }
        // The original owner password is unknown. A random one keeps someone who only has the user
        // password from gaining the owner's rights.
        let isOwner = document.permissionsStatus == .owner
        return [
            .userPasswordOption: password,
            .ownerPasswordOption: isOwner ? password : UUID().uuidString,
            .accessPermissionsOption: NSNumber(value: document.accessPermissions.rawValue)
        ]
    }

    func storeButtonStates(in document: PDFDocument) {
        for button in buttons(in: document) {
            button.setValue(button.buttonWidgetStateString, forAnnotationKey: .buttonStateName)
            if isRadioButton(button) {
                button.setValue(button.buttonWidgetState == .onState ? "true" : "false", forAnnotationKey: .buttonIsOn)
            }
        }
    }

    /// Gives buttons back the state names that PDFKit lost or misread, and their selection.
    func restoreButtonStates(in document: PDFDocument) {
        let all = buttons(in: document)
        for checkbox in all.filter(isCheckbox) {
            guard let name = storedStateName(of: checkbox), name != checkbox.buttonWidgetStateString else { continue }
            let isOn = checkbox.widgetStringValue == name
            checkbox.buttonWidgetStateString = name
            checkbox.buttonWidgetState = isOn ? .onState : .offState
        }

        for group in Dictionary(grouping: all.filter(isRadioButton), by: \.fieldName).values {
            let names = group.map { storedStateName(of: $0) ?? $0.buttonWidgetStateString }
            // pypdf stores the selection as the text "/Name", which PDFKit does not match to a button.
            let slashedValue = group.contains { $0.buttonWidgetState == .onState } ? nil
                : group.first?.widgetStringValue.flatMap { $0.hasPrefix("/") ? $0 : nil }
            guard slashedValue != nil || zip(group, names).contains(where: { $0.buttonWidgetStateString != $1 }) else { continue }

            // PDFKit calls a button "Yes" when it finds no name in the file. The states it reports are
            // then wrong too, and the group's value is that of the first button, so use the stored flag.
            let lostNames = zip(group, names).contains { $0.buttonWidgetStateString == "Yes" && $1 != "Yes" }
            let selected = group.filter { button in
                if lostNames { return button.value(forAnnotationKey: .buttonIsOn) as? String == "true" }
                if let slashedValue { return "/" + button.buttonWidgetStateString == slashedValue }
                return button.buttonWidgetState == .onState
            }
            for (button, name) in zip(group, names) { button.buttonWidgetStateString = name }
            selectButtons(group) { selected.contains($0) }
        }
    }

    func storedStateName(of button: PDFAnnotation) -> String? {
        let name = button.value(forAnnotationKey: .buttonStateName) as? String
        return name?.isEmpty == false ? name : nil
    }

    func buttons(in document: PDFDocument) -> [PDFAnnotation] {
        (0..<document.pageCount)
            .compactMap { document.page(at: $0) }
            .flatMap(\.annotations)
            .filter { isRadioButton($0) || isCheckbox($0) }
    }

    /// Factory method — creates a `PDFAnnotation` for the specified field type.
    func createAnnotation(
        type: PDFFormFieldType,
        bounds: CGRect,
        name: String,
        defaultValue: String?,
        siblingStates: [String]
    ) -> PDFAnnotation {
        let annotation = PDFAnnotation(bounds: bounds, forType: .widget, withProperties: nil)

        switch type {
        case .text(let isMultiline):
            annotation.widgetFieldType = .text
            annotation.isMultiline = isMultiline
            if let defaultValue { annotation.widgetStringValue = defaultValue }

        case .checkbox:
            annotation.widgetFieldType = .button
            annotation.widgetControlType = .checkBoxControl
            if let defaultValue {
                let isOn = isOnValue(defaultValue, stateName: annotation.buttonWidgetStateString)
                annotation.buttonWidgetState = isOn ? .onState : .offState
            }

        case .radioButton(let stateValue):
            annotation.widgetFieldType = .button
            annotation.widgetControlType = .radioButtonControl
            annotation.buttonWidgetStateString = stateValue
            if let defaultValue {
                let isOn = isOnValue(defaultValue, stateName: stateValue, siblingStates: siblingStates)
                annotation.buttonWidgetState = isOn ? .onState : .offState
            }

        case .choice(let options):
            annotation.widgetFieldType = .choice
            annotation.isListChoice = false
            annotation.choices = options
            if let defaultValue { annotation.widgetStringValue = defaultValue }

        case .signature:
            annotation.widgetFieldType = .signature
            annotation.backgroundColor = UIColor(red: 0.95, green: 0.97, blue: 1.0, alpha: 1.0)
        }

        annotation.fieldName = name
        annotation.font = UIFont.systemFont(ofSize: 12)
        annotation.fontColor = .black
        if case .signature = type {
            // Already configured above
        } else {
            annotation.backgroundColor = UIColor(white: 0.95, alpha: 1.0)
        }
        annotation.border = PDFBorder()
        annotation.border?.lineWidth = 1.0

        return annotation
    }

    /// Resolves a destination URL for draft saves.
    /// Falls back to a default drafts directory in the app's Documents folder.
    func resolvedDraftURL(from url: URL?, fileManager: FileManager = .default) throws -> URL {
        if let url { return url }

        let draftsDir = draftsDirectoryURL(fileManager: fileManager)

        if !fileManager.fileExists(atPath: draftsDir.path) {
            do {
                try fileManager.createDirectory(at: draftsDir, withIntermediateDirectories: true)
            } catch {
                throw fail(.draftSaveFailed(underlyingError: error))
            }
        }

        let timestamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        let fileName = "draft_\(timestamp)_\(UUID().uuidString.prefix(8)).pdf"
        return draftsDir.appendingPathComponent(fileName)
    }
}

// MARK: - Custom Annotation Keys

// PDFKit keeps string values under custom keys when it saves a PDF, but drops `Data` values.
private extension PDFAnnotationKey {
    /// The signature image as Base64-encoded PNG.
    static var signatureImage: PDFAnnotationKey { PDFAnnotationKey(rawValue: "/PDFFormHelperSignatureData") }
    /// The on-state name of a checkbox or radio button.
    static var buttonStateName: PDFAnnotationKey { PDFAnnotationKey(rawValue: "/PDFFormHelperButtonState") }
    /// Whether a radio button was selected when saved. Only read if PDFKit lost the state names.
    static var buttonIsOn: PDFAnnotationKey { PDFAnnotationKey(rawValue: "/PDFFormHelperButtonIsOn") }
}

// MARK: - ImageStampAnnotation

/// Custom `PDFAnnotation` subclass that draws a `UIImage` as its appearance.
/// Used to stamp signature images onto PDF pages while preserving the field name.
open class ImageStampAnnotation: PDFAnnotation {

    // MARK: - Properties

    private var stampImage: UIImage?

    // MARK: - Init

    public init(bounds: CGRect, image: UIImage, fieldName: String) {
        let normalized = image.normalizedImage()
        self.stampImage = normalized
        super.init(bounds: bounds, forType: .stamp, withProperties: nil)
        self.fieldName = fieldName
        if let pngData = normalized.pngData() {
            setValue(pngData.base64EncodedString(), forAnnotationKey: .signatureImage)
        }
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        stampImage = Self.storedImage(in: self)
    }

    static func storedImage(in annotation: PDFAnnotation) -> UIImage? {
        guard let encoded = annotation.value(forAnnotationKey: .signatureImage) as? String,
              let data = Data(base64Encoded: encoded) else { return nil }
        return UIImage(data: data)
    }

    // MARK: - Drawing

    override open func draw(with box: PDFDisplayBox, in context: CGContext) {
        if stampImage == nil { stampImage = Self.storedImage(in: self) }
        guard let cgImage = stampImage?.cgImage, cgImage.width > 0, cgImage.height > 0 else {
            super.draw(with: box, in: context)
            return
        }
        // Not calling super here: it would add PDFKit's default stamp frame around the signature.

        context.saveGState()
        defer { context.restoreGState() }

        // To show a page, PDFKit passes a context without the page's crop offset and rotation. To save
        // one, it passes a context already placed at the annotation, which must be left alone.
        let ctm = context.ctm
        let isSaving = box == .mediaBox && ctm.a == 1 && ctm.b == 0 && ctm.c == 0 && ctm.d == 1
            && abs(ctm.tx + bounds.minX) < 0.01 && abs(ctm.ty + bounds.minY) < 0.01
        if !isSaving { page?.transform(context, for: box) }

        // The page is turned clockwise when it is shown, so the image is turned the other way to be
        // upright for the reader. On a sideways page the field's width and height trade places.
        let rotation = page?.rotation ?? 0
        let available = rotation % 180 == 0 ? bounds.size : CGSize(width: bounds.height, height: bounds.width)
        context.translateBy(x: bounds.midX, y: bounds.midY)
        context.rotate(by: CGFloat(rotation) * .pi / 180)

        // CGContext draws images upright in PDF coordinates (origin bottom-left), so no flip is needed.
        let imageSize = CGSize(width: cgImage.width, height: cgImage.height)
        let scale = min(available.width / imageSize.width, available.height / imageSize.height)
        let fitted = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        context.draw(cgImage, in: CGRect(x: -fitted.width / 2, y: -fitted.height / 2, width: fitted.width, height: fitted.height))
    }
}

// MARK: - UIImage Normalization Extension

public extension UIImage {
    /// Returns an image normalized to `.up` orientation so drawing cgImage or raw bytes preserves visual orientation.
    /// Images made with Core Image are redrawn so that they have a `cgImage` too.
    func normalizedImage() -> UIImage {
        if (imageOrientation == .up && cgImage != nil) || size.width <= 0 || size.height <= 0 {
            return self
        }
        UIGraphicsBeginImageContextWithOptions(size, false, scale)
        draw(in: CGRect(origin: .zero, size: size))
        let normalized = UIGraphicsGetImageFromCurrentImageContext() ?? self
        UIGraphicsEndImageContext()
        return normalized
    }
}
