import XCTest
import UIKit
import PDFKit
@testable import PDFFormHelper

/// Builds and measures PDFs without going through the code under test.
enum TestPDF {

    static let red: [UInt8] = [255, 0, 0]
    static let green: [UInt8] = [0, 255, 0]
    static let blue: [UInt8] = [0, 0, 255]
    static let white: [UInt8] = [255, 255, 255]

    /// A one-page PDF with an optional blue rectangle, crop box and rotation.
    static func page(size: CGSize = CGSize(width: 200, height: 200), fill: CGRect? = nil, crop: CGRect? = nil, rotation: Int = 0) -> Data {
        let data = NSMutableData()
        var mediaBox = CGRect(origin: .zero, size: size)
        let context = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &mediaBox, nil)!
        context.beginPage(mediaBox: &mediaBox)
        if let fill {
            context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
            context.fill(fill)
        }
        context.endPage()
        context.closePDF()

        guard crop != nil || rotation != 0 else { return data as Data }
        let document = PDFDocument(data: data as Data)!
        let page = document.page(at: 0)!
        page.rotation = rotation
        if let crop { page.setBounds(crop, for: .cropBox) }
        return document.dataRepresentation()!
    }

    /// Assembles a PDF from raw object bodies, numbered from 1. Object 1 must be the catalog.
    static func raw(_ objects: [String]) -> Data {
        var text = "%PDF-1.7\n"
        var offsets: [Int] = []
        for (index, body) in objects.enumerated() {
            offsets.append(text.utf8.count)
            text += "\(index + 1) 0 obj\n\(body)\nendobj\n"
        }
        let xref = text.utf8.count
        text += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        text += offsets.map { String(format: "%010d 00000 n \n", $0) }.joined()
        text += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(text.utf8)
    }

    /// A form like the ones other tools produce: a checkbox whose on-state is "Accepted" and a
    /// radio group "pay" (Card, Cash) whose buttons share a parent field.
    static func thirdPartyForm(secondState: String = "Cash", groupValue: String = "/Card") -> Data {
        func button(_ head: String, y: Int, on: String, state: String) -> String {
            "<< /Type /Annot /Subtype /Widget \(head) /Rect [20 \(y) 40 \(y + 20)] /F 4 /AS /\(state) /AP << /N << /\(on) 8 0 R /Off 8 0 R >> >> >>"
        }
        return raw([
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [4 0 R 7 0 R] >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Annots [4 0 R 5 0 R 6 0 R] >>",
            button("/T (agree) /FT /Btn /Ff 0 /V /Off", y: 20, on: "Accepted", state: "Off"),
            button("/Parent 7 0 R", y: 60, on: "Card", state: "Card"),
            button("/Parent 7 0 R", y: 100, on: secondState, state: "Off"),
            "<< /FT /Btn /Ff 49152 /T (pay) /V \(groupValue) /Kids [5 0 R 6 0 R] >>",
            "<< /Type /XObject /Subtype /Form /BBox [0 0 20 20] /Length 3 >>\nstream\nq Q\nendstream"
        ])
    }

    static func locked(password: String) throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let document = PDFDocument(data: page(fill: CGRect(x: 0, y: 0, width: 200, height: 200)))!
        document.write(to: url, withOptions: [.userPasswordOption: password, .ownerPasswordOption: "owner-\(password)"])
        return try Data(contentsOf: url)
    }

    /// A blue page protected with AES-256, which PDFKit reads but cannot write.
    /// Password "pw", owner password "owner"; copying is not allowed.
    static let aes256 = Data(base64Encoded: """
        JVBERi0xLjcKJcK1wrYKCjEgMCBvYmoKPDwvVHlwZS9DYXRhbG9nL1BhZ2VzIDIgMCBSPj4KZW5kb2JqCgoyIDAgb2JqCjw8L1R5cGUvUGFnZX\
        MvQ291bnQgMS9LaWRzWzQgMCBSXT4+CmVuZG9iagoKMyAwIG9iago8PD4+CmVuZG9iagoKNCAwIG9iago8PC9UeXBlL1BhZ2UvTWVkaWFCb3hb\
        MCAwIDIwMCAyMDBdL1JvdGF0ZSAwL1Jlc291cmNlcyAzIDAgUi9QYXJlbnQgMiAwIFIvQ29udGVudHNbNSAwIFJdPj4KZW5kb2JqCgo1IDAgb2\
        JqCjw8L0xlbmd0aCA2NC9GaWx0ZXIvRmxhdGVEZWNvZGU+PgpzdHJlYW0Kr4oVsYYWSfTRT4zJynUnO3FM3x0O9YFwmWNv6f4U2dWjScP0QCz8\
        EGxezFvUVw4l2fdBKoZAu97p99KaUG7HegplbmRzdHJlYW0KZW5kb2JqCgp4cmVmCjAgNgowMDAwMDAwMDAwIDY1NTM1IGYgCjAwMDAwMDAwMT\
        YgMDAwMDAgbiAKMDAwMDAwMDA2MiAwMDAwMCBuIAowMDAwMDAwMTE0IDAwMDAwIG4gCjAwMDAwMDAxMzUgMDAwMDAgbiAKMDAwMDAwMDI0MiAw\
        MDAwMCBuIAoKdHJhaWxlcgo8PC9TaXplIDYvUm9vdCAxIDAgUi9JRFs8NDhDMzg5QzJBOTBEQzM5MzAzNzA3MzY1NEMzNkMzODg+PEZFQTkwN0\
        IxRjRFQUQwNjI4NTM2RTk4MUQ1RUE4MTEzPl0vRW5jcnlwdDw8L0ZpbHRlci9TdGFuZGFyZC9SIDYvViA1L0xlbmd0aCAyNTYvUCAtMzYxMi9F\
        bmNyeXB0TWV0YWRhdGEgdHJ1ZS9TdG1GL1N0ZENGL1N0ckYvU3RkQ0YvQ0Y8PC9TdGRDRjw8L0F1dGhFdmVudC9Eb2NPcGVuL0NGTS9BRVNWMy\
        9MZW5ndGggMzI+Pj4+L088MkMwMDk3NTFDRjc0MUNFMUVFREQ2MkE5RTAyMkQ5Rjg3NTFFNjI4MjVGODNBRUQxMDMzMTcxMzREOUJFQkQyMjg4\
        MkZDNjRDRjcyNDBBMkFCMEFERTcyMjMyNzc3NkRCPi9VPDY5Q0Y3Q0JDOTgxNEVFMzVCOTFFNDg3NjUzRjdCMUZFNEEzNUNDQUE2MzZBNUEwNE\
        NFNkM3NTNCRkFFQzZDMkJBNEI3RUE2NkVEM0VBRTFDQzU1NDUxMjZFNTIxODNEMj4vT0U8QjA5NEEwRUE1MjZFRjEzQUZGQTY5QjJBMkZFMzU5\
        Njk1MEVEM0ZBQ0JCNEM2OTU3ODE1RDJFM0Y4Njg2NERGQT4vVUU8QkZBODc2Q0NENkQ3MkU0QTZCQThDN0Q5QTU3REFFQjZGQkU4REU0NTIyNk\
        FDMDgxNUVGQUUyNTEwREMyQzNDNz4vUGVybXM8RDIxNTBEN0UxMUYxRDM0MzJCRDg5RjIwRDNCNTQ0MTA+Pj4+PgpzdGFydHhyZWYKMzc0CiUl\
        RU9GCg==
        """)!

    /// A form without `/AcroForm` whose radio buttons were saved the way version 1.0.0 did it:
    /// separate fields with one picture each and no state names.
    static func draftFromVersion1(states: [String] = ["Card", "Cash"], selected: String) -> Data {
        func button(_ state: String, x: Int) -> String {
            "<< /Type /Annot /Subtype /Widget /FT /Btn /Ff 32768 /T (pay) /V (\(state == selected ? state : "Off")) /Rect [\(x) 20 \(x + 20) 40] /F 4 /AP << /N 6 0 R >> >>"
        }
        return raw([
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Annots [4 0 R 5 0 R] >>",
            button(states[0], x: 20), button(states[1], x: 60),
            "<< /Type /XObject /Subtype /Form /BBox [0 0 20 20] /Length 3 >>\nstream\nq Q\nendstream"
        ])
    }

    /// An address whose street, city and hidden code are nested fields. Street and city share one
    /// picture. The code has a widget that is on no page, as some tools do for hidden data.
    static func nestedForm() -> Data {
        func widget(_ name: String, value: String, y: Int) -> String {
            "<< /Type /Annot /Subtype /Widget /Parent 7 0 R /FT /Tx /T (\(name)) /V (\(value)) /Rect [20 \(y) 120 \(y + 20)] /F 4 /AP << /N 9 0 R >> >>"
        }
        return raw([
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [7 0 R 8 0 R] /CO [4 0 R 5 0 R] >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Annots [4 0 R 5 0 R 8 0 R] >>",
            widget("street", value: "Secret Street", y: 20), widget("city", value: "Paris", y: 60), widget("code", value: "Hidden Code", y: 0),
            "<< /T (address) /Kids [4 0 R 5 0 R 6 0 R] >>",
            "<< /Type /Annot /Subtype /Widget /FT /Tx /T (ssn) /V 10 0 R /Rect [20 100 120 120] /F 4 /AP << /N 11 0 R >> >>",
            "<< /Type /XObject /Subtype /Form /BBox [0 0 100 20] /Length 32 >>\nstream\n0 0 1 rg 0 0 100 20 re f %shared \nendstream",
            "(Secret Number)",
            "<< /Type /XObject /Subtype /Form /BBox [0 0 100 20] /Length 32 >>\nstream\n1 0 0 rg 0 0 100 20 re f %Secret \nendstream"
        ])
    }

    /// The drawing instructions stored for the widget at `index` in the first page's annotations.
    static func storedPicture(ofAnnotation index: Int, in data: Data) -> String? {
        let document = CGPDFDocument(CGDataProvider(data: data as CFData)!)!
        return withExtendedLifetime(document) {
            var annotations: CGPDFArrayRef?
            var widget: CGPDFDictionaryRef?
            var appearance: CGPDFDictionaryRef?
            var picture: CGPDFStreamRef?
            var format = CGPDFDataFormat.raw
            guard let page = document.page(at: 1)?.dictionary, CGPDFDictionaryGetArray(page, "Annots", &annotations), let annotations,
                  CGPDFArrayGetDictionary(annotations, index, &widget), let widget,
                  CGPDFDictionaryGetDictionary(widget, "AP", &appearance), let appearance,
                  CGPDFDictionaryGetStream(appearance, "N", &picture), let picture,
                  let content = CGPDFStreamCopyData(picture, &format) else { return nil }
            return String(decoding: content as Data, as: UTF8.self)
        }
    }

    /// The full names and values of every field another reader finds, nested ones included.
    static func allFormValues(in data: Data, password: String? = nil) -> [String: String] {
        let document = CGPDFDocument(CGDataProvider(data: data as CFData)!)!
        if let password { _ = document.unlockWithPassword(password) }
        return withExtendedLifetime(document) {
            var form: CGPDFDictionaryRef?
            var fields: CGPDFArrayRef?
            guard let catalog = document.catalog, CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form), let form,
                  CGPDFDictionaryGetArray(form, "Fields", &fields), let fields else { return [:] }
            var result: [String: String] = [:]
            func visit(_ field: CGPDFDictionaryRef, path: [String]) {
                let path = path + [string("T", in: field)].compactMap { $0 }
                var kids: CGPDFArrayRef?
                if CGPDFDictionaryGetArray(field, "Kids", &kids), let kids {
                    dictionaries(in: kids).forEach { visit($0, path: path) }
                } else {
                    result[path.joined(separator: ".")] = string("V", in: field) ?? name("V", in: field) ?? ""
                }
            }
            dictionaries(in: fields).forEach { visit($0, path: []) }
            return result
        }
    }

    /// A radio group with states 0, 1, 2 whose labels are matched to `/Kids` by position, while the
    /// page lists the buttons in the opposite order.
    static func labelledGroup() -> Data {
        func button(_ state: String, y: Int) -> String {
            "<< /Type /Annot /Subtype /Widget /Parent 7 0 R /Rect [20 \(y) 40 \(y + 20)] /F 4 /AS /\(state == "0" ? "0" : "Off") /AP << /N << /\(state) 8 0 R /Off 8 0 R >> >> >>"
        }
        return raw([
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [7 0 R] >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Annots [6 0 R 5 0 R 4 0 R] >>",
            button("0", y: 20), button("1", y: 60), button("2", y: 100),
            "<< /FT /Btn /Ff 49152 /T (pay) /V /0 /Opt [(Card) (Cash) (Gold)] /Kids [4 0 R 5 0 R 6 0 R] >>",
            "<< /Type /XObject /Subtype /Form /BBox [0 0 20 20] /Length 3 >>\nstream\nq Q\nendstream"
        ])
    }

    /// One text field shown in two places under the name "name".
    static func repeatedTextField() -> Data {
        func widget(y: Int) -> String { "<< /Type /Annot /Subtype /Widget /Parent 6 0 R /Rect [20 \(y) 120 \(y + 20)] /F 4 >>" }
        return raw([
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [6 0 R] >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Annots [4 0 R 5 0 R] >>",
            widget(y: 20), widget(y: 60),
            "<< /FT /Tx /T (name) /V (old) /Kids [4 0 R 5 0 R] >>"
        ])
    }

    /// Names in the document-level `/AcroForm /Fields` list, or `nil` if the PDF has no form entry.
    static func acroFormFieldNames(_ data: Data) -> [String]? {
        guard let document = CGPDFDocument(CGDataProvider(data: data as CFData)!) else { return nil }
        // The catalog is only valid while the document is alive.
        return withExtendedLifetime(document) { document.catalog.flatMap(acroFormFieldNames(catalog:)) }
    }

    private static func acroFormFieldNames(catalog: CGPDFDictionaryRef) -> [String]? {
        var form: CGPDFDictionaryRef?
        var fields: CGPDFArrayRef?
        guard CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form), let form,
              CGPDFDictionaryGetArray(form, "Fields", &fields), let fields else { return nil }
        return (0..<CGPDFArrayGetCount(fields)).map { index in
            var field: CGPDFDictionaryRef?
            var name: CGPDFStringRef?
            guard CGPDFArrayGetDictionary(fields, index, &field), let field,
                  CGPDFDictionaryGetString(field, "T", &name), let name else { return "?" }
            return CGPDFStringCopyTextString(name)! as String
        }
    }

    /// A top-level radio field the way other software reads it.
    struct RadioField: Equatable {
        struct Button: Equatable {
            /// The button's own state name, taken from its appearances.
            let state: String
            let isOn: Bool
        }
        var value: String?
        var buttons: [Button]
    }

    /// Every top-level field called `name`, read with Core Graphics. A proper group is exactly one.
    static func radioFields(named name: String, in data: Data) -> [RadioField] {
        guard let document = CGPDFDocument(CGDataProvider(data: data as CFData)!) else { return [] }
        return withExtendedLifetime(document) {
            var form: CGPDFDictionaryRef?
            var fields: CGPDFArrayRef?
            guard let catalog = document.catalog, CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form), let form,
                  CGPDFDictionaryGetArray(form, "Fields", &fields), let fields else { return [] }
            return dictionaries(in: fields).filter { string("T", in: $0) == name }.map { field in
                var kids: CGPDFArrayRef?
                CGPDFDictionaryGetArray(field, "Kids", &kids)
                let buttons = kids.map(dictionaries(in:)) ?? []
                return RadioField(value: self.name("V", in: field), buttons: buttons.map { button in
                    let states = appearanceStates(of: button)
                    let current = self.name("AS", in: button)
                    let isLinked = parent(of: button) == field
                    return .init(state: isLinked ? states.filter { $0 != "Off" }.joined(separator: "|") : "unlinked", isOn: current != "Off")
                })
            }
        }
    }

    /// The `/Opt` labels of a top-level field.
    static func optionLabels(ofField name: String, in data: Data) -> [String] {
        let document = CGPDFDocument(CGDataProvider(data: data as CFData)!)!
        return withExtendedLifetime(document) {
            var form: CGPDFDictionaryRef?
            var fields: CGPDFArrayRef?
            var options: CGPDFArrayRef?
            guard CGPDFDictionaryGetDictionary(document.catalog!, "AcroForm", &form), CGPDFDictionaryGetArray(form!, "Fields", &fields),
                  let field = dictionaries(in: fields!).first(where: { string("T", in: $0) == name }),
                  CGPDFDictionaryGetArray(field, "Opt", &options), let options else { return [] }
            return (0..<CGPDFArrayGetCount(options)).map { index in
                var label: CGPDFStringRef?
                return CGPDFArrayGetString(options, index, &label) ? CGPDFStringCopyTextString(label!)! as String : "?"
            }
        }
    }

    /// Width and height of the picture each button of a group shows when it is not selected.
    static func unselectedPictureSizes(ofField name: String, in data: Data) -> [CGSize?] {
        let document = CGPDFDocument(CGDataProvider(data: data as CFData)!)!
        return withExtendedLifetime(document) {
            var form: CGPDFDictionaryRef?
            var fields: CGPDFArrayRef?
            var kids: CGPDFArrayRef?
            guard CGPDFDictionaryGetDictionary(document.catalog!, "AcroForm", &form), CGPDFDictionaryGetArray(form!, "Fields", &fields),
                  let field = dictionaries(in: fields!).first(where: { string("T", in: $0) == name }),
                  CGPDFDictionaryGetArray(field, "Kids", &kids), let kids else { return [] }
            return dictionaries(in: kids).map { button in
                var appearance: CGPDFDictionaryRef?
                var normal: CGPDFDictionaryRef?
                var off: CGPDFStreamRef?
                var box: CGPDFArrayRef?
                guard CGPDFDictionaryGetDictionary(button, "AP", &appearance), CGPDFDictionaryGetDictionary(appearance!, "N", &normal),
                      CGPDFDictionaryGetStream(normal!, "Off", &off),
                      CGPDFDictionaryGetArray(CGPDFStreamGetDictionary(off!)!, "BBox", &box), let box else { return nil }
                let corners = (0..<4).map { index -> CGFloat in
                    var number: CGPDFReal = 0
                    return CGPDFArrayGetNumber(box, index, &number) ? number : 0
                }
                return CGSize(width: corners[2] - corners[0], height: corners[3] - corners[1])
            }
        }
    }

    private static func dictionaries(in array: CGPDFArrayRef) -> [CGPDFDictionaryRef] {
        (0..<CGPDFArrayGetCount(array)).compactMap { index in
            var dictionary: CGPDFDictionaryRef?
            return CGPDFArrayGetDictionary(array, index, &dictionary) ? dictionary : nil
        }
    }

    private static func string(_ key: String, in dictionary: CGPDFDictionaryRef) -> String? {
        var value: CGPDFStringRef?
        guard CGPDFDictionaryGetString(dictionary, key, &value), let value else { return nil }
        return CGPDFStringCopyTextString(value) as String?
    }

    private static func name(_ key: String, in dictionary: CGPDFDictionaryRef) -> String? {
        var value: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(dictionary, key, &value), let value else { return nil }
        return String(cString: value)
    }

    private static func parent(of dictionary: CGPDFDictionaryRef) -> CGPDFDictionaryRef? {
        var parent: CGPDFDictionaryRef?
        CGPDFDictionaryGetDictionary(dictionary, "Parent", &parent)
        return parent
    }

    private static func appearanceStates(of button: CGPDFDictionaryRef) -> [String] {
        var appearance: CGPDFDictionaryRef?
        var normal: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(button, "AP", &appearance), let appearance,
              CGPDFDictionaryGetDictionary(appearance, "N", &normal), let normal else { return [] }
        var states: [String] = []
        CGPDFDictionaryApplyBlock(normal, { key, object, _ in
            var stream: CGPDFStreamRef?
            if CGPDFObjectGetValue(object, .stream, &stream) { states.append(String(cString: key)) }
            return true
        }, nil)
        return states
    }

    /// The first page as pixels, one per point, drawn by Core Graphics rather than PDFKit.
    static func render(_ data: Data) -> Bitmap {
        let page = CGPDFDocument(CGDataProvider(data: data as CFData)!)!.page(at: 1)!
        let box = page.getBoxRect(.cropBox)
        return Bitmap(width: Int(box.width), height: Int(box.height)) { context in
            context.translateBy(x: -box.minX, y: -box.minY)
            context.drawPDFPage(page)
        }
    }

    /// Top half red, bottom half green.
    static func signature(size: CGSize = CGSize(width: 100, height: 100)) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(red: 1, green: 0, blue: 0, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height / 2))
            UIColor(red: 0, green: 1, blue: 0, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: size.height / 2, width: size.width, height: size.height / 2))
        }
    }
}

