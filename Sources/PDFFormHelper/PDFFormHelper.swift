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

    func loadDocument(from url: URL) throws -> PDFDocument
    func loadDocument(from data: Data) throws -> PDFDocument
    func loadBundledDocument(named fileName: String, withExtension ext: String, in bundle: Bundle) throws -> PDFDocument
    func downloadDocument(from remoteURL: URL) async throws -> PDFDocument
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
    func updateFieldValues(_ fieldValues: [String: String]) throws -> [String]

    func saveDraft(to url: URL?) throws -> URL
    func reopenLastDraft() throws -> PDFDocument
    func saveFlattened(to url: URL) throws -> URL

    func addSignatureImage(_ image: UIImage, toFieldNamed fieldName: String) throws
    func isSignatureApplied(toFieldNamed fieldName: String) -> Bool

    func listDrafts(fileManager: FileManager) -> [URL]
    func deleteDraft(at url: URL, fileManager: FileManager) throws
    func deleteAllDrafts(fileManager: FileManager) throws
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

    // MARK: - Init

    private init() {}

    // MARK: - Delegate Notification Dispatch

    private func notifyDelegate(_ block: (PDFFormHelperDelegate) -> Void) {
        guard let delegate else { return }
        block(delegate)
    }

    // MARK: - Document Loading

    /// Loads a PDF from a file URL.
    ///
    /// - Parameter url: Local file URL to the PDF.
    /// - Returns: The loaded `PDFDocument`.
    @discardableResult
    public func loadDocument(from url: URL) throws -> PDFDocument {
        guard url.isFileURL, FileManager.default.fileExists(atPath: url.path) else {
            let error = PDFFormHelperError.invalidFileURL
            notifyDelegate { $0.pdfFormHelper(self, didFailWithError: error) }
            throw error
        }
        guard let document = PDFDocument(url: url) else {
            let error = PDFFormHelperError.invalidFileURL
            notifyDelegate { $0.pdfFormHelper(self, didFailWithError: error) }
            throw error
        }
        rehydrateCustomAnnotations(in: document)
        currentDocument = document
        notifyDelegate { $0.pdfFormHelper(self, didLoadDocument: document) }
        return document
    }

    /// Loads a PDF from raw `Data`.
    ///
    /// - Parameter data: The raw PDF bytes.
    /// - Returns: The loaded `PDFDocument`.
    @discardableResult
    public func loadDocument(from data: Data) throws -> PDFDocument {
        guard let document = PDFDocument(data: data) else {
            let error = PDFFormHelperError.invalidFileURL
            notifyDelegate { $0.pdfFormHelper(self, didFailWithError: error) }
            throw error
        }
        rehydrateCustomAnnotations(in: document)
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
        guard let url = bundle.url(forResource: fileName, withExtension: ext) else {
            let error = PDFFormHelperError.invalidFileURL
            notifyDelegate { $0.pdfFormHelper(self, didFailWithError: error) }
            throw error
        }
        return try loadDocument(from: url)
    }

    /// Downloads a PDF from a remote URL and loads it as the current document.
    ///
    /// - Parameter remoteURL: The HTTP/HTTPS URL to download from.
    /// - Returns: The loaded `PDFDocument`.
    @discardableResult
    public func downloadDocument(from remoteURL: URL) async throws -> PDFDocument {
        let (data, response) = try await URLSession.shared.data(from: remoteURL)

        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            let error = PDFFormHelperError.invalidFileURL
            notifyDelegate { $0.pdfFormHelper(self, didFailWithError: error) }
            throw error
        }

        return try loadDocument(from: data)
    }

    /// Unloads the current document and resets document state.
    /// Preserves `lastDraftURL` so `reopenLastDraft()` continues to function.
    public func unloadDocument() {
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
            throw PDFFormHelperError.documentNotLoaded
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
            throw PDFFormHelperError.documentNotLoaded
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
            throw PDFFormHelperError.fieldNotFound(name: name)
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
    ///   - defaultValue: Optional default value for the field.
    public func addField(
        named name: String,
        type: PDFFormFieldType,
        bounds: CGRect,
        onPage pageIndex: Int,
        defaultValue: String? = nil
    ) throws {
        guard currentDocument != nil else {
            throw PDFFormHelperError.documentNotLoaded
        }

        let existingFields = (try? allFields()) ?? []
        let existingNames = existingFields.compactMap { $0.fieldName }

        if existingNames.contains(name) {
            // Radio buttons belonging to the same group can share the same fieldName
            if case .radioButton = type {
                let matchingFields = existingFields.filter { $0.fieldName == name }
                let allAreRadio = matchingFields.allSatisfy { $0.widgetControlType == .radioButtonControl }
                guard allAreRadio else {
                    let error = PDFFormHelperError.duplicateFieldName(name: name)
                    notifyDelegate { $0.pdfFormHelper(self, didFailWithError: error) }
                    throw error
                }
            } else {
                let error = PDFFormHelperError.duplicateFieldName(name: name)
                notifyDelegate { $0.pdfFormHelper(self, didFailWithError: error) }
                throw error
            }
        }

        let page = try validatedPage(at: pageIndex)
        let annotation = createAnnotation(type: type, bounds: bounds, name: name, defaultValue: defaultValue)
        page.addAnnotation(annotation)

        notifyDelegate { $0.pdfFormHelper(self, didAddFieldNamed: name, onPage: pageIndex) }
    }

    // MARK: - Remove Field

    /// Removes a form field by name from the document.
    ///
    /// - Parameter name: The field name to remove.
    public func removeField(named name: String) throws {
        guard let document = currentDocument else {
            throw PDFFormHelperError.documentNotLoaded
        }

        var didRemove = false

        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex) else { continue }
            let matching = page.annotations.filter { $0.fieldName == name }
            for annotation in matching {
                page.removeAnnotation(annotation)
                didRemove = true
            }
        }

        guard didRemove else {
            throw PDFFormHelperError.fieldNotFound(name: name)
        }

        notifyDelegate { $0.pdfFormHelper(self, didRemoveFieldNamed: name) }
    }

    /// Removes all form fields from every page of the document.
    public func removeAllFields() throws {
        guard let document = currentDocument else {
            throw PDFFormHelperError.documentNotLoaded
        }

        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex) else { continue }
            let formAnnotations = page.annotations.filter { self.isFormField($0) }
            formAnnotations.forEach { page.removeAnnotation($0) }
        }
    }

    // MARK: - Update Field

    /// Updates the value of an existing form field.
    ///
    /// - Parameters:
    ///   - name: The field name to update.
    ///   - value: The new value string.
    public func updateFieldValue(named name: String, value: String) throws {
        let allFormFields = try allFields()
        let matching = allFormFields.filter { $0.fieldName == name }
        guard !matching.isEmpty else {
            throw PDFFormHelperError.fieldNotFound(name: name)
        }

        for annotation in matching {
            if annotation.widgetFieldType == .button && annotation.widgetControlType == .radioButtonControl {
                let isSelected = (annotation.buttonWidgetStateString == value)
                annotation.buttonWidgetState = isSelected ? .onState : .offState
                annotation.widgetStringValue = isSelected ? value : "Off"
            } else if annotation.widgetFieldType == .button && annotation.widgetControlType == .checkBoxControl {
                let lower = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let isOn = ["true", "1", "yes", "on", "y"].contains(lower)
                annotation.buttonWidgetState = isOn ? .onState : .offState
                annotation.widgetStringValue = isOn ? "Yes" : "Off"
            } else {
                annotation.widgetStringValue = value
            }
        }

        notifyDelegate { $0.pdfFormHelper(self, didUpdateFieldNamed: name) }
    }

    /// Updates the bounds (position and size) of an existing form field.
    ///
    /// - Parameters:
    ///   - name: The field name to reposition.
    ///   - newBounds: The new frame rectangle in PDF page coordinates.
    public func updateFieldBounds(named name: String, newBounds: CGRect) throws {
        let annotation = try field(named: name)
        annotation.bounds = newBounds
        notifyDelegate { $0.pdfFormHelper(self, didUpdateFieldNamed: name) }
    }

    /// Batch-updates multiple field values in a single pass.
    ///
    /// - Parameter fieldValues: A dictionary mapping field names to their new values.
    /// - Returns: An array of field names that were not found (partial-success model).
    @discardableResult
    public func updateFieldValues(_ fieldValues: [String: String]) throws -> [String] {
        guard currentDocument != nil else {
            throw PDFFormHelperError.documentNotLoaded
        }

        var missingFields: [String] = []
        let allFormFields = try allFields()

        for (name, value) in fieldValues {
            let matching = allFormFields.filter { $0.fieldName == name }
            if matching.isEmpty {
                missingFields.append(name)
            } else {
                try? updateFieldValue(named: name, value: value)
            }
        }

        return missingFields
    }

    /// Returns a dictionary of all current field names mapped to their values.
    public func allFieldValues() throws -> [String: String] {
        let fields = try allFields()
        var result: [String: String] = [:]
        for annotation in fields {
            guard let name = annotation.fieldName else { continue }
            if annotation.widgetFieldType == .button && annotation.widgetControlType == .radioButtonControl {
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
            let error = PDFFormHelperError.documentNotLoaded
            notifyDelegate { $0.pdfFormHelper(self, didFailWithError: error) }
            throw error
        }

        let destinationURL = try resolvedDraftURL(from: url)

        guard document.write(to: destinationURL) else {
            let error = PDFFormHelperError.draftSaveFailed(underlyingError: nil)
            notifyDelegate { $0.pdfFormHelper(self, didFailWithError: error) }
            throw error
        }

        lastDraftURL = destinationURL
        notifyDelegate { $0.pdfFormHelper(self, didSaveDraftTo: destinationURL) }
        return destinationURL
    }

    /// Reopens the most recently saved draft.
    ///
    /// - Returns: The reloaded `PDFDocument`.
    @discardableResult
    public func reopenLastDraft() throws -> PDFDocument {
        guard let draftURL = lastDraftURL else {
            throw PDFFormHelperError.noDraftAvailable
        }
        return try loadDocument(from: draftURL)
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
            let error = PDFFormHelperError.documentNotLoaded
            notifyDelegate { $0.pdfFormHelper(self, didFailWithError: error) }
            throw error
        }

        let pdfData = NSMutableData()
        guard let consumer = CGDataConsumer(data: pdfData as CFMutableData) else {
            let error = PDFFormHelperError.flattenedSaveFailed(underlyingError: nil)
            notifyDelegate { $0.pdfFormHelper(self, didFailWithError: error) }
            throw error
        }

        var firstPageBounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        if let firstPage = document.page(at: 0) {
            firstPageBounds = firstPage.bounds(for: .cropBox)
        }

        guard let context = CGContext(consumer: consumer, mediaBox: &firstPageBounds, nil) else {
            let error = PDFFormHelperError.flattenedSaveFailed(underlyingError: nil)
            notifyDelegate { $0.pdfFormHelper(self, didFailWithError: error) }
            throw error
        }

        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex) else { continue }
            var pageRect = page.bounds(for: .cropBox)
            context.beginPage(mediaBox: &pageRect)

            context.saveGState()

            // PDFPage.draw(with:to:) inherently applies the page's intrinsic rotation
            // and coordinate space for the specified display box.
            page.draw(with: .cropBox, to: context)

            context.restoreGState()
            context.endPage()
        }

        context.closePDF()

        do {
            try (pdfData as Data).write(to: url, options: .atomic)
        } catch {
            let helperError = PDFFormHelperError.flattenedSaveFailed(underlyingError: error)
            notifyDelegate { $0.pdfFormHelper(self, didFailWithError: helperError) }
            throw helperError
        }

        notifyDelegate { $0.pdfFormHelper(self, didSaveFlattenedTo: url) }
        return url
    }

    // MARK: - Signature

    /// Stamps a signature image onto the annotation field with the given name.
    ///
    /// The image is rendered as a stamp annotation that replaces the placeholder
    /// signature widget, preserving the same bounds and page location.
    ///
    /// - Parameters:
    ///   - image: The signature `UIImage` captured from a canvas.
    ///   - fieldName: The name of the signature field to stamp onto.
    public func addSignatureImage(_ image: UIImage, toFieldNamed fieldName: String) throws {
        guard let document = currentDocument else {
            throw PDFFormHelperError.documentNotLoaded
        }

        var targetPage: PDFPage?
        var targetAnnotation: PDFAnnotation?

        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex) else { continue }
            if let annotation = page.annotations.first(where: { $0.fieldName == fieldName }) {
                targetPage = page
                targetAnnotation = annotation
                break
            }
        }

        guard let page = targetPage, let annotation = targetAnnotation else {
            throw PDFFormHelperError.fieldNotFound(name: fieldName)
        }

        let normalized = image.normalizedImage()
        guard normalized.cgImage != nil else {
            throw PDFFormHelperError.signatureStampFailed
        }

        let signatureBounds = annotation.bounds
        page.removeAnnotation(annotation)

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
               annotation.type == "Stamp" || annotation is ImageStampAnnotation || annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/PDFFormHelperSignatureData")) != nil {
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
            throw PDFFormHelperError.invalidFileURL
        }
        try fileManager.removeItem(at: url)

        if lastDraftURL == url {
            lastDraftURL = nil
        }
    }

    /// Deletes all drafts from the drafts directory.
    ///
    /// - Parameter fileManager: File manager instance (default: `.default`).
    public func deleteAllDrafts(fileManager: FileManager = .default) throws {
        let drafts = listDrafts(fileManager: fileManager)
        for draft in drafts {
            try fileManager.removeItem(at: draft)
        }
        lastDraftURL = nil
    }

    // MARK: - Utilities

    /// Returns the raw `Data` of the current document, or `nil` if not loaded.
    public func currentDocumentData() -> Data? {
        currentDocument?.dataRepresentation()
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
            throw PDFFormHelperError.documentNotLoaded
        }
        guard index >= 0, index < document.pageCount else {
            throw PDFFormHelperError.pageOutOfRange(index: index, totalPages: document.pageCount)
        }
        guard let page = document.page(at: index) else {
            throw PDFFormHelperError.pageOutOfRange(index: index, totalPages: document.pageCount)
        }
        return page
    }

    /// Determines whether an annotation is an interactive form field or a signature stamp.
    func isFormField(_ annotation: PDFAnnotation) -> Bool {
        if annotation is ImageStampAnnotation {
            return true
        }
        if annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/PDFFormHelperSignatureData")) != nil {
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
                   let data = annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/PDFFormHelperSignatureData")) as? Data,
                   let image = UIImage(data: data),
                   let fieldName = annotation.fieldName {
                    let stamp = ImageStampAnnotation(bounds: annotation.bounds, image: image, fieldName: fieldName)
                    page.removeAnnotation(annotation)
                    page.addAnnotation(stamp)
                }
            }
        }
    }

    /// Factory method — creates a `PDFAnnotation` for the specified field type.
    func createAnnotation(
        type: PDFFormFieldType,
        bounds: CGRect,
        name: String,
        defaultValue: String?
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
                let lower = defaultValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let isOn = ["true", "1", "yes", "on", "y"].contains(lower)
                annotation.buttonWidgetState = isOn ? .onState : .offState
                annotation.widgetStringValue = isOn ? "Yes" : "Off"
            }

        case .radioButton(let stateValue):
            annotation.widgetFieldType = .button
            annotation.widgetControlType = .radioButtonControl
            annotation.buttonWidgetStateString = stateValue
            if let defaultValue {
                let lower = defaultValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let isOn = (defaultValue == stateValue) || ["true", "1", "yes", "on"].contains(lower)
                annotation.buttonWidgetState = isOn ? .onState : .offState
                annotation.widgetStringValue = isOn ? stateValue : "Off"
            }

        case .choice(let options):
            annotation.widgetFieldType = .choice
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
                let helperError = PDFFormHelperError.draftSaveFailed(underlyingError: error)
                notifyDelegate { $0.pdfFormHelper(self, didFailWithError: helperError) }
                throw helperError
            }
        }

        let timestamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        let fileName = "draft_\(timestamp).pdf"
        return draftsDir.appendingPathComponent(fileName)
    }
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
            setValue(pngData, forAnnotationKey: PDFAnnotationKey(rawValue: "/PDFFormHelperSignatureData"))
        }
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        if let data = value(forAnnotationKey: PDFAnnotationKey(rawValue: "/PDFFormHelperSignatureData")) as? Data,
           let restored = UIImage(data: data) {
            self.stampImage = restored.normalizedImage()
        }
    }

    // MARK: - Drawing

    override open func draw(with box: PDFDisplayBox, in context: CGContext) {
        super.draw(with: box, in: context)

        if stampImage == nil,
           let data = value(forAnnotationKey: PDFAnnotationKey(rawValue: "/PDFFormHelperSignatureData")) as? Data,
           let restored = UIImage(data: data) {
            self.stampImage = restored.normalizedImage()
        }

        guard let image = stampImage, let cgImage = image.cgImage else { return }

        context.saveGState()
        // PDF coordinates have origin at bottom-left with Y pointing up.
        // UIKit images expect top-left origin with Y pointing down.
        // We translate to the annotation frame's top-left in PDF space and flip Y.
        context.translateBy(x: bounds.origin.x, y: bounds.origin.y + bounds.height)
        context.scaleBy(x: 1.0, y: -1.0)
        let drawingRect = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height)
        context.draw(cgImage, in: drawingRect)
        context.restoreGState()
    }
}

// MARK: - UIImage Normalization Extension

public extension UIImage {
    /// Returns an image normalized to `.up` orientation so drawing cgImage or raw bytes preserves visual orientation.
    func normalizedImage() -> UIImage {
        if imageOrientation == .up {
            return self
        }
        UIGraphicsBeginImageContextWithOptions(size, false, scale)
        draw(in: CGRect(origin: .zero, size: size))
        let normalized = UIGraphicsGetImageFromCurrentImageContext() ?? self
        UIGraphicsEndImageContext()
        return normalized
    }
}
