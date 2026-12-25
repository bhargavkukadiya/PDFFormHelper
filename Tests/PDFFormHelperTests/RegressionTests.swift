import XCTest
import UIKit
import PDFKit
@testable import PDFFormHelper

@MainActor
class RegressionTestCase: XCTestCase {

    var helper: PDFFormHelper!
    var directory: URL!

    override func setUp() async throws {
        helper = PDFFormHelper()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat = 20, _ height: CGFloat = 20) -> CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }

    func flattened() throws -> Data {
        try Data(contentsOf: helper.saveFlattened(to: directory.appendingPathComponent("flat.pdf")))
    }

    func saveAndReopen() throws {
        try helper.saveDraft(to: directory.appendingPathComponent("draft.pdf"))
        helper.unloadDocument()
        try helper.reopenLastDraft()
    }

    func addRadioGroup(_ name: String = "pay", states: [String] = ["Card", "Cash"], selected: String? = "Card") throws {
        for (index, state) in states.enumerated() {
            try helper.addField(named: name, type: .radioButton(stateValue: state), bounds: rect(20 + 40 * CGFloat(index), 20), onPage: 0, defaultValue: state == selected ? state : "Off")
        }
    }

    func assertFails(_ expected: String, file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> Void) {
        XCTAssertThrowsError(try body(), file: file, line: line) { error in
            XCTAssertTrue("\(error)".hasPrefix(expected), "expected \(expected), got \(error)", file: file, line: line)
        }
    }
}

// MARK: - Flattened output and signatures

final class RenderingRegressionTests: RegressionTestCase {

    private func sign(bounds: CGRect, on pdf: Data = TestPDF.page(), image: UIImage = TestPDF.signature()) throws {
        try helper.loadDocument(from: pdf)
        try helper.addField(named: "sig", type: .signature, bounds: bounds, onPage: 0)
        try helper.addSignatureImage(image, toFieldNamed: "sig")
    }

    func testFlattenedSignatureIsUpright() throws {
        try sign(bounds: rect(50, 50, 100, 100))
        let page = TestPDF.render(try flattened())
        XCTAssertEqual(page[100, 125], TestPDF.red)
        XCTAssertEqual(page[100, 75], TestPDF.green)
    }

    func testDisplayedSignatureIsUpright() throws {
        try sign(bounds: rect(50, 50, 100, 100))
        let image = helper.currentDocument!.page(at: 0)!.thumbnail(of: CGSize(width: 200, height: 200), for: .cropBox).cgImage!
        let page = Bitmap(width: 200, height: 200) { $0.draw(image, in: CGRect(x: 0, y: 0, width: 200, height: 200)) }
        XCTAssertGreaterThan(page[100, 125][0], page[100, 125][1])
        XCTAssertGreaterThan(page[100, 75][1], page[100, 75][0])
    }

    func testReopenedSignatureIsUpright() throws {
        try sign(bounds: rect(50, 50, 100, 100))
        try saveAndReopen()
        let page = TestPDF.render(try flattened())
        XCTAssertEqual(page[100, 125], TestPDF.red)
        XCTAssertEqual(page[100, 75], TestPDF.green)
    }

    func testSignatureKeepsItsProportions() throws {
        try sign(bounds: rect(0, 0, 200, 60))
        let ink = TestPDF.render(try flattened()).inkBounds
        XCTAssertEqual(ink.minX, 70, accuracy: 1)
        XCTAssertEqual(ink.width, 60, accuracy: 2)
        XCTAssertEqual(ink.height, 60, accuracy: 2)
    }

    func testCoreImageSignatureIsAccepted() throws {
        let image = UIImage(ciImage: CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 10, height: 10)))
        try sign(bounds: rect(50, 50, 100, 100), image: image)
        let pixel = TestPDF.render(try flattened())[100, 100]
        XCTAssertGreaterThan(pixel[0], 200)
        XCTAssertLessThan(pixel[1], 80)
    }

    func testFlatteningKeepsWholeRotatedPage() throws {
        for (rotation, expected) in [(0, rect(10, 20, 80, 150)), (90, rect(20, 10, 150, 80)), (180, rect(10, 30, 80, 150)), (270, rect(30, 10, 150, 80))] {
            try helper.loadDocument(from: TestPDF.page(size: CGSize(width: 100, height: 200), fill: rect(10, 20, 80, 150), rotation: rotation))
            let page = TestPDF.render(try flattened())
            XCTAssertEqual([page.width, page.height], rotation % 180 == 0 ? [100, 200] : [200, 100], "rotation \(rotation)")
            XCTAssertEqual(page.inkBounds, expected, "rotation \(rotation)")
        }
    }

    func testFlatteningKeepsWholeCroppedPage() throws {
        for rotation in [0, 90] {
            try helper.loadDocument(from: TestPDF.page(fill: rect(60, 110, 80, 60), crop: rect(50, 100, 100, 80), rotation: rotation))
            let page = TestPDF.render(try flattened())
            XCTAssertEqual(page.inkBounds, rotation == 0 ? rect(10, 10, 80, 60) : rect(10, 10, 60, 80), "rotation \(rotation)")
        }
    }

    /// The signature must cover the same spot as page content would, and be upright for the reader.
    private func assertSignatureFollowsPage(_ render: () throws -> Bitmap, file: StaticString = #filePath, line: UInt = #line) throws {
        let field = rect(60, 110, 40, 40)
        for crop in [rect(0, 0, 200, 200), rect(50, 100, 100, 80)] {
            for rotation in [0, 90, 180, 270] {
                let label = "rotation \(rotation), crop \(crop.origin)"
                try helper.loadDocument(from: TestPDF.page(fill: field, crop: crop, rotation: rotation))
                let expected = TestPDF.render(try flattened()).inkBounds

                try sign(bounds: field, on: TestPDF.page(crop: crop, rotation: rotation))
                let page = try render()
                XCTAssertEqual(page.inkBounds, expected, label, file: file, line: line)
                guard page.inkBounds == expected else { continue }
                let (x, y) = (Int(expected.midX), Int(expected.midY))
                XCTAssertEqual(page[x, y + 10], TestPDF.red, label, file: file, line: line)
                XCTAssertEqual(page[x, y - 10], TestPDF.green, label, file: file, line: line)
            }
        }
    }

    func testSignatureUsesTheFieldAsTheReaderSeesItOnRotatedPage() throws {
        // 40 wide and 80 high on the page, which is 80 wide and 40 high once the page is turned.
        try sign(bounds: rect(60, 60, 40, 80), on: TestPDF.page(rotation: 90), image: TestPDF.signature(size: CGSize(width: 200, height: 100)))
        let ink = TestPDF.render(try flattened()).inkBounds
        XCTAssertEqual(ink.width, 80, accuracy: 2)
        XCTAssertEqual(ink.height, 40, accuracy: 2)
    }

    func testFlattenedSignatureFollowsCropAndRotation() throws {
        try assertSignatureFollowsPage { TestPDF.render(try flattened()) }
    }

    func testDisplayedSignatureFollowsCropAndRotation() throws {
        try assertSignatureFollowsPage {
            let page = helper.currentDocument!.page(at: 0)!
            let size = page.bounds(for: .cropBox).size
            let isSideways = page.rotation % 180 != 0
            let shown = isSideways ? CGSize(width: size.height, height: size.width) : size
            // Drawn at twice the size, the way a zoomed view would, then measured in page points.
            let zoomed = page.thumbnail(of: CGSize(width: shown.width * 2, height: shown.height * 2), for: .cropBox).cgImage!
            return Bitmap(width: Int(shown.width), height: Int(shown.height)) {
                $0.interpolationQuality = .none
                $0.draw(zoomed, in: CGRect(origin: .zero, size: shown))
            }
        }
    }

    func testSavedSignatureFollowsCropAndRotationInOtherReaders() throws {
        try assertSignatureFollowsPage {
            // Opened without the helper, PDFKit shows the appearance stored in the file.
            let page = PDFDocument(data: helper.currentDocumentData()!)!.page(at: 0)!
            let size = page.bounds(for: .cropBox).size
            let isSideways = page.rotation % 180 != 0
            return Bitmap(width: Int(isSideways ? size.height : size.width), height: Int(isSideways ? size.width : size.height)) {
                page.draw(with: .cropBox, to: $0)
            }
        }
    }
}

