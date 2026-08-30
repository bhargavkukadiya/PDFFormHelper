import XCTest
import UIKit
import PDFKit
#if canImport(PDFFormHelper)
@testable import PDFFormHelper
#endif

@MainActor
final class PDFFormHelperTests: XCTestCase {

    var helper: PDFFormHelper!
    var tempDirectory: URL!

    override func setUp() async throws {
        try await super.setUp()
        helper = PDFFormHelper.shared
        helper.unloadDocument()
        tempDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        helper.unloadDocument()
        try? FileManager.default.removeItem(at: tempDirectory)
        try await super.tearDown()
    }

    // MARK: - Helpers

    private func createTestPDFData(pageRotations: [Int] = [0, 90, 180, 270]) -> Data {
        let pdfData = NSMutableData()
        guard let consumer = CGDataConsumer(data: pdfData as CFMutableData) else { return Data() }
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else { return Data() }

        for (index, rotation) in pageRotations.enumerated() {
            context.beginPage(mediaBox: &mediaBox)
            let text = "Test Page \(index + 1) Rotation \(rotation)"
            let attr = [NSAttributedString.Key.font: UIFont.boldSystemFont(ofSize: 18)]
            let attrStr = NSAttributedString(string: text, attributes: attr)
            let line = CTLineCreateWithAttributedString(attrStr)
            context.textPosition = CGPoint(x: 50, y: 700)
            CTLineDraw(line, context)
            context.endPage()
        }
        context.closePDF()

        let document = PDFDocument(data: pdfData as Data)!
        for (index, rotation) in pageRotations.enumerated() {
            document.page(at: index)?.rotation = rotation
        }
        return document.dataRepresentation()!
    }