/// RGB pixels addressed like a PDF page, with the origin at the bottom left.
struct Bitmap {
    let width: Int
    let height: Int
    private var bytes: [UInt8]

    init(width: Int, height: Int, draw: (CGContext) -> Void) {
        self.width = width
        self.height = height
        bytes = [UInt8](repeating: 255, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            draw(context)
        }
    }

    subscript(x: Int, y: Int) -> [UInt8] {
        let start = ((height - 1 - y) * width + x) * 4
        return Array(bytes[start..<start + 3])
    }

    /// The smallest rectangle holding every non-white pixel.
    var inkBounds: CGRect {
        var minX = width, minY = height, maxX = -1, maxY = -1
        for row in 0..<height {
            for column in 0..<width {
                let start = (row * width + column) * 4
                guard bytes[start] < 250 || bytes[start + 1] < 250 || bytes[start + 2] < 250 else { continue }
                minX = min(minX, column); maxX = max(maxX, column)
                minY = min(minY, height - 1 - row); maxY = max(maxY, height - 1 - row)
            }
        }
        return maxX < 0 ? .null : CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }
}

/// Serves canned responses to `URLSession.shared` and can hold them until told to continue.
final class StubURLProtocol: URLProtocol {
    nonisolated(unsafe) static var body = Data()
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var gate: DispatchSemaphore?
    nonisolated(unsafe) static var onStart: (() -> Void)?