// MARK: - Fields

final class FieldRegressionTests: RegressionTestCase {

    override func setUp() async throws {
        try await super.setUp()
        try helper.loadDocument(from: TestPDF.page())
    }

    func testRadioGroupSurvivesReopening() throws {
        try addRadioGroup()
        try saveAndReopen()
        XCTAssertEqual(try helper.allFieldValues(), ["pay": "Card"])
        try helper.updateFieldValue(named: "pay", value: "Cash")
        XCTAssertEqual(try helper.allFieldValues(), ["pay": "Cash"])
        try saveAndReopen()
        XCTAssertEqual(try helper.allFieldValues(), ["pay": "Cash"])
        XCTAssertEqual(try helper.allFields().map(\.buttonWidgetStateString), ["Card", "Cash"])
    }

    func testUnselectedRadioGroupStaysUnselectedAfterReopening() throws {
        try addRadioGroup(selected: nil)
        try saveAndReopen()
        XCTAssertEqual(try helper.allFieldValues(), ["pay": ""])
    }

    func testThirdPartyButtonsSurviveUpdateAndReopening() throws {
        try helper.loadDocument(from: TestPDF.thirdPartyForm())
        try helper.updateFieldValue(named: "agree", value: "true")
        try helper.updateFieldValue(named: "pay", value: "Cash")
        try saveAndReopen()
        XCTAssertEqual(try helper.allFieldValues(), ["agree": "Accepted", "pay": "Cash"])
        XCTAssertEqual(try helper.field(named: "agree").buttonWidgetState, .onState)
    }

    func testUntouchedThirdPartyButtonsSurviveReopening() throws {
        try helper.loadDocument(from: TestPDF.thirdPartyForm())
        try saveAndReopen()
        XCTAssertEqual(try helper.allFieldValues(), ["agree": "Off", "pay": "Card"])
    }

    func testCheckboxUsesItsOwnOnState() throws {
        try helper.loadDocument(from: TestPDF.thirdPartyForm())
        for value in ["true", "Accepted"] {
            try helper.updateFieldValue(named: "agree", value: value)
            XCTAssertEqual(try helper.field(named: "agree").buttonWidgetState, .onState, value)
            XCTAssertEqual(try helper.allFieldValues()["agree"], "Accepted", value)
            try helper.updateFieldValue(named: "agree", value: "false")
            XCTAssertEqual(try helper.field(named: "agree").buttonWidgetState, .offState, value)
            XCTAssertEqual(try helper.allFieldValues()["agree"], "Off", value)
        }
    }

    func testUnknownRadioValueIsRejectedAndKeepsSelection() throws {
        try addRadioGroup()
        assertFails("invalidFieldValue") { try helper.updateFieldValue(named: "pay", value: "typo") }
        XCTAssertEqual(try helper.allFieldValues(), ["pay": "Card"])
        try helper.updateFieldValue(named: "pay", value: "")
        XCTAssertEqual(try helper.allFieldValues(), ["pay": ""])
    }

    func testBatchUpdateWithInvalidValueChangesNothing() throws {
        try addRadioGroup()
        try helper.addField(named: "name", type: .text, bounds: rect(20, 60), onPage: 0, defaultValue: "Alice")
        assertFails("invalidFieldValue") { try helper.updateFieldValues(["name": "Bob", "pay": "typo"]) }
        XCTAssertEqual(try helper.allFieldValues(), ["pay": "Card", "name": "Alice"])
    }

    func testChoiceRejectsValuesOutsideItsOptions() throws {
        assertFails("invalidFieldValue") {
            try helper.addField(named: "bad", type: .choice(options: ["A", "B"]), bounds: rect(20, 60), onPage: 0, defaultValue: "Z")
        }
        XCTAssertEqual(try helper.allFieldNames(), [])
        try helper.addField(named: "ok", type: .choice(options: ["A", "B"]), bounds: rect(20, 60), onPage: 0, defaultValue: "A")
        assertFails("invalidFieldValue") { try helper.updateFieldValue(named: "ok", value: "Z") }
        XCTAssertEqual(try helper.allFieldValues(), ["ok": "A"])
        try helper.updateFieldValue(named: "ok", value: "B")
        try helper.updateFieldValue(named: "ok", value: "")
        XCTAssertEqual(try helper.allFieldValues(), ["ok": ""])
    }

    func testEditableChoiceAcceptsCustomValue() throws {
        // Bit 18 marks a pop-up menu and bit 19 lets the person type their own value.
        try helper.loadDocument(from: TestPDF.raw([
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [4 0 R] >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Annots [4 0 R] >>",
            "<< /Type /Annot /Subtype /Widget /FT /Ch /Ff 393216 /T (city) /Opt [(A) (B)] /V (A) /Rect [20 20 80 40] /F 4 >>"
        ]))
        try helper.updateFieldValue(named: "city", value: "Elsewhere")
        XCTAssertEqual(try helper.allFieldValues(), ["city": "Elsewhere"])
    }

    func testChoiceIsADropdown() throws {
        try helper.addField(named: "country", type: .choice(options: ["A", "B"]), bounds: rect(20, 60), onPage: 0)
        XCTAssertFalse(try helper.field(named: "country").isListChoice)
        try saveAndReopen()
        XCTAssertFalse(try helper.field(named: "country").isListChoice)
    }

    func testOnlyOneRadioButtonStartsSelected() throws {
        for state in ["A", "B"] {
            try helper.addField(named: "group", type: .radioButton(stateValue: state), bounds: rect(20, 20), onPage: 0, defaultValue: state)
        }
        XCTAssertEqual(try helper.allFields().map(\.buttonWidgetState.rawValue), [0, 1])
        XCTAssertEqual(try helper.allFieldValues(), ["group": "B"])
    }

    func testGroupDefaultSelectsTheButtonWithThatName() throws {
        for (states, value) in [(["1", "2", "3"], "1"), (["3", "2", "1"], "1"), (["Yes", "No"], "Yes"), (["No", "Yes"], "yes")] {
            try helper.loadDocument(from: TestPDF.page())
            for (index, state) in states.enumerated() {
                try helper.addField(named: "g", type: .radioButton(stateValue: state), bounds: rect(20 + 40 * CGFloat(index), 20), onPage: 0, defaultValue: value)
            }
            XCTAssertEqual(try helper.allFieldValues()["g"]?.lowercased(), value.lowercased(), "\(states)")
        }
    }

    func testGeneralDefaultStillSelectsAButton() throws {
        try helper.addField(named: "g", type: .radioButton(stateValue: "Card"), bounds: rect(20, 20), onPage: 0, defaultValue: "true")
        XCTAssertEqual(try helper.allFieldValues(), ["g": "Card"])
    }