    private func createOrientedImage(orientation: UIImage.Orientation) -> UIImage {
        let size = CGSize(width: 100, height: 50)
        UIGraphicsBeginImageContextWithOptions(size, true, 1.0)
        UIColor.white.setFill()
        UIRectFill(CGRect(origin: .zero, size: size))
        UIColor.red.setStroke()
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 10, y: 10))
        path.addLine(to: CGPoint(x: 90, y: 40))
        path.stroke()
        let baseImage = UIGraphicsGetImageFromCurrentImageContext()!
        UIGraphicsEndImageContext()

        return UIImage(cgImage: baseImage.cgImage!, scale: 1.0, orientation: orientation)
    }

    // MARK: - Tests

    func testDocumentLoadingAndUnloading() throws {
        let pdfData = createTestPDFData(pageRotations: [0])
        let doc = try helper.loadDocument(from: pdfData)
        XCTAssertTrue(helper.isDocumentLoaded)
        XCTAssertEqual(helper.pageCount, 1)
        XCTAssertEqual(doc.pageCount, 1)

        helper.unloadDocument()
        XCTAssertFalse(helper.isDocumentLoaded)
        XCTAssertEqual(helper.pageCount, 0)
    }

    func testWidgetQueryAndUpdate() throws {
        let pdfData = createTestPDFData(pageRotations: [0])
        try helper.loadDocument(from: pdfData)

        try helper.addField(
            named: "firstName",
            type: .text,
            bounds: CGRect(x: 50, y: 600, width: 200, height: 30),
            onPage: 0,
            defaultValue: "Alice"
        )

        let all = try helper.allFields()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all.first?.fieldName, "firstName")

        let names = try helper.allFieldNames()
        XCTAssertEqual(names, ["firstName"])

        let values = try helper.allFieldValues()
        XCTAssertEqual(values["firstName"], "Alice")
    }

    func testRadioButtonGroupsAndCheckboxRejection() throws {
        let pdfData = createTestPDFData(pageRotations: [0])
        try helper.loadDocument(from: pdfData)

        // Add 3 radio buttons to the same group "paymentMethod"
        try helper.addField(
            named: "paymentMethod",
            type: .radioButton(stateValue: "CreditCard"),
            bounds: CGRect(x: 50, y: 500, width: 20, height: 20),
            onPage: 0,
            defaultValue: "CreditCard"
        )

        try helper.addField(
            named: "paymentMethod",
            type: .radioButton(stateValue: "PayPal"),
            bounds: CGRect(x: 50, y: 450, width: 20, height: 20),
            onPage: 0,
            defaultValue: "Off"
        )

        try helper.addField(
            named: "paymentMethod",
            type: .radioButton(stateValue: "ApplePay"),
            bounds: CGRect(x: 50, y: 400, width: 20, height: 20),
            onPage: 0,
            defaultValue: "Off"
        )

        // Trying to add a checkbox with the same name "paymentMethod" MUST fail
        XCTAssertThrowsError(try helper.addField(
            named: "paymentMethod",
            type: .checkbox,
            bounds: CGRect(x: 50, y: 350, width: 20, height: 20),
            onPage: 0
        ))

        let names = try helper.allFieldNames()
        XCTAssertEqual(names, ["paymentMethod"])

        let values1 = try helper.allFieldValues()
        XCTAssertEqual(values1["paymentMethod"], "CreditCard")

        // Switch selection to ApplePay
        try helper.updateFieldValue(named: "paymentMethod", value: "ApplePay")
        let values2 = try helper.allFieldValues()
        XCTAssertEqual(values2["paymentMethod"], "ApplePay")
    }

    func testInvalidSignatureDoesNotDestroyField() throws {
        let pdfData = createTestPDFData(pageRotations: [0])
        try helper.loadDocument(from: pdfData)

        try helper.addField(
            named: "signatureField",
            type: .signature,
            bounds: CGRect(x: 50, y: 300, width: 150, height: 50),
            onPage: 0
        )

        XCTAssertFalse(helper.isSignatureApplied(toFieldNamed: "signatureField"))

        // Create an invalid/empty image with 0 size
        let invalidImage = UIImage()
        XCTAssertThrowsError(try helper.addSignatureImage(invalidImage, toFieldNamed: "signatureField"))

        // Original field must STILL exist on the page
        let field = try helper.field(named: "signatureField")
        XCTAssertNotNil(field)
        XCTAssertFalse(helper.isSignatureApplied(toFieldNamed: "signatureField"))
    }

    func testSignatureDraftPersistenceAndReopenAfterUnload() throws {
        let pdfData = createTestPDFData(pageRotations: [0])
        try helper.loadDocument(from: pdfData)

        try helper.addField(
            named: "signatureField",
            type: .signature,
            bounds: CGRect(x: 50, y: 300, width: 150, height: 50),
            onPage: 0
        )

        let sigImage = createOrientedImage(orientation: .right)
        try helper.addSignatureImage(sigImage, toFieldNamed: "signatureField")
        XCTAssertTrue(helper.isSignatureApplied(toFieldNamed: "signatureField"))

        // Save Draft
        let draftURL = tempDirectory.appendingPathComponent("draft_with_sig.pdf")
        try helper.saveDraft(to: draftURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: draftURL.path))

        // Explicitly Unload
        helper.unloadDocument()
        XCTAssertFalse(helper.isDocumentLoaded)

        // Reopen last draft MUST succeed even after unload
        let reopened = try helper.reopenLastDraft()
        XCTAssertTrue(helper.isDocumentLoaded)
        XCTAssertEqual(reopened.pageCount, 1)

        // Signature must still be recognized and applied
        XCTAssertTrue(helper.isSignatureApplied(toFieldNamed: "signatureField"))

        // Flattening the reopened draft must succeed
        let flattenedURL = tempDirectory.appendingPathComponent("flattened_from_reopened_draft.pdf")
        try helper.saveFlattened(to: flattenedURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: flattenedURL.path))

        let flatDoc = PDFDocument(url: flattenedURL)
        XCTAssertNotNil(flatDoc)
        XCTAssertEqual(flatDoc?.pageCount, 1)
    }

    func testFlatteningWithMultiPageRotations() throws {
        // Document with 0, 90, 180, 270 degree pages
        let pdfData = createTestPDFData(pageRotations: [0, 90, 180, 270])
        try helper.loadDocument(from: pdfData)
        XCTAssertEqual(helper.pageCount, 4)

        try helper.addField(
            named: "page1Field",
            type: .text,
            bounds: CGRect(x: 50, y: 600, width: 200, height: 30),
            onPage: 0,
            defaultValue: "Page 1 Value"
        )

        try helper.addField(
            named: "page2Field",
            type: .text,
            bounds: CGRect(x: 50, y: 600, width: 200, height: 30),
            onPage: 1,
            defaultValue: "Page 2 Value"
        )

        let flattenedURL = tempDirectory.appendingPathComponent("flattened_rotated.pdf")
        try helper.saveFlattened(to: flattenedURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: flattenedURL.path))

        let flatDoc = PDFDocument(url: flattenedURL)
        XCTAssertNotNil(flatDoc)
        guard let flatDoc else { return }
        XCTAssertEqual(flatDoc.pageCount, 4)

        // Verify that flattened document contains no remaining interactive widget annotations
        for pageIndex in 0..<flatDoc.pageCount {
            guard let page = flatDoc.page(at: pageIndex) else { continue }
            let interactiveAnnotations = page.annotations.filter { $0.fieldName != nil }
            XCTAssertTrue(interactiveAnnotations.isEmpty, "Page \(pageIndex) should not contain interactive widget annotations after flattening")

            // Verify page renders non-empty image representation
            let pageRect = page.bounds(for: .cropBox)
            XCTAssertGreaterThan(pageRect.width, 0)
            XCTAssertGreaterThan(pageRect.height, 0)

            UIGraphicsBeginImageContextWithOptions(pageRect.size, true, 1.0)
            guard let ctx = UIGraphicsGetCurrentContext() else {
                XCTFail("Could not obtain graphics context")
                continue
            }
            page.draw(with: .cropBox, to: ctx)
            let renderedImage = UIGraphicsGetImageFromCurrentImageContext()
            UIGraphicsEndImageContext()

            XCTAssertNotNil(renderedImage)
            XCTAssertGreaterThan(renderedImage?.size.width ?? 0, 0)
        }
    }

    func testBatchUpdateAndMultilineFields() throws {
        let pdfData = createTestPDFData(pageRotations: [0])
        try helper.loadDocument(from: pdfData)

        try helper.addField(
            named: "notes",
            type: .text(isMultiline: true),
            bounds: CGRect(x: 50, y: 500, width: 300, height: 100),
            onPage: 0,
            defaultValue: "Line 1\nLine 2"
        )

        try helper.addField(
            named: "agree",
            type: .checkbox,
            bounds: CGRect(x: 50, y: 400, width: 20, height: 20),
            onPage: 0,
            defaultValue: "false"
        )

        let missing = try helper.updateFieldValues([
            "notes": "Updated Line 1\nUpdated Line 2",
            "agree": "true",
            "unknown": "value"
        ])

        XCTAssertEqual(missing, ["unknown"])

        let values = try helper.allFieldValues()
        XCTAssertEqual(values["notes"], "Updated Line 1\nUpdated Line 2")
        XCTAssertEqual(values["agree"], "Yes")
    }

    func testOrdinaryStampNotTreatedAsFormField() throws {
        let pdfData = createTestPDFData(pageRotations: [0])
        let doc = try helper.loadDocument(from: pdfData)
        let page = doc.page(at: 0)!

        // Add an ordinary non-signature stamp (e.g. "CONFIDENTIAL")
        let stamp = PDFAnnotation(bounds: CGRect(x: 100, y: 100, width: 100, height: 30), forType: .stamp, withProperties: nil)
        page.addAnnotation(stamp)

        // Ordinary stamp should NOT be listed in allFields()
        let fields = try helper.allFields()
        XCTAssertTrue(fields.isEmpty, "Ordinary stamp annotations should not be treated as form fields")

        // Add a form field
        try helper.addField(named: "testText", type: .text, bounds: CGRect(x: 50, y: 50, width: 100, height: 20), onPage: 0)
        XCTAssertEqual(try helper.allFields().count, 1)

        // removeAllFields() should remove the form field but preserve the ordinary stamp
        try helper.removeAllFields()
        XCTAssertEqual(page.annotations.count, 1, "Ordinary stamp should be preserved after removeAllFields()")
        XCTAssertEqual(page.annotations.first, stamp)
    }
}