    static let url = URL(string: "https://stub.invalid/form.pdf")!

    static func reset() {
        body = Data(); status = 200; gate = nil; onStart = nil
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == url.host }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let (body, status, gate, onStart) = (Self.body, Self.status, Self.gate, Self.onStart)
        onStart?()
        gate?.wait()
        let response = HTTPURLResponse(url: Self.url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Points the Documents directory somewhere disposable.
final class TemporaryDocumentsFileManager: FileManager {
    var documents = URL(fileURLWithPath: NSTemporaryDirectory())
    override func urls(for directory: SearchPathDirectory, in domainMask: SearchPathDomainMask) -> [URL] { [documents] }
}

@MainActor
final class RecordingDelegate: PDFFormHelperDelegate {
    var errors: [PDFFormHelperError] = []
    var updated: [String] = []
    var added: [String] = []
    var removed: [String] = []
    func pdfFormHelper(_ helper: PDFFormHelper, didFailWithError error: PDFFormHelperError) { errors.append(error) }
    func pdfFormHelper(_ helper: PDFFormHelper, didUpdateFieldNamed name: String) { updated.append(name) }
    func pdfFormHelper(_ helper: PDFFormHelper, didAddFieldNamed name: String, onPage pageIndex: Int) { added.append(name) }
    func pdfFormHelper(_ helper: PDFFormHelper, didRemoveFieldNamed name: String) { removed.append(name) }
}

/// Measures how much memory a piece of work needs on top of what was in use before.
enum MemoryPeak {

    static func during(_ work: () throws -> Void) rethrows -> Int {
        let before = footprint()
        let sampler = Sampler()
        let thread = Thread { sampler.run() }
        thread.start()
        defer { sampler.stop() }
        try work()
        return max(sampler.peak, footprint()) - before
    }

    static func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }

    private final class Sampler: @unchecked Sendable {
        private let lock = NSLock()
        private var highest = 0
        private var isRunning = true

        var peak: Int { lock.withLock { highest } }
        func stop() { lock.withLock { isRunning = false } }
        func run() {
            while lock.withLock({ isRunning }) {
                let now = MemoryPeak.footprint()
                lock.withLock { highest = max(highest, now) }
                usleep(500)
            }
        }
    }
}

/// Records whether each file PDFKit writes is locked at the moment it has been written.
enum PDFWriteRecorder {