    func testRepeatedTextFieldCanBeMovedByOccurrence() throws {
        try helper.loadDocument(from: TestPDF.repeatedTextField())
        XCTAssertThrowsError(try helper.updateFieldBounds(named: "name", newBounds: rect(1, 1))) {
            XCTAssertTrue($0.localizedDescription.contains("occurrence"), $0.localizedDescription)
        }
        try helper.updateFieldBounds(named: "name", occurrence: 1, newBounds: rect(50, 150))
        XCTAssertEqual(try helper.allFields().map(\.bounds), [rect(20, 20, 100), rect(50, 150)])
        for occurrence in [-1, 2] {
            assertFails("fieldNotFound") { try helper.updateFieldBounds(named: "name", occurrence: occurrence, newBounds: rect(1, 1)) }
        }
    }

    func testBatchAcceptsAValueTheFieldAlreadyHas() throws {
        try helper.loadDocument(from: TestPDF.raw([
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [4 0 R] >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Annots [4 0 R] >>",
            "<< /Type /Annot /Subtype /Widget /FT /Ch /Ff 131072 /T (city) /Opt [(A) (B)] /V (Please select) /Rect [20 20 80 40] /F 4 >>"
        ]))
        try helper.addField(named: "name", type: .text, bounds: rect(20, 60), onPage: 0, defaultValue: "Alice")
        var values = try helper.allFieldValues()
        XCTAssertEqual(values["city"], "Please select")
        values["name"] = "Bob"
        try helper.updateFieldValues(values)
        XCTAssertEqual(try helper.allFieldValues(), ["city": "Please select", "name": "Bob"])
        assertFails("invalidFieldValue") { try helper.updateFieldValue(named: "city", value: "Elsewhere") }
    }

    func testRadioGroupFromVersion1CanBeRepaired() throws {
        try helper.loadDocument(from: TestPDF.draftFromVersion1(selected: "Card"))
        assertFails("invalidFieldValue") { try helper.updateFieldValue(named: "pay", value: "Cash") }
        assertFails("stateValueCountMismatch") { try helper.renameRadioButtons(named: "pay", stateValues: ["Card"]) }
        assertFails("fieldNotFound") { try helper.renameRadioButtons(named: "other", stateValues: ["Card", "Cash"]) }

        try helper.renameRadioButtons(named: "pay", stateValues: ["Card", "Cash"])
        XCTAssertEqual(try helper.allFieldValues(), ["pay": "Card"])
        try helper.updateFieldValue(named: "pay", value: "Cash")
        try saveAndReopen()
        XCTAssertEqual(try helper.allFieldValues(), ["pay": "Cash"])
        XCTAssertEqual(try helper.allFields().map(\.buttonWidgetStateString), ["Card", "Cash"])
    }

    func testRepairedGroupFromVersion1KeepsAnySelection() throws {
        for states in [["Card", "Cash"], ["Yes", "No"], ["No", "Yes"]] {
            for selected in states {
                try helper.loadDocument(from: TestPDF.draftFromVersion1(states: states, selected: selected))
                try helper.renameRadioButtons(named: "pay", stateValues: states)
                XCTAssertEqual(try helper.allFieldValues(), ["pay": selected], "\(states)")
                try saveAndReopen()
                XCTAssertEqual(try helper.allFieldValues(), ["pay": selected], "\(states)")
            }
        }
    }

    func testMovingRadioButtons() throws {
        try addRadioGroup()
        assertFails("ambiguousFieldName") { try helper.updateFieldBounds(named: "pay", newBounds: rect(150, 150)) }
        try helper.updateFieldBounds(named: "pay", stateValue: "Cash", newBounds: rect(150, 150))
        XCTAssertEqual(try helper.allFields().map(\.bounds), [rect(20, 20), rect(150, 150)])
        assertFails("fieldNotFound") { try helper.updateFieldBounds(named: "pay", stateValue: "Gold", newBounds: rect(1, 1)) }
    }

    func testMovingASingleFieldStillWorks() throws {
        try helper.addField(named: "name", type: .text, bounds: rect(20, 60), onPage: 0)
        try helper.updateFieldBounds(named: "name", newBounds: rect(70, 80))
        XCTAssertEqual(try helper.field(named: "name").bounds, rect(70, 80))
    }

    func testSigningATextFieldIsRejected() throws {
        try helper.addField(named: "name", type: .text, bounds: rect(20, 60), onPage: 0, defaultValue: "Alice")
        assertFails("notASignatureField") { try helper.addSignatureImage(TestPDF.signature(), toFieldNamed: "name") }
        XCTAssertEqual(try helper.allFieldValues(), ["name": "Alice"])
    }

    func testSignedFieldStaysAFieldAfterReopening() throws {
        try helper.addField(named: "sig", type: .signature, bounds: rect(20, 60, 60, 60), onPage: 0)
        try helper.addSignatureImage(TestPDF.signature(), toFieldNamed: "sig")
        for _ in 0..<2 {
            try saveAndReopen()
            XCTAssertEqual(try helper.allFieldNames(), ["sig"])
            XCTAssertTrue(try helper.field(named: "sig") is ImageStampAnnotation)
            XCTAssertTrue(helper.isSignatureApplied(toFieldNamed: "sig"))
        }
        assertFails("duplicateFieldName") { try helper.addField(named: "sig", type: .text, bounds: rect(1, 1), onPage: 0) }
        try helper.addSignatureImage(TestPDF.signature(), toFieldNamed: "sig")
        try helper.removeAllFields()
        XCTAssertEqual(helper.currentDocument?.page(at: 0)?.annotations.count, 0)
    }
}

// MARK: - PDFs that restrict changes

final class RestrictedDocumentTests: RegressionTestCase {

    /// A PDF with a signature field and a text field that allows filling in forms but not adding
    /// anything. It opens without a password unless one is given.
    private func restrictedForm(password: String? = nil, withFields: Bool = true) throws -> URL {
        let author = PDFFormHelper()
        try author.loadDocument(from: TestPDF.page())
        if withFields {
            try author.addField(named: "sig", type: .signature, bounds: rect(20, 60, 60, 60), onPage: 0)
            try author.addField(named: "name", type: .text, bounds: rect(20, 20, 80), onPage: 0, defaultValue: "Alice")
        }
        let permissions = PDFAccessPermissions.allowsLowQualityPrinting.rawValue | PDFAccessPermissions.allowsFormFieldEntry.rawValue
        var options: [PDFDocumentWriteOption: Any] = [
            .ownerPasswordOption: "owner", .accessPermissionsOption: NSNumber(value: permissions)
        ]
        options[.userPasswordOption] = password
        let url = directory.appendingPathComponent("restricted.pdf")
        XCTAssertTrue(author.currentDocument!.write(to: url, withOptions: options))
        return url
    }

    func testAddingAFieldThrows() throws {
        for password in [nil, "pw"] {
            try helper.loadDocument(from: restrictedForm(password: password), password: password)
            let delegate = RecordingDelegate()
            helper.delegate = delegate
            assertFails("changesNotAllowed") { try helper.addField(named: "new", type: .text, bounds: rect(1, 1), onPage: 0) }
            XCTAssertEqual(delegate.added, [])
            XCTAssertEqual(delegate.errors.count, 1)
            XCTAssertEqual(try helper.allFieldNames(), ["sig", "name"])
        }
    }

