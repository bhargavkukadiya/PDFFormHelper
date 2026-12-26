# PDFFormHelper

[![Swift](https://img.shields.io/badge/Swift-5.9%20%7C%206.0-orange.svg?style=flat-square)](https://swift.org)
[![Platform](https://img.shields.io/badge/Platform-iOS%2015.0%2B-blue.svg?style=flat-square)](https://developer.apple.com/ios/)
[![License](https://img.shields.io/badge/License-MIT-green.svg?style=flat-square)](LICENSE)

A **PDFKit** utility for iOS to create, fill, stamp signature images on, save, and flatten PDF AcroForms. Main-actor isolated, Swift 6 ready.

---

## 📑 Table of Contents

- [✨ Features](#-features)
- [📋 Requirements](#-requirements)
- [📦 Installation](#-installation)
  - [Swift Package Manager (SPM)](#swift-package-manager-spm)
  - [Manual](#manual)
- [🚀 Quick Start (UIKit)](#-quick-start-uikit)
  - [1. Load a PDF Document](#1-load-a-pdf-document)
  - [2. Preview in a PDFView](#2-preview-in-a-pdfview)
  - [3. Add Form Fields](#3-add-form-fields)
  - [4. Query and Update Form Values](#4-query-and-update-form-values)
  - [5. Stamp a Signature Image](#5-stamp-a-signature-image)
  - [6. Save Drafts vs. Export Flattened PDF](#6-save-drafts-vs-export-flattened-pdf)
  - [7. Delegate Lifecycle Callbacks](#7-delegate-lifecycle-callbacks)
- [📱 SwiftUI Integration](#-swiftui-integration)
- [📐 PDF Coordinates & Field Geometry](#-pdf-coordinates--field-geometry)
- [🛠️ API Reference](#️-api-reference)
- [⚠️ Error Handling](#️-error-handling)
- [⬆️ Upgrading from 1.x to 2.0](#️-upgrading-from-1x-to-20)
- [🧪 Running Unit Tests](#-running-unit-tests)
- [🤝 Contributing](#-contributing)
- [📄 License](#-license)

---

## ✨ Features

- 📄 **AcroField Management**: Create, query, update, and remove interactive PDF form fields:
  - Single-line & Multiline Text fields
  - Checkboxes (with proper `PDFWidgetControlType.checkBoxControl` state)
  - Radio button groups sharing common field names with individual state values
  - Choice / Dropdown fields
  - Signature fields
- ✍️ **Signature Stamping & Draft Persistence**: Stamp `UIImage` signatures with orientation-safe rendering (`ImageStampAnnotation`), preserved across draft save and reopen workflows.
- 💾 **Draft Persistence**: Save editable PDF drafts with form annotations preserved, list saved drafts, and reopen previous sessions.
- 🖨️ **Rotation-Aware PDF Flattening**: Export non-editable, flattened PDFs with field values, signatures, and page rotations (0°, 90°, 180°, 270°) baked directly into the document content.
- ⚡ **Thread Safety**: Fully isolated to `@MainActor` to prevent race conditions between PDFKit, UIKit rendering, and background tasks.
- 🧩 **Protocol Abstraction**: Conforms to `PDFFormHelperProtocol` for clean dependency injection and mockability in unit tests. `PDFFormHelper()` creates an independent instance, which a mock can also pass to delegate callbacks.
- 📡 **Delegate Callbacks**: Comprehensive lifecycle events via `PDFFormHelperDelegate`.

---

## 📋 Requirements

- **iOS**: 15.0+
- **Swift**: 5.9+ / Swift 6
- **Xcode**: 15.0+
- **Frameworks**: `UIKit`, `PDFKit`, `Foundation`

---

## 📦 Installation

### Swift Package Manager (SPM)

Add `PDFFormHelper` to your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/bhargavkukadiya/PDFFormHelper.git", from: "2.0.0")
]
```

Or in Xcode:
1. Navigate to **File** > **Add Package Dependencies...**
2. Enter `https://github.com/bhargavkukadiya/PDFFormHelper.git` into the search bar.
3. Select your dependency rule and click **Add Package**.

### Manual

Drag and drop both Swift files from `Sources/PDFFormHelper` into your Xcode project. If your app has no privacy manifest yet, add `PrivacyInfo.xcprivacy` too; otherwise copy its file timestamp entry into yours.

---

## 🚀 Quick Start (UIKit)

### 1. Load a PDF Document

`PDFFormHelper` supports loading from local URLs, raw `Data`, app bundles, or remote endpoints:

```swift
import PDFFormHelper
import PDFKit

// From local file URL
let document = try PDFFormHelper.shared.loadDocument(from: fileURL)

// From app bundle
let document = try PDFFormHelper.shared.loadBundledDocument(named: "ApplicationForm")

// From raw Data
let document = try PDFFormHelper.shared.loadDocument(from: pdfData)

// Password-protected PDF (also for Data, app bundles and downloads)
let document = try PDFFormHelper.shared.loadDocument(from: fileURL, password: "secret")

// Download from remote URL (async)
let document = try await PDFFormHelper.shared.downloadDocument(from: remoteURL)
```

A download is discarded with `.downloadSuperseded` if you open, request or close another document before it finishes.

---

### 2. Preview in a `PDFView`

```swift
let pdfView = try PDFFormHelper.shared.previewView(
    displayMode: .singlePageContinuous,
    autoScales: true
)
view.addSubview(pdfView)
pdfView.frame = view.bounds
```

---

### 3. Add Form Fields

```swift
let helper = PDFFormHelper.shared

// Single-line text field
try helper.addField(
    named: "fullName",
    type: .text,
    bounds: CGRect(x: 50, y: 600, width: 250, height: 30),
    onPage: 0,
    defaultValue: "Jane Doe"
)

// Multiline text area (e.g. notes, address)
try helper.addField(
    named: "comments",
    type: .text(isMultiline: true),
    bounds: CGRect(x: 50, y: 500, width: 300, height: 80),
    onPage: 0,
    defaultValue: "Notes line 1\nNotes line 2"
)

// Checkbox
try helper.addField(
    named: "agreeToTerms",
    type: .checkbox,
    bounds: CGRect(x: 50, y: 450, width: 20, height: 20),
    onPage: 0,
    defaultValue: "true"
)

// Radio Button Group (Grouped by common fieldName "paymentMethod")
try helper.addField(
    named: "paymentMethod",
    type: .radioButton(stateValue: "CreditCard"),
    bounds: CGRect(x: 50, y: 400, width: 20, height: 20),
    onPage: 0,
    defaultValue: "CreditCard"
)
try helper.addField(
    named: "paymentMethod",
    type: .radioButton(stateValue: "PayPal"),
    bounds: CGRect(x: 100, y: 400, width: 20, height: 20),
    onPage: 0,
    defaultValue: "Off"
)

// Choice / Dropdown
try helper.addField(
    named: "country",
    type: .choice(options: ["United States", "Canada", "United Kingdom", "Germany"]),
    bounds: CGRect(x: 50, y: 350, width: 200, height: 30),
    onPage: 0,
    defaultValue: "United States"
)

// Signature Field
try helper.addField(
    named: "applicantSignature",
    type: .signature,
    bounds: CGRect(x: 50, y: 250, width: 200, height: 60),
    onPage: 0
)
```

---

### 4. Query and Update Form Values

```swift
// Read all values as a dictionary [FieldName: Value]
let values = try helper.allFieldValues()
print("Full Name:", values["fullName"] ?? "")

// Read all field names
let fieldNames = try helper.allFieldNames()

// Update single field (or select a radio button option)
try helper.updateFieldValue(named: "paymentMethod", value: "PayPal")

// Batch update multiple fields
let missingFields = try helper.updateFieldValues([
    "fullName": "Alice Johnson",
    "agreeToTerms": "true",
    "country": "Canada"
])

// Move a field, or one button of a radio group
try helper.updateFieldBounds(named: "fullName", newBounds: CGRect(x: 50, y: 650, width: 250, height: 30))
try helper.updateFieldBounds(named: "paymentMethod", stateValue: "PayPal", newBounds: CGRect(x: 150, y: 400, width: 20, height: 20))

// Move the second of several fields with the same name
try helper.updateFieldBounds(named: "initials", occurrence: 1, newBounds: CGRect(x: 400, y: 60, width: 60, height: 20))
```

Radio groups and dropdowns only accept their own options and throw `.invalidFieldValue` for anything else. Pass an empty string to clear them. A ticked checkbox reads back as its on-state name, which is `"Yes"` for checkboxes made with this library.

---

### 5. Stamp a Signature Image

Apply a signature captured from a drawing canvas or `PKCanvasView`. It is scaled to fit the field without being stretched, and is upright for the reader even on rotated pages:

```swift
let signatureImage: UIImage = ... // Signature image from canvas

try helper.addSignatureImage(signatureImage, toFieldNamed: "applicantSignature")

// Check if signature is applied
if helper.isSignatureApplied(toFieldNamed: "applicantSignature") {
    print("Signature stamped successfully!")
}
```

---

### 6. Save Drafts vs. Export Flattened PDF

#### Save Editable Draft (Fields and signatures preserved across reload):
```swift
// Save draft to default drafts directory or custom URL
let draftURL = try helper.saveDraft()

// Later: Reopen the saved draft
let reopenedDocument = try helper.reopenLastDraft()

// List all drafts
let drafts = helper.listDrafts()

// Delete a draft
try helper.deleteDraft(at: draftURL)
```

Saved drafts list their fields in the document's `/AcroForm`, and each radio group is one field, so other PDF software can read them. In password-protected drafts, radio buttons are still saved as separate fields. This library reads their selection correctly, but other software may not. Fields you remove are erased from the saved file together with their values.

A draft of a PDF you opened with a password needs the same password to open. PDFKit cannot write AES-256, so drafts of such files are protected with weaker 128-bit RC4 encryption, and only the password you opened the file with works on them. `saveFlattened(to:)` always writes a new PDF without a password.

#### Export Final Flattened PDF (Fields baked into page with rotation support):
```swift
let finalExportURL = documentsDirectory.appendingPathComponent("Final_Signed_Document.pdf")
try helper.saveFlattened(to: finalExportURL)
```

---

### 7. Delegate Lifecycle Callbacks

Conform to `PDFFormHelperDelegate` to observe events:

```swift
final class FormViewController: UIViewController, PDFFormHelperDelegate {

    override func viewDidLoad() {
        super.viewDidLoad()
        PDFFormHelper.shared.delegate = self
    }

    func pdfFormHelper(_ helper: PDFFormHelper, didLoadDocument document: PDFDocument) {
        print("Document loaded: \(document.pageCount) pages")
    }

    func pdfFormHelper(_ helper: PDFFormHelper, didSaveDraftTo url: URL) {
        print("Draft saved to: \(url.path)")
    }

    func pdfFormHelper(_ helper: PDFFormHelper, didSaveFlattenedTo url: URL) {
        print("Flattened PDF exported to: \(url.path)")
    }

    func pdfFormHelper(_ helper: PDFFormHelper, didUpdateFieldNamed name: String) {
        print("Field updated: \(name)")
    }

    func pdfFormHelper(_ helper: PDFFormHelper, didFailWithError error: PDFFormHelperError) {
        print("PDF operation failed: \(error.localizedDescription)")
    }
}
```

---

## 📱 SwiftUI Integration

You can easily embed `PDFFormHelper` in a SwiftUI application using `UIViewRepresentable`:

```swift
import SwiftUI
import PDFKit
import PDFFormHelper

struct PDFKitRepresentedView: UIViewRepresentable {
    let document: PDFDocument

    func makeUIView(context: Context) -> PDFView {
        let pdfView = PDFView()
        pdfView.document = document
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        return pdfView
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        uiView.document = document
    }
}

struct PDFFormScreen: View {
    @State private var document: PDFDocument?
    @State private var errorMessage: String?

    var body: some View {
        VStack {
            if let document {
                PDFKitRepresentedView(document: document)
            } else if let errorMessage {
                Text(errorMessage)
            } else {
                ProgressView("Loading PDF...")
            }
        }
        .task {
            do {
                document = try PDFFormHelper.shared.loadBundledDocument(named: "SampleForm")
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
```

---

## 📐 PDF Coordinates & Field Geometry

PDFKit uses standard PDF page coordinate geometry:
- **Origin `(0, 0)`**: Bottom-left corner of the page.
- **X-axis**: Extends rightward.
- **Y-axis**: Extends upward (contrary to UIKit's top-left origin).
- **Units**: Points (`1 point = 1/72 inch`). A standard US Letter page is `612 × 792` points.

> [!TIP]
> When adding fields near the top of a standard US Letter page (height 792 pt), use Y-coordinates between `600` and `750`. Signature images take the page's crop box and rotation into account automatically.

---

## 🛠️ API Reference

| Method / Property | Description |
| :--- | :--- |
| `loadDocument(from:)` | Loads a PDF from a local file URL or raw `Data`. |
| `loadDocument(from:password:)` | Loads a password-protected PDF. |
| `loadBundledDocument(..., password:)` | Loads a password-protected PDF bundled within the app. |
| `downloadDocument(from:password:)` | Downloads and loads a password-protected PDF. |
| `loadBundledDocument(...)` | Loads a PDF bundled within the app. |
| `downloadDocument(from:)` | Asynchronously downloads and loads a remote PDF. |
| `unloadDocument()` | Unloads the active document and resets state. |
| `previewView(...)` | Returns a configured `PDFView` displaying the document. |
| `allFields()` | Returns all form field `PDFAnnotation`s in the document. |
| `fields(onPage:)` | Returns form fields on a specific zero-based page index. |
| `field(named:)` | Finds an annotation by its unique field name. |
| `allFieldNames()` | Returns an array of all unique field names. |
| `allFieldValues()` | Returns a dictionary mapping all field names to string values. |
| `addField(...)` | Adds a new form field to the specified page. |
| `removeField(named:)` | Removes a field (or all radio buttons in a group) by name. |
| `removeAllFields()` | Removes all form fields across all pages. |
| `updateFieldValue(...)` | Updates the string value or radio selection of a named field. |
| `updateFieldBounds(named:newBounds:)` | Updates the `CGRect` bounding box of a named field. |
| `updateFieldBounds(named:stateValue:newBounds:)` | Updates the bounding box of one button in a radio group. |
| `updateFieldBounds(named:occurrence:newBounds:)` | Updates the bounding box of one of several fields with the same name. |
| `renameRadioButtons(named:stateValues:)` | Gives the buttons of a radio group new state values. |
| `updateFieldValues(...)` | Batch-updates multiple fields; returns missing names. |
| `saveDraft(to:)` | Saves an editable PDF draft preserving form fields and signatures. |
| `reopenLastDraft()` | Reopens the most recently saved draft. |
| `saveFlattened(to:)` | Renders a flattened, non-editable PDF with full rotation support. |
| `addSignatureImage(...)` | Replaces a signature widget with an image stamp annotation. |
| `currentDocumentData()` | Returns the current document as `Data`, the way `saveDraft` would write it. |
| `isSignatureApplied(...)` | Returns `true` if a field has been stamped with a signature. |
| `listDrafts()` | Returns all saved draft URLs sorted by modification date. |
| `deleteDraft(at:)` | Deletes a specific draft file. |
| `deleteAllDrafts()` | Deletes all saved drafts in the drafts directory. |
| `debugPrintFields()` | Logs all form field names, types, and values to the console. |

---

## ⚠️ Error Handling

`PDFFormHelperError` provides descriptive errors for common failure scenarios:

- `.documentNotLoaded` — Attempted operation without a loaded document.
- `.pageOutOfRange(index, totalPages)` — Requested page index is invalid.
- `.fieldNotFound(name)` — Named form field does not exist.
- `.duplicateFieldName(name)` — A field with that name already exists.
- `.noDraftAvailable` — Attempted `reopenLastDraft()` when no draft was saved.
- `.invalidFileURL` — Given file URL is unreachable or not a valid PDF.
- `.documentLocked` — The PDF needs a password, or the given one is wrong.
- `.downloadFailed(underlyingError)` — The network request failed or the server returned an error.
- `.downloadSuperseded` — Another document was opened, requested or closed during the download.
- `.invalidFieldValue(name, value)` — A radio group or dropdown has no such option.
- `.ambiguousFieldName(name)` — Several fields share the name; pass a `stateValue` or an `occurrence` to move one.
- `.stateValueCountMismatch(name, buttonCount)` — `renameRadioButtons` needs exactly one value per button.
- `.notASignatureField(name)` — Tried to sign a field of another kind.
- `.changesNotAllowed` — The PDF's permissions forbid adding, signing or removing fields. Filling in existing fields may still be allowed.
- `.signatureStampFailed` — The signature image is invalid or missing `cgImage`.
- `.draftSaveFailed(underlyingError)` — Failed writing draft to disk.
- `.draftDeleteFailed(underlyingError)` — Failed deleting a draft from disk.
- `.flattenedSaveFailed(underlyingError)` — Failed rendering or writing flattened PDF.

---

## ⬆️ Upgrading from 1.x to 2.0

Most apps only need to handle a few new errors. These calls behave differently:

- **Errors**: `PDFFormHelperError` has new cases, so a `switch` without `default` needs updating. Every failure now also reaches the delegate's `didFailWithError`.
- **Password-protected PDFs**: loading one without its password throws `.documentLocked`. Pass the password to `loadDocument(from:password:)` instead of unlocking the returned document yourself.
- **Downloads**: failures throw `.downloadFailed` instead of `.invalidFileURL` or a raw `URLError`. A download overtaken by another document throws `.downloadSuperseded`.
- **Radio groups and dropdowns**: a value that is not among the options throws `.invalidFieldValue`. `updateFieldValues(_:)` then changes nothing at all.
- **Choice fields**: new ones are dropdowns instead of scrolling lists.
- **Checkboxes**: a ticked checkbox from another tool reads back as its own on-state name instead of `"Yes"`.
- **Moving fields**: `updateFieldBounds(named:newBounds:)` throws `.ambiguousFieldName` if several fields share the name. Add a `stateValue` or an `occurrence`.
- **Signatures**: only signature fields can be signed; others throw `.notASignatureField`. Images keep their proportions and are no longer upside down, so remove any workaround that flips them.
- **Restricted PDFs**: adding, signing or removing fields throws `.changesNotAllowed` if the PDF's permissions forbid it. Before, the call did nothing.
- **Mocks**: types that conform to `PDFFormHelperProtocol` still compile, because the new requirements have default implementations.

### Drafts saved by 1.x

Version 1.x did not save the state values of radio buttons, so every button in such a draft is called `"Yes"` and choosing an option throws `.invalidFieldValue`. Repair each group once after loading the draft, listing the values in the order of `allFields()`. The selection is kept:

```swift
try helper.renameRadioButtons(named: "paymentMethod", stateValues: ["CreditCard", "PayPal"])
```

---

## 🧪 Running Unit Tests

Run the test suite using `xcodebuild` targeting any iOS Simulator:

```bash
xcodebuild test \
  -scheme PDFFormHelper \
  -destination 'platform=iOS Simulator,name=iPhone 17'
```

---

## 🤝 Contributing

Contributions are welcome! If you find a bug or have a feature suggestion:
1. Fork the repository.
2. Create a feature branch (`git checkout -b feature/AmazingFeature`).
3. Commit your changes (`git commit -m 'Add some AmazingFeature'`).
4. Push to the branch (`git push origin feature/AmazingFeature`).
5. Open a Pull Request.

---

## 📄 License

Distributed under the MIT License. See [LICENSE](LICENSE) for details.