    nonisolated(unsafe) private static var results: [Bool] = []

    static func lockStates(during work: () throws -> Void) rethrows -> [Bool] {
        results = []
        let plain = NSSelectorFromString("writeToURL:")
        let withOptions = NSSelectorFromString("writeToURL:withOptions:")
        typealias Plain = @convention(c) (PDFDocument, Selector, URL) -> Bool
        typealias WithOptions = @convention(c) (PDFDocument, Selector, URL, NSDictionary?) -> Bool

        let plainMethod = class_getInstanceMethod(PDFDocument.self, plain)!
        let optionsMethod = class_getInstanceMethod(PDFDocument.self, withOptions)!
        let originalPlain = method_getImplementation(plainMethod)
        let originalOptions = method_getImplementation(optionsMethod)
        let plainBlock: @convention(block) (PDFDocument, URL) -> Bool = { document, url in
            let result = unsafeBitCast(originalPlain, to: Plain.self)(document, plain, url)
            results.append(PDFDocument(url: url)?.isLocked == true)
            return result
        }
        let optionsBlock: @convention(block) (PDFDocument, URL, NSDictionary?) -> Bool = { document, url, options in
            let result = unsafeBitCast(originalOptions, to: WithOptions.self)(document, withOptions, url, options)
            results.append(PDFDocument(url: url)?.isLocked == true)
            return result
        }
        method_setImplementation(plainMethod, imp_implementationWithBlock(plainBlock))
        method_setImplementation(optionsMethod, imp_implementationWithBlock(optionsBlock))
        defer {
            method_setImplementation(plainMethod, originalPlain)
            method_setImplementation(optionsMethod, originalOptions)
        }
        try work()
        return results
    }
}

/// Implements the protocol exactly as version 1.0.0 declared it, the way an existing mock would.
@MainActor
final class Version1Mock: PDFFormHelperProtocol {
    private let helper = PDFFormHelper()