    func testSigningThrowsAndKeepsTheField() throws {
        try helper.loadDocument(from: restrictedForm())
        let delegate = RecordingDelegate()
        helper.delegate = delegate
        assertFails("changesNotAllowed") { try helper.addSignatureImage(TestPDF.signature(), toFieldNamed: "sig") }
        XCTAssertEqual(delegate.updated, [])
        XCTAssertEqual(delegate.errors.count, 1)
        XCTAssertFalse(helper.isSignatureApplied(toFieldNamed: "sig"))
        XCTAssertEqual(try helper.field(named: "sig").widgetFieldType, .signature)
    }

    func testRemovingAFieldThrowsAndKeepsIt() throws {
        try helper.loadDocument(from: restrictedForm())
        let delegate = RecordingDelegate()
        helper.delegate = delegate
        assertFails("changesNotAllowed") { try helper.removeField(named: "name") }
        XCTAssertEqual(delegate.removed, [])
        XCTAssertEqual(delegate.errors.count, 1)
        XCTAssertEqual(try helper.allFieldValues()["name"], "Alice")
    }

    func testRemovingAllFieldsThrowsAndKeepsThem() throws {
        try helper.loadDocument(from: restrictedForm())
        let delegate = RecordingDelegate()
        helper.delegate = delegate
        assertFails("changesNotAllowed") { try helper.removeAllFields() }
        XCTAssertEqual(delegate.errors.count, 1)
        XCTAssertEqual(try helper.allFieldNames(), ["sig", "name"])
    }

    func testRemovingAllFieldsSucceedsWhenThereAreNone() throws {
        try helper.loadDocument(from: restrictedForm(withFields: false))
        XCTAssertNoThrow(try helper.removeAllFields())
    }

    func testMistakesInTheCallAreStillReportedAsSuch() throws {
        try helper.loadDocument(from: restrictedForm())
        assertFails("duplicateFieldName") { try helper.addField(named: "name", type: .text, bounds: rect(1, 1), onPage: 0) }
        assertFails("pageOutOfRange") { try helper.addField(named: "new", type: .text, bounds: rect(1, 1), onPage: 5) }
        assertFails("fieldNotFound") { try helper.addSignatureImage(TestPDF.signature(), toFieldNamed: "other") }
        assertFails("fieldNotFound") { try helper.removeField(named: "other") }
        assertFails("notASignatureField") { try helper.addSignatureImage(TestPDF.signature(), toFieldNamed: "name") }
    }

    func testFillingInStillWorks() throws {
        try helper.loadDocument(from: restrictedForm())
        try helper.updateFieldValue(named: "name", value: "Bob")
        try saveAndReopen()
        XCTAssertEqual(try helper.allFieldValues()["name"], "Bob")
    }

    func testOwnerCanAddSignAndRemove() throws {
        try helper.loadDocument(from: restrictedForm(password: "pw"), password: "owner")
        try helper.addField(named: "new", type: .text, bounds: rect(1, 1), onPage: 0)
        try helper.addSignatureImage(TestPDF.signature(), toFieldNamed: "sig")
        XCTAssertTrue(helper.isSignatureApplied(toFieldNamed: "sig"))
        XCTAssertEqual(Set(try helper.allFieldNames()), ["sig", "name", "new"])
        try helper.removeField(named: "name")
        XCTAssertEqual(Set(try helper.allFieldNames()), ["sig", "new"])
        try helper.removeAllFields()
        XCTAssertEqual(try helper.allFieldNames(), [])
    }
}

// MARK: - Form structure in saved files

final class AcroFormRegressionTests: RegressionTestCase {

    private func savedNames() throws -> [String]? {
        TestPDF.acroFormFieldNames(try Data(contentsOf: helper.saveDraft(to: directory.appendingPathComponent("draft.pdf"))))
    }

    private func addText(_ name: String) throws {
        try helper.addField(named: name, type: .text, bounds: rect(20, 150, 80), onPage: 0, defaultValue: "x")
    }

    func testFieldsAddedToPlainPDFAreListed() throws {
        try helper.loadDocument(from: TestPDF.page())
        try addText("first")
        try addText("second")
        XCTAssertEqual(try savedNames(), ["first", "second"])
        XCTAssertEqual(TestPDF.acroFormFieldNames(helper.currentDocumentData()!), ["first", "second"])
    }

    func testFieldAddedToExistingFormIsListedWithTheOthers() throws {
        try helper.loadDocument(from: TestPDF.thirdPartyForm())
        try addText("added")
        XCTAssertEqual(try savedNames(), ["agree", "pay", "added"])
    }

    func testListFollowsLaterEdits() throws {
        try helper.loadDocument(from: TestPDF.page())
        try addText("first")
        try addText("second")
        try saveAndReopen()
        try helper.removeField(named: "first")
        try helper.updateFieldValue(named: "second", value: "changed")
        try addText("third")
        XCTAssertEqual(try savedNames(), ["second", "third"])
        try helper.reopenLastDraft()
        XCTAssertEqual(try helper.allFieldValues(), ["second": "changed", "third": "x"])
    }

    func testFieldsStoredInsideThePageListAreListed() throws {
        for annotations in ["[WIDGETS]", "6 0 R"] {
            let widgets = """
            << /Type /Annot /Subtype /Widget /FT /Tx /T (inline) /V (x) /Rect [20 20 80 40] /F 4 >>
            << /Type /Annot /Subtype /Link /Rect [1 1 5 5] /Border [0 0 0] >> 4 0 R
            """
            try helper.loadDocument(from: TestPDF.raw([
                "<< /Type /Catalog /Pages 2 0 R >>",
                "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
                "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Annots \(annotations.replacingOccurrences(of: "WIDGETS", with: widgets)) >>",
                "<< /Type /Annot /Subtype /Widget /FT /Tx /T (separate) /V (y) /Rect [20 60 80 80] /F 4 >>",
                "null",
                "[\(widgets)]"
            ]))
            XCTAssertEqual(try savedNames(), ["inline", "separate"], annotations)
            try helper.reopenLastDraft()
            XCTAssertEqual(try helper.allFieldValues(), ["inline": "x", "separate": "y"], annotations)
            XCTAssertEqual(helper.currentDocument?.page(at: 0)?.annotations.count, 3, "the link must stay")
        }
    }

    func testRemovedFieldsLeaveNoTraceInTheFile() throws {
        try helper.loadDocument(from: TestPDF.nestedForm())
        XCTAssertEqual(try helper.allFieldValues(), ["address.street": "Secret Street", "address.city": "Paris", "ssn": "Secret Number"])
        try helper.removeField(named: "address.street")
        try helper.removeField(named: "ssn")

        let url = try helper.saveDraft(to: directory.appendingPathComponent("draft.pdf"))
        for data in [try Data(contentsOf: url), try XCTUnwrap(helper.currentDocumentData())] {
            XCTAssertEqual(TestPDF.allFormValues(in: data), ["address.city": "Paris", "address.code": "Hidden Code"])
            XCTAssertNil(data.range(of: Data("Secret".utf8)))
            let picture = try XCTUnwrap(TestPDF.storedPicture(ofAnnotation: 0, in: data))
            XCTAssertTrue(picture.contains("0 0 1 rg"), "the picture shared with the removed field must stay, got \(picture)")
        }
        try helper.reopenLastDraft()
        XCTAssertEqual(try helper.allFieldValues(), ["address.city": "Paris"])
    }

    func testRemovingEveryFieldOfAGroupRemovesTheParent() throws {
        try helper.loadDocument(from: TestPDF.nestedForm())
        try helper.removeAllFields()
        let data = try XCTUnwrap(helper.currentDocumentData())
        XCTAssertEqual(TestPDF.allFormValues(in: data), ["address.code": "Hidden Code"])
        XCTAssertNil(data.range(of: Data("Secret".utf8)))
        XCTAssertNil(data.range(of: Data("Paris".utf8)))
    }

    func testFieldRemovedDirectlyThroughPDFKitIsGoneToo() throws {
        let document = try helper.loadDocument(from: TestPDF.nestedForm())
        document.page(at: 0)!.removeAnnotation(try helper.field(named: "address.street"))
        let data = try XCTUnwrap(helper.currentDocumentData())
        XCTAssertEqual(TestPDF.allFormValues(in: data), ["address.city": "Paris", "address.code": "Hidden Code", "ssn": "Secret Number"])
        XCTAssertNil(data.range(of: Data("Secret Street".utf8)))
    }

    func testReplacedFieldKeepsOnlyItsNewValue() throws {
        try helper.loadDocument(from: TestPDF.nestedForm())
        try helper.removeField(named: "ssn")
        try helper.addField(named: "ssn", type: .text, bounds: rect(20, 100, 100), onPage: 0, defaultValue: "public")
        let data = try XCTUnwrap(helper.currentDocumentData())
        XCTAssertEqual(TestPDF.allFormValues(in: data)["ssn"], "public")
        XCTAssertNil(data.range(of: Data("Secret Number".utf8)))
    }

    func testRemovedFieldsLeaveProtectedDraftsToo() throws {
        let source = directory.appendingPathComponent("source.pdf")
        XCTAssertTrue(PDFDocument(data: TestPDF.nestedForm())!.write(to: source, withOptions: [.userPasswordOption: "pw", .ownerPasswordOption: "owner"]))
        for isMovedFirst in [false, true] {
            try helper.loadDocument(from: source, password: "pw")
            if isMovedFirst { try helper.updateFieldBounds(named: "address.street", newBounds: rect(5, 5, 30, 10)) }
            try helper.removeField(named: "address.street")
            let url = try helper.saveDraft(to: directory.appendingPathComponent("draft.pdf"))
            XCTAssertEqual(
                TestPDF.allFormValues(in: try Data(contentsOf: url), password: "pw"),
                ["address.city": "Paris", "address.code": "Hidden Code", "ssn": "Secret Number"], "moved first: \(isMovedFirst)"
            )
            try helper.reopenLastDraft()
            XCTAssertEqual(try helper.allFieldValues(), ["address.city": "Paris", "ssn": "Secret Number"])
        }
    }

    func testPlainPDFWithoutFieldsGetsNoForm() throws {
        try helper.loadDocument(from: TestPDF.page())
        XCTAssertNil(try savedNames())
    }

    func testPasswordProtectedDraftListsItsFields() throws {
        try helper.loadDocument(from: TestPDF.locked(password: "pw"), password: "pw")
        try addText("secret")
        let url = try helper.saveDraft(to: directory.appendingPathComponent("draft.pdf"))
        XCTAssertEqual(PDFDocument(url: url)?.isLocked, true, "the draft must stay protected")
        let document = CGPDFDocument(url as CFURL)!
        XCTAssertTrue(document.unlockWithPassword("pw"))
        var form: CGPDFDictionaryRef?
        XCTAssertTrue(CGPDFDictionaryGetDictionary(document.catalog!, "AcroForm", &form))
        try helper.reopenLastDraft()
        XCTAssertEqual(try helper.allFieldValues(), ["secret": "x"])
    }
}

// MARK: - Radio groups as other software reads them

final class RadioGroupFileTests: RegressionTestCase {

    private func field(_ value: String?, _ states: [String]) -> [TestPDF.RadioField] {
        [.init(value: value ?? "Off", buttons: states.map { .init(state: $0, isOn: $0 == value) })]
    }

    private func savedGroup(_ name: String = "pay") throws -> [TestPDF.RadioField] {
        TestPDF.radioFields(named: name, in: try Data(contentsOf: helper.saveDraft(to: directory.appendingPathComponent("draft.pdf"))))
    }

    func testGroupIsSavedAsOneField() throws {
        try helper.loadDocument(from: TestPDF.page())
        try addRadioGroup(states: ["Card", "Cash", "Gold"], selected: "Cash")
        XCTAssertEqual(try savedGroup(), field("Cash", ["Card", "Cash", "Gold"]))
    }

    func testGroupWithoutSelectionIsSavedAsOneField() throws {
        try helper.loadDocument(from: TestPDF.page())
        try addRadioGroup(selected: nil)
        XCTAssertEqual(try savedGroup(), field(nil, ["Card", "Cash"]))
    }

    func testEveryLaterSaveMatchesTheSelection() throws {
        try helper.loadDocument(from: TestPDF.page())
        try addRadioGroup()
        for value in ["Cash", "Card", "", "Cash"] {
            XCTAssertNoThrow(try savedGroup())
            try helper.reopenLastDraft()
            try helper.updateFieldValue(named: "pay", value: value)
            XCTAssertEqual(try savedGroup(), field(value.isEmpty ? nil : value, ["Card", "Cash"]), value)
            XCTAssertEqual(try helper.reopenLastDraft().pageCount, 1)
            XCTAssertEqual(try helper.allFieldValues(), ["pay": value])
            XCTAssertEqual(try savedGroup(), field(value.isEmpty ? nil : value, ["Card", "Cash"]), "\(value) saved again unchanged")
        }
    }

    func testButtonAddedToReopenedGroupJoinsIt() throws {
        try helper.loadDocument(from: TestPDF.page())
        try addRadioGroup()
        try saveAndReopen()
        try helper.addField(named: "pay", type: .radioButton(stateValue: "Gold"), bounds: rect(150, 20), onPage: 0, defaultValue: "Gold")
        XCTAssertEqual(try savedGroup(), field("Gold", ["Card", "Cash", "Gold"]))
        try helper.reopenLastDraft()
        XCTAssertEqual(try helper.allFieldValues(), ["pay": "Gold"])
    }

    func testThirdPartyGroupStaysCorrectAfterAnUpdate() throws {
        try helper.loadDocument(from: TestPDF.thirdPartyForm())
        XCTAssertEqual(try savedGroup(), field("Card", ["Card", "Cash"]))
        try helper.updateFieldValue(named: "pay", value: "Cash")
        XCTAssertEqual(try savedGroup(), field("Cash", ["Card", "Cash"]))
    }

    func testSeparateGroupsAndOtherFieldsStaySeparate() throws {
        try helper.loadDocument(from: TestPDF.page())
        try addRadioGroup("pay")
        try helper.addField(named: "name", type: .text, bounds: rect(20, 120, 80), onPage: 0, defaultValue: "Alice")
        try addRadioGroup("size", states: ["S", "L"], selected: "L")
        XCTAssertEqual(try savedGroup("pay"), field("Card", ["Card", "Cash"]))
        XCTAssertEqual(try savedGroup("size"), field("L", ["S", "L"]))
        XCTAssertEqual(TestPDF.acroFormFieldNames(helper.currentDocumentData()!), ["pay", "name", "size"])
    }

    func testStateNamesWithSpecialCharactersSurvive() throws {
        let states = ["Credit Card", "Überweisung (#1)", "現金"]
        try helper.loadDocument(from: TestPDF.page())
        for selected in states {
            try helper.removeAllFields()
            try addRadioGroup("Zahlung/支払", states: states, selected: selected)
            XCTAssertEqual(try savedGroup("Zahlung/支払"), field(selected, states))
            try helper.reopenLastDraft()
            XCTAssertEqual(try helper.allFieldValues(), ["Zahlung/支払": selected])
            XCTAssertEqual(try helper.allFields().map(\.buttonWidgetStateString), states)
        }
    }