    var currentDocument: PDFDocument? { helper.currentDocument }
    var lastDraftURL: URL? { helper.lastDraftURL }
    var isDocumentLoaded: Bool { helper.isDocumentLoaded }
    var pageCount: Int { helper.pageCount }
    var delegate: PDFFormHelperDelegate?

    func loadDocument(from url: URL) throws -> PDFDocument { try helper.loadDocument(from: url) }
    func loadDocument(from data: Data) throws -> PDFDocument { try helper.loadDocument(from: data) }
    func loadBundledDocument(named fileName: String, withExtension ext: String, in bundle: Bundle) throws -> PDFDocument {
        try helper.loadBundledDocument(named: fileName, withExtension: ext, in: bundle)
    }
    func downloadDocument(from remoteURL: URL) async throws -> PDFDocument { try await helper.downloadDocument(from: remoteURL) }
    func unloadDocument() { helper.unloadDocument() }
    func previewView(displayMode: PDFDisplayMode, autoScales: Bool) throws -> PDFView {
        try helper.previewView(displayMode: displayMode, autoScales: autoScales)
    }
    func allFields() throws -> [PDFAnnotation] { try helper.allFields() }
    func fields(onPage pageIndex: Int) throws -> [PDFAnnotation] { try helper.fields(onPage: pageIndex) }
    func field(named name: String) throws -> PDFAnnotation { try helper.field(named: name) }
    func allFieldNames() throws -> [String] { try helper.allFieldNames() }
    func allFieldValues() throws -> [String: String] { try helper.allFieldValues() }
    func addField(named name: String, type: PDFFormFieldType, bounds: CGRect, onPage pageIndex: Int, defaultValue: String?) throws {
        try helper.addField(named: name, type: type, bounds: bounds, onPage: pageIndex, defaultValue: defaultValue)
    }
    func removeField(named name: String) throws { try helper.removeField(named: name) }
    func removeAllFields() throws { try helper.removeAllFields() }
    func updateFieldValue(named name: String, value: String) throws { try helper.updateFieldValue(named: name, value: value) }
    func updateFieldBounds(named name: String, newBounds: CGRect) throws { try helper.updateFieldBounds(named: name, newBounds: newBounds) }
    func updateFieldValues(_ fieldValues: [String: String]) throws -> [String] { try helper.updateFieldValues(fieldValues) }
    func saveDraft(to url: URL?) throws -> URL { try helper.saveDraft(to: url) }
    func reopenLastDraft() throws -> PDFDocument { try helper.reopenLastDraft() }
    func saveFlattened(to url: URL) throws -> URL { try helper.saveFlattened(to: url) }
    func addSignatureImage(_ image: UIImage, toFieldNamed fieldName: String) throws { try helper.addSignatureImage(image, toFieldNamed: fieldName) }
    func isSignatureApplied(toFieldNamed fieldName: String) -> Bool { helper.isSignatureApplied(toFieldNamed: fieldName) }
    func listDrafts(fileManager: FileManager) -> [URL] { helper.listDrafts(fileManager: fileManager) }
    func deleteDraft(at url: URL, fileManager: FileManager) throws { try helper.deleteDraft(at: url, fileManager: fileManager) }
    func deleteAllDrafts(fileManager: FileManager) throws { try helper.deleteAllDrafts(fileManager: fileManager) }
}