    func testThirdPartyStateNameWithUmlautIsNotGarbled() throws {
        try helper.loadDocument(from: TestPDF.thirdPartyForm(secondState: "B#C3#A4r"))
        let name = try XCTUnwrap(helper.allFields().last?.buttonWidgetStateString)
        try helper.updateFieldValue(named: "pay", value: name)
        XCTAssertEqual(try savedGroup(), field("B\u{E4}r", ["Card", "B\u{E4}r"]))
        try helper.reopenLastDraft()
        XCTAssertEqual(try helper.allFieldValues()["pay"], name)
    }

    func testSelectionChangedByPypdfIsRead() throws {
        // pypdf stores the value as the text "/Cash" instead of the name /Cash.
        try helper.loadDocument(from: TestPDF.thirdPartyForm(groupValue: "(/Cash)"))
        XCTAssertEqual(try helper.allFieldValues()["pay"], "Cash")
        XCTAssertEqual(try savedGroup(), field("Cash", ["Card", "Cash"]))
    }

    func testAppendedTableStartsAtObjectZero() throws {
        // Strict readers warn about a table that does not.
        try helper.loadDocument(from: TestPDF.page())
        try addRadioGroup()
        let text = String(decoding: helper.currentDocumentData()!, as: UTF8.self)
        let table = try XCTUnwrap(text.range(of: "\nxref\n", options: .backwards))
        XCTAssertTrue(text[table.upperBound...].hasPrefix("0 1\n0000000000 65535 f \n"))
    }

    func testLabelsKeepMatchingTheirButtons() throws {
        try helper.loadDocument(from: TestPDF.labelledGroup())
        try helper.updateFieldValue(named: "pay", value: "2")
        XCTAssertEqual(try savedGroup(), field("2", ["0", "1", "2"]))
        try helper.reopenLastDraft()
        try helper.addField(named: "pay", type: .radioButton(stateValue: "Bär (neu)"), bounds: rect(100, 20), onPage: 0)
        let data = try Data(contentsOf: helper.saveDraft(to: directory.appendingPathComponent("draft.pdf")))
        XCTAssertEqual(TestPDF.radioFields(named: "pay", in: data), field("2", ["0", "1", "2", "Bär (neu)"]))
        XCTAssertEqual(TestPDF.optionLabels(ofField: "pay", in: data), ["Card", "Cash", "Gold", "Bär (neu)"])
    }

    func testLabelsFollowWhenAButtonIsRemoved() throws {
        let document = try helper.loadDocument(from: TestPDF.labelledGroup())
        let page = document.page(at: 0)!
        page.removeAnnotation(try XCTUnwrap(helper.allFields().first { $0.buttonWidgetStateString == "1" }))
        try helper.updateFieldValue(named: "pay", value: "2")
        let data = try XCTUnwrap(helper.currentDocumentData())
        XCTAssertEqual(TestPDF.radioFields(named: "pay", in: data), field("2", ["0", "2"]))
        XCTAssertEqual(TestPDF.optionLabels(ofField: "pay", in: data), ["Card", "Gold"])
    }

    func testLatin1StateNameKeepsItsSelection() throws {
        try helper.loadDocument(from: TestPDF.thirdPartyForm(secondState: "B#E4r", groupValue: "/B#E4r"))
        XCTAssertEqual(try helper.allFieldValues()["pay"], "Bär")
        try helper.addField(named: "pay", type: .radioButton(stateValue: "Gold"), bounds: rect(100, 20), onPage: 0, defaultValue: "Off")
        try saveAndReopen()
        XCTAssertEqual(try helper.allFieldValues()["pay"], "Bär")
        try helper.updateFieldValue(named: "pay", value: "Gold")
        try helper.updateFieldValue(named: "pay", value: "Bär")
        try saveAndReopen()
        XCTAssertEqual(try helper.allFieldValues()["pay"], "Bär")
    }

    func testUnselectedPictureFitsItsOwnButton() throws {
        try helper.loadDocument(from: TestPDF.page())
        for (index, width) in [20, 40, 20].enumerated() {
            try helper.addField(named: "pay", type: .radioButton(stateValue: "\(index)"), bounds: rect(20 + 50 * CGFloat(index), 20, CGFloat(width)), onPage: 0, defaultValue: index == 0 ? "0" : "Off")
        }
        try helper.addField(named: "single", type: .radioButton(stateValue: "A"), bounds: rect(20, 100, 30, 30), onPage: 0, defaultValue: "A")
        let data = try XCTUnwrap(helper.currentDocumentData())
        XCTAssertEqual(TestPDF.unselectedPictureSizes(ofField: "pay", in: data), [CGSize(width: 20, height: 20), CGSize(width: 40, height: 20), CGSize(width: 20, height: 20)])
        XCTAssertEqual(TestPDF.unselectedPictureSizes(ofField: "single", in: data), [CGSize(width: 30, height: 30)])
    }

    func testRemovedGroupLeavesNoField() throws {
        try helper.loadDocument(from: TestPDF.page())
        try addRadioGroup()
        try saveAndReopen()
        try helper.removeField(named: "pay")
        XCTAssertEqual(try savedGroup(), [])
    }

    func testOnlyTheSelectedButtonLooksSelectedAfterReopening() throws {
        try helper.loadDocument(from: TestPDF.page())
        try addRadioGroup()
        let before = TestPDF.render(try flattened())
        try saveAndReopen()
        let after = TestPDF.render(try flattened())
        for page in [before, after] {
            XCTAssertLessThan(page[30, 30][0], 128, "Card is selected")
            XCTAssertGreaterThan(page[70, 30][0], 200, "Cash is not")
        }
    }

    func testProtectedDraftKeepsItsSelection() throws {
        // "Yes" is also the name PDFKit falls back to when it loses the real one.
        for states in [["Card", "Cash"], ["Yes", "No"]] {
            for selected in [states[0], states[1], ""] {
                try helper.loadDocument(from: TestPDF.locked(password: "pw"), password: "pw")
                try addRadioGroup(states: states, selected: selected)
                try saveAndReopen()
                XCTAssertEqual(try helper.allFieldValues(), ["pay": selected])
                XCTAssertEqual(try helper.allFields().map(\.buttonWidgetStateString), states)
            }
        }
    }
}

// MARK: - Loading, drafts and errors

final class DocumentRegressionTests: RegressionTestCase {

    override func setUp() async throws {
        try await super.setUp()
        StubURLProtocol.reset()
        URLProtocol.registerClass(StubURLProtocol.self)
    }

    override func tearDown() async throws {
        URLProtocol.unregisterClass(StubURLProtocol.self)
        try await super.tearDown()
    }

    func testLockedDocumentNeedsItsPassword() throws {
        let data = try TestPDF.locked(password: "pw")
        let url = directory.appendingPathComponent("locked.pdf")
        try data.write(to: url)
        assertFails("documentLocked") { try helper.loadDocument(from: data) }
        assertFails("documentLocked") { try helper.loadDocument(from: url) }
        assertFails("documentLocked") { try helper.loadDocument(from: url, password: "wrong") }
        XCTAssertFalse(helper.isDocumentLoaded)
        try helper.loadDocument(from: url, password: "pw")
        XCTAssertEqual(TestPDF.render(try flattened())[100, 100], TestPDF.blue)
    }

    func testAES256DraftStaysProtected() throws {
        try helper.loadDocument(from: TestPDF.aes256, password: "pw")
        try helper.addField(named: "name", type: .text, bounds: rect(20, 20, 80), onPage: 0, defaultValue: "Alice")
        let url = try helper.saveDraft(to: directory.appendingPathComponent("draft.pdf"))
        for data in [try Data(contentsOf: url), try XCTUnwrap(helper.currentDocumentData())] {
            let saved = try XCTUnwrap(PDFDocument(data: data))
            XCTAssertTrue(saved.isLocked)
            XCTAssertFalse(saved.unlock(withPassword: "wrong"))
            XCTAssertTrue(saved.unlock(withPassword: "pw"))
            XCTAssertNotEqual(saved.permissionsStatus, .owner, "the password must not give more rights than before")
            XCTAssertTrue(saved.allowsPrinting)
            XCTAssertFalse(saved.allowsCopying)
        }
        try helper.reopenLastDraft()
        XCTAssertEqual(try helper.allFieldValues(), ["name": "Alice"])
        try helper.updateFieldValue(named: "name", value: "Bob")
        try helper.saveDraft(to: url)
        XCTAssertEqual(PDFDocument(url: url)?.isLocked, true)
    }

    func testProtectedDraftIsNeverWrittenUnprotected() throws {
        let rc4 = directory.appendingPathComponent("rc4.pdf")
        let aes = directory.appendingPathComponent("aes.pdf")
        try TestPDF.locked(password: "pw").write(to: rc4)
        try TestPDF.aes256.write(to: aes)
        let sources: [(String, () throws -> Void)] = [
            ("RC4 file", { try self.helper.loadDocument(from: rc4, password: "pw") }),
            ("AES-256 file", { try self.helper.loadDocument(from: aes, password: "pw") }),
            ("AES-256 data", { try self.helper.loadDocument(from: TestPDF.aes256, password: "pw") })
        ]
        for (label, load) in sources {
            try load()
            let states = try PDFWriteRecorder.lockStates { try helper.saveDraft(to: directory.appendingPathComponent("draft.pdf")) }
            XCTAssertFalse(states.isEmpty, label)
            XCTAssertFalse(states.contains(false), "\(label): \(states)")
        }
    }

    func testAES256DraftOpenedByItsOwnerStaysProtected() throws {
        try helper.loadDocument(from: TestPDF.aes256, password: "owner")
        let url = try helper.saveDraft(to: directory.appendingPathComponent("draft.pdf"))
        let saved = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertTrue(saved.isLocked)
        XCTAssertTrue(saved.unlock(withPassword: "owner"))
        XCTAssertEqual(saved.permissionsStatus, .owner)
    }

    func testDownloadAcceptsPassword() async throws {
        StubURLProtocol.body = try TestPDF.locked(password: "pw")
        try await helper.downloadDocument(from: StubURLProtocol.url, password: "pw")
        XCTAssertEqual(helper.currentDocument?.isLocked, false)
        do {
            try await helper.downloadDocument(from: StubURLProtocol.url, password: "wrong")
            XCTFail("a wrong password should throw")
        } catch {
            XCTAssertEqual("\(error)", "documentLocked")
        }
    }

    func testBundledDocumentAcceptsPassword() throws {
        let folder = directory.appendingPathComponent("Forms.bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try TestPDF.locked(password: "pw").write(to: folder.appendingPathComponent("locked.pdf"))
        let bundle = try XCTUnwrap(Bundle(url: folder))
        assertFails("documentLocked") { try helper.loadBundledDocument(named: "locked", in: bundle) }
        try helper.loadBundledDocument(named: "locked", in: bundle, password: "pw")
        XCTAssertEqual(helper.pageCount, 1)
    }

    func testPasswordsWorkThroughTheProtocol() async throws {
        let injected: PDFFormHelperProtocol = helper
        let data = try TestPDF.locked(password: "pw")
        let url = directory.appendingPathComponent("locked.pdf")
        try data.write(to: url)
        StubURLProtocol.body = data
        try injected.loadDocument(from: url, password: "pw")
        XCTAssertTrue(injected.isDocumentLoaded)
    }

    func testDraftCanReplaceTheFileItCameFrom() throws {
        let url = directory.appendingPathComponent("form.pdf")
        try TestPDF.page(fill: rect(100, 100, 50, 50)).write(to: url)
        try helper.loadDocument(from: url)
        for index in 0..<3 {
            try helper.addField(named: "t\(index)", type: .text, bounds: rect(10, 10 + 30 * CGFloat(index), 60), onPage: 0, defaultValue: "v")
            XCTAssertEqual(try helper.saveDraft(to: url), url)
            XCTAssertEqual(TestPDF.acroFormFieldNames(try Data(contentsOf: url))?.count, index + 1)
            XCTAssertEqual(TestPDF.render(try flattened())[125, 125], TestPDF.blue)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted(), ["flat.pdf", "form.pdf"], "no temporary files may stay behind")
    }

    func testFailedSaveKeepsTheExistingFile() throws {
        try helper.loadDocument(from: TestPDF.page())
        let folder = directory.appendingPathComponent("taken.pdf", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: folder.appendingPathComponent("inside"))
        assertFails("draftSaveFailed") { try helper.saveDraft(to: folder) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["inside"])
    }

    func testSavingALargeDraftNeedsLittleMemory() throws {
        let size = 40_000_000
        try helper.loadDocument(from: Self.largePDF(bytes: size))
        try helper.addField(named: "name", type: .text, bounds: rect(20, 20, 80), onPage: 0)
        let extra = try MemoryPeak.during { try helper.saveDraft(to: directory.appendingPathComponent("large.pdf")) }
        XCTAssertLessThan(extra, size * 3 / 2, "saving needed \(extra / 1_000_000) MB for a \(size / 1_000_000) MB file")
        XCTAssertEqual(TestPDF.acroFormFieldNames(try Data(contentsOf: directory.appendingPathComponent("large.pdf"))), ["name"])
    }

    private static func largePDF(bytes: Int) -> Data {
        var data = Data("%PDF-1.7\n1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n".utf8)
        let page = data.count
        data.append(Data("3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << /XObject << /I 4 0 R >> >> >>\nendobj\n".utf8))
        let image = data.count
        data.append(Data("4 0 obj\n<< /Type /XObject /Subtype /Image /Width 1000 /Height \(bytes / 1000) /ColorSpace /DeviceGray /BitsPerComponent 8 /Length \(bytes) >>\nstream\n".utf8))
        var noise = [UInt64](repeating: 0, count: bytes / 8)
        var state: UInt64 = 1
        for index in noise.indices { state ^= state << 13; state ^= state >> 7; state ^= state << 17; noise[index] = state }
        noise.withUnsafeBytes { data.append(contentsOf: $0) }
        data.append(Data("\nendstream\nendobj\n".utf8))
        let table = data.count
        let offsets = [9, 58, page, image].map { String(format: "%010d 00000 n \n", $0) }.joined()
        data.append(Data("xref\n0 5\n0000000000 65535 f \n\(offsets)trailer\n<< /Size 5 /Root 1 0 R >>\nstartxref\n\(table)\n%%EOF\n".utf8))
        return data
    }

    func testDraftsSavedTogetherGetDifferentFiles() throws {
        try helper.loadDocument(from: TestPDF.page())
        let urls = try (0..<3).map { _ in try helper.saveDraft() }
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0) } }
        XCTAssertEqual(Set(urls).count, 3)
        XCTAssertTrue(Set(urls.map(\.lastPathComponent)).isSubset(of: helper.listDrafts().map(\.lastPathComponent)))
    }

    func testDeletingAllDraftsKeepsDraftSavedElsewhere() throws {
        let files = TemporaryDocumentsFileManager()
        files.documents = directory.appendingPathComponent("Documents", isDirectory: true)
        try files.createDirectory(at: helper.draftsDirectoryURL(fileManager: files), withIntermediateDirectories: true)
        try helper.loadDocument(from: TestPDF.page())

        let custom = try helper.saveDraft(to: directory.appendingPathComponent("mine.pdf"))
        try helper.deleteAllDrafts(fileManager: files)
        XCTAssertEqual(helper.lastDraftURL, custom)

        try helper.saveDraft(to: helper.draftsDirectoryURL(fileManager: files).appendingPathComponent("listed.pdf"))
        try helper.deleteAllDrafts(fileManager: files)
        XCTAssertNil(helper.lastDraftURL)
    }

    func testDeletingDraftThroughAnotherPathForgetsIt() throws {
        let real = directory.appendingPathComponent("real", isDirectory: true)
        let link = directory.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        try helper.loadDocument(from: TestPDF.page())
        try helper.saveDraft(to: link.appendingPathComponent("a.pdf"))
        try helper.deleteDraft(at: real.appendingPathComponent("a.pdf"))
        XCTAssertNil(helper.lastDraftURL)
    }

    func testDownloadLoadsDocument() async throws {
        StubURLProtocol.body = TestPDF.page()
        try await helper.downloadDocument(from: StubURLProtocol.url)
        XCTAssertEqual(helper.pageCount, 1)
    }

    func testSlowDownloadDoesNotReplaceNewerDocument() async throws {
        let started = expectation(description: "download started")
        let gate = DispatchSemaphore(value: 0)
        StubURLProtocol.body = TestPDF.page()
        StubURLProtocol.gate = gate
        StubURLProtocol.onStart = { started.fulfill() }
        let helper = self.helper!
        let download = Task { _ = try await helper.downloadDocument(from: StubURLProtocol.url) }
        await fulfillment(of: [started], timeout: 5)
        let local = try helper.loadDocument(from: TestPDF.page())
        gate.signal()
        do {
            try await download.value
            XCTFail("a superseded download should throw")
        } catch {
            XCTAssertEqual("\(error)", "downloadSuperseded")
        }
        XCTAssertTrue(helper.currentDocument === local)
    }

    func testDownloadFailuresAreReported() async throws {
        let delegate = RecordingDelegate()
        helper.delegate = delegate
        StubURLProtocol.status = 404
        for url in [StubURLProtocol.url, URL(string: "http://127.0.0.1:1/x.pdf")!] {
            do {
                try await helper.downloadDocument(from: url)
                XCTFail("expected a failure")
            } catch {
                XCTAssertTrue("\(error)".hasPrefix("downloadFailed"), "\(error)")
            }
        }
        XCTAssertEqual(delegate.errors.count, 2)
    }

    func testEveryFailureReachesTheDelegateOnce() throws {
        let delegate = RecordingDelegate()
        helper.delegate = delegate
        let image = TestPDF.signature()
        let missing = directory.appendingPathComponent("missing.pdf")

        let withoutDocument: [() throws -> Void] = [
            { _ = try self.helper.allFields() }, { _ = try self.helper.previewView() }, { _ = try self.helper.reopenLastDraft() },
            { _ = try self.helper.updateFieldValues([:]) }, { try self.helper.removeAllFields() }, { try self.helper.removeField(named: "x") },
            { try self.helper.addField(named: "x", type: .text, bounds: .zero, onPage: 0) }, { try self.helper.addSignatureImage(image, toFieldNamed: "x") },
            { try self.helper.saveDraft(to: missing) }, { try self.helper.saveFlattened(to: missing) }, { try self.helper.deleteDraft(at: missing) }
        ]
        let withDocument: [() throws -> Void] = [
            { _ = try self.helper.field(named: "x") }, { try self.helper.removeField(named: "x") }, { try self.helper.updateFieldValue(named: "x", value: "") },
            { try self.helper.updateFieldBounds(named: "x", newBounds: .zero) }, { _ = try self.helper.fields(onPage: 9) },
            { try self.helper.addField(named: "x", type: .text, bounds: .zero, onPage: 9) }, { try self.helper.addSignatureImage(image, toFieldNamed: "x") },
            { try self.helper.saveDraft(to: self.directory.appendingPathComponent("no/such/folder.pdf")) }
        ]
        for (index, action) in withoutDocument.enumerated() {
            delegate.errors = []
            XCTAssertThrowsError(try action(), "without document \(index)")
            XCTAssertEqual(delegate.errors.count, 1, "without document \(index)")
        }
        try helper.loadDocument(from: TestPDF.page())
        for (index, action) in withDocument.enumerated() {
            delegate.errors = []
            XCTAssertThrowsError(try action(), "with document \(index)")
            XCTAssertEqual(delegate.errors.count, 1, "with document \(index)")
        }
    }

    func testProtocolOffersTheSameShortCalls() throws {
        let injected: PDFFormHelperProtocol = helper
        try injected.loadDocument(from: TestPDF.page())
        try injected.addField(named: "name", type: .text, bounds: rect(1, 1), onPage: 0)
        let draft = try injected.saveDraft()
        XCTAssertTrue(injected.listDrafts().map(\.lastPathComponent).contains(draft.lastPathComponent))
        try injected.deleteDraft(at: draft)
        XCTAssertFalse(FileManager.default.fileExists(atPath: draft.path))
        XCTAssertNotNil(try injected.previewView().document)
    }

    func testProtocolCanMoveAndRenameFieldsThatShareAName() throws {
        // The real helper through the protocol, and a type that only knows the 1.0.0 protocol.
        for injected: PDFFormHelperProtocol in [helper, Version1Mock()] {
            try injected.loadDocument(from: TestPDF.draftFromVersion1(selected: "Cash"))
            try injected.renameRadioButtons(named: "pay", stateValues: ["Card", "Cash"])
            XCTAssertEqual(try injected.allFieldValues(), ["pay": "Cash"])
            try injected.updateFieldBounds(named: "pay", stateValue: "Cash", newBounds: rect(150, 150))
            try injected.updateFieldBounds(named: "pay", occurrence: 0, newBounds: rect(100, 100))
            XCTAssertEqual(try injected.allFields().map(\.bounds), [rect(100, 100), rect(150, 150)])

            assertFails("fieldNotFound") { try injected.updateFieldBounds(named: "pay", stateValue: "Gold", newBounds: rect(1, 1)) }
            assertFails("fieldNotFound") { try injected.updateFieldBounds(named: "pay", occurrence: 2, newBounds: rect(1, 1)) }
            assertFails("fieldNotFound") { try injected.updateFieldBounds(named: "other", occurrence: 0, newBounds: rect(1, 1)) }
            assertFails("fieldNotFound") { try injected.renameRadioButtons(named: "other", stateValues: ["A"]) }
            assertFails("stateValueCountMismatch") { try injected.renameRadioButtons(named: "pay", stateValues: ["A"]) }
        }
    }

    func testPackageShipsPrivacyManifest() throws {
        let source = try XCTUnwrap(Bundle.module.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: source), format: nil) as? [String: Any]
        let types = plist?["NSPrivacyAccessedAPITypes"] as? [[String: Any]]
        XCTAssertEqual(types?.first?["NSPrivacyAccessedAPIType"] as? String, "NSPrivacyAccessedAPICategoryFileTimestamp")
        XCTAssertEqual(types?.first?["NSPrivacyAccessedAPITypeReasons"] as? [String], ["C617.1"])
    }
}
