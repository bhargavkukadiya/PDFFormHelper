import CoreGraphics
import Foundation

/// Fields that were taken off the pages since the file was opened.
struct RemovedFields {
    var names: Set<String> = []
    /// Where they were. Names cannot be read in a protected file, but positions can.
    var bounds: [CGRect] = []
}

/// The changes that complete the form of a PDF.
struct FormRepair {
    /// Bytes to add at the end of the file.
    fileprivate(set) var appended = Data()
    /// Objects of removed fields, which are overwritten so that their values cannot be read any more.
    fileprivate(set) var erased: [Range<Int>] = []

    var isEmpty: Bool { appended.isEmpty && erased.isEmpty }

    func apply(to data: inout Data) {
        for range in erased {
            let start = data.startIndex + range.lowerBound
            data.replaceSubrange(start..<(start + range.count), with: Self.emptyObject(length: range.count))
        }
        data.append(appended)
    }

    func apply(to file: FileHandle) throws {
        for range in erased {
            try file.seek(toOffset: UInt64(range.lowerBound))
            try file.write(contentsOf: Self.emptyObject(length: range.count))
        }
        try file.seekToEnd()
        try file.write(contentsOf: appended)
    }

    /// A `null` object that takes up the same space, so everything after it stays in place.
    private static func emptyObject(length: Int) -> Data {
        Data("null".utf8) + Data(repeating: UInt8(ascii: " "), count: length - 4)
    }
}

/// Repairs the form structure of a PDF written by PDFKit, so that other software can read it.
///
/// PDFKit saves the fields added to a page but does not list them for the document, saves every radio
/// button as a field of its own, and keeps fields that were removed from the page in the form. This
/// adds the document-level list (`/AcroForm /Fields`), gathers radio buttons into one field per
/// group, and takes removed fields out. Apart from erased fields, the original bytes stay untouched:
/// new objects go after them as an incremental update.
enum AcroFormRepair {

    /// Works out the changes for `data`. They are empty when nothing needs to change or the file is
    /// not laid out the way PDFKit writes it. The file is read in place, so `data` can be memory-mapped.
    static func repair(for data: Data, removed: RemovedFields) -> FormRepair {
        guard let marker = data.range(of: Data("startxref".utf8), options: .backwards) else { return FormRepair() }
        let position = data.distance(from: data.startIndex, to: marker.upperBound)
        return data.withUnsafeBytes { bytes in
            guard let file = PDFFileReader(bytes, startOfTablePosition: position) else { return FormRepair() }
            return repair(file, removed: removed)
        }
    }

    private static func repair(_ original: PDFFileReader, removed: RemovedFields) -> FormRepair {
        var file = original
        guard let rootReference = file.trailer["Root"]?.reference,
              let catalog = file.object(rootReference) else { return FormRepair() }

        var update = PDFUpdate(file: file)
        // Strings and streams are encrypted per object in a protected file, so they cannot be moved
        // into new objects without the key. Its fields stay the way PDFKit wrote them.
        if !file.isProtected { file.separateInlineWidgets(in: catalog, update: &update) }
        let widgets = file.widgets(in: catalog)

        let form = file.resolve(catalog["AcroForm"])
        let listed = file.resolve(form?["Fields"])?.elements.compactMap(\.reference) ?? []
        let removal = FieldRemoval(of: removed, from: listed, widgets: Set(widgets), in: file, update: &update)
        let groups = file.isProtected ? [:] : RadioGrouping.group(widgets, in: file, update: &update)
        let topLevel = widgets.compactMap { file.topLevelField(of: groups[$0] ?? $0) ?? groups[$0] }

        var fields: [PDFReference] = []
        var seen: Set<PDFReference> = []
        for field in listed.filter({ !removal.isRemoved($0) }).map({ groups[$0] ?? $0 }) + topLevel where seen.insert(field).inserted {
            fields.append(field)
        }

        var changes: [(String, Data?)] = []
        if fields != listed { changes.append(("Fields", PDFValue.array(fields.map(\.text)))) }
        if let order = file.resolve(form?["CO"])?.elements.compactMap(\.reference), order.contains(where: removal.isRemoved) {
            changes.append(("CO", PDFValue.array(order.filter { !removal.isRemoved($0) }.map(\.text))))
        }
        if !changes.isEmpty {
            let newForm = file.dictionary(form, setting: changes)
            if let formReference = catalog["AcroForm"]?.reference, form != nil {
                update.set(formReference, to: newForm)
            } else {
                update.set(rootReference, to: file.dictionary(catalog, setting: [("AcroForm", newForm)]))
            }
        }
        return FormRepair(appended: update.data(), erased: removal.erasableRanges(after: update))
    }
}

// MARK: - Removed fields

/// Takes removed fields out of the form. PDFKit only takes them off the page.
private struct FieldRemoval {

    private let file: PDFFileReader
    private let removed: RemovedFields
    private let widgets: Set<PDFReference>
    /// Removed fields and everything nested in them.
    private var fields: Set<PDFReference> = []

    init(of removed: RemovedFields, from listed: [PDFReference], widgets: Set<PDFReference>, in file: PDFFileReader, update: inout PDFUpdate) {
        self.file = file
        self.removed = removed
        self.widgets = widgets

        var pending = listed
        var visited: Set<PDFReference> = []
        while let field = pending.popLast() {
            guard visited.insert(field).inserted, let dictionary = file.object(field) else { continue }
            let kids = file.resolve(dictionary["Kids"])?.elements.compactMap(\.reference) ?? []
            if fields.contains(field) || isRemoved(field) {
                fields.insert(field)
                fields.formUnion(kids)
            } else if kids.contains(where: { isRemoved($0) }) {
                let kept = kids.indices.filter { !isRemoved(kids[$0]) }
                var changes: [(String, Data?)] = [("Kids", PDFValue.array(kept.map { kids[$0].text }))]
                // Labels are matched to /Kids by position.
                if let labels = file.resolve(dictionary["Opt"])?.elements, labels.count == kids.count {
                    changes.append(("Opt", PDFValue.array(kept.map { file.source(labels[$0].range) })))
                }
                update.set(field, to: file.dictionary(dictionary, setting: changes))
            }
            pending.append(contentsOf: kids)
        }
    }

    func isRemoved(_ field: PDFReference) -> Bool { isRemoved(field, depth: 0) }

    /// A widget that is on no page counts as removed only if it is one of the fields that were taken
    /// off, because some tools keep hidden data in such widgets.
    private func isRemoved(_ field: PDFReference, depth: Int) -> Bool {
        guard depth < PDFScanner.maximumDepth else { return false }
        guard let dictionary = file.object(field) else { return true }
        if let kids = file.resolve(dictionary["Kids"])?.elements.compactMap(\.reference), !kids.isEmpty {
            return kids.allSatisfy { isRemoved($0, depth: depth + 1) }
        }
        guard dictionary["Subtype"]?.name == "Widget", !widgets.contains(field) else { return false }
        guard file.isProtected else { return removed.names.contains(file.fullName(of: field)) }
        guard let bounds = file.rectangle(dictionary["Rect"]) else { return false }
        return removed.bounds.contains { other in
            abs(other.minX - bounds.minX) < 0.1 && abs(other.minY - bounds.minY) < 0.1
                && abs(other.width - bounds.width) < 0.1 && abs(other.height - bounds.height) < 0.1
        }
    }

    /// The bytes of the removed fields and of whatever only they used, such as their pictures.
    func erasableRanges(after update: PDFUpdate) -> [Range<Int>] {
        guard !fields.isEmpty else { return [] }

        var inUse: Set<PDFReference> = []
        var pending = file.trailer.references()
        while let reference = pending.popLast() {
            guard !fields.contains(reference), inUse.insert(reference).inserted else { continue }
            pending.append(contentsOf: update.references(in: reference) ?? file.object(reference)?.references() ?? [])
        }

        var erasable = fields
        pending = fields.flatMap { file.object($0)?.references(except: ["Parent", "P", "Kids"]) ?? [] }
        while let reference = pending.popLast() {
            guard !inUse.contains(reference), erasable.insert(reference).inserted else { continue }
            pending.append(contentsOf: file.object(reference)?.references() ?? [])
        }
        return erasable.compactMap(file.objectRange).filter { $0.count >= 4 }.sorted { $0.lowerBound < $1.lowerBound }
    }
}

// MARK: - Radio groups

/// Gathers the radio buttons that share a field name under one parent field, which holds the name
/// and the selected state. Each button then lists its own state among its appearances.
private enum RadioGrouping {

    private struct Button {
        let reference: PDFReference
        let dictionary: PDFValue
        /// The field the button belongs to: its parent, or itself if it was saved as its own field.
        let field: PDFReference
        let state: String
        /// The state as a PDF name, spelled like in the file if it is still there.
        let stateToken: Data
        let isOn: Bool
        /// The one appearance PDFKit wrote for the current state, or `nil` if there is one per state.
        let look: PDFReference?
    }

    private static let radioFlag = 1 << 15

    /// Returns the parent field of every button that was regrouped.
    static func group(_ widgets: [PDFReference], in file: PDFFileReader, update: inout PDFUpdate) -> [PDFReference: PDFReference] {
        var names: [String] = []
        var members: [String: [Button?]] = [:]
        for widget in widgets {
            guard isRadioButton(widget, in: file) else { continue }
            let name = file.fullName(of: widget)
            if members[name] == nil { names.append(name) }
            members[name, default: []].append(button(widget, in: file))
        }

        var parents: [PDFReference: PDFReference] = [:]
        for name in names {
            let buttons = members[name, default: []].compactMap { $0 }
            // Leave a group alone if part of it is not understood, or if PDFKit did not touch it.
            guard buttons.count == members[name]?.count, buttons.contains(where: { $0.look != nil }) else { continue }
            let parent = write(buttons, in: file, update: &update)
            buttons.forEach { parents[$0.reference] = parent }
        }
        return parents
    }

    private static func isRadioButton(_ widget: PDFReference, in file: PDFFileReader) -> Bool {
        file.inherited("FT", by: widget)?.name == "Btn" && (file.inherited("Ff", by: widget)?.integer ?? 0) & radioFlag != 0
    }

    private static func button(_ widget: PDFReference, in file: PDFFileReader) -> Button? {
        guard let dictionary = file.object(widget),
              let normal = file.resolve(dictionary["AP"])?["N"], let looks = file.resolve(normal) else { return nil }
        // A field nested in another one would lose part of its name if it were moved.
        let isOwnField = dictionary["T"] != nil
        guard let field = isOwnField ? widget : dictionary["Parent"]?.reference,
              !(isOwnField && dictionary["Parent"] != nil) else { return nil }

        let isSingleLook = looks["BBox"] != nil
        let statesWithLook = isSingleLook ? [] : looks.entries.filter { $0.key != "Off" }
        guard let state = stateName(dictionary["PDFFormHelperButtonState"], in: file) ?? statesWithLook.first?.key,
              !isSingleLook || normal.reference != nil else { return nil }

        return Button(
            reference: widget, dictionary: dictionary, field: field, state: state,
            stateToken: statesWithLook.first { $0.key == state }.map { file.source($0.keyRange) } ?? PDFValue.name(state),
            isOn: stateName(file.inherited("V", by: widget), in: file) == state,
            look: isSingleLook ? normal.reference : nil
        )
    }

    /// PDFKit reads the UTF-8 names in a PDF as Latin-1, so "Bär" comes back as "BÃ¤r". This undoes it.
    private static func stateName(_ value: PDFValue?, in file: PDFFileReader) -> String? {
        guard let text = file.text(value) else { return nil }
        return text.data(using: .isoLatin1).flatMap { String(data: $0, encoding: .utf8) } ?? text
    }

    private static func write(_ unordered: [Button], in file: PDFFileReader, update: inout PDFUpdate) -> PDFReference {
        let existing = unordered.first { $0.field != $0.reference }?.field
        let existingField = existing.flatMap(file.object)
        let existingKids = file.resolve(existingField?["Kids"])?.elements.compactMap(\.reference) ?? []
        // Labels are matched to /Kids by position, so buttons keep their place and new ones go last.
        let buttons = existingKids.compactMap { kid in unordered.first { $0.reference == kid } }
            + unordered.filter { !existingKids.contains($0.reference) }

        let parent = existing ?? update.newReference()
        var shared: [(String, Data?)] = [
            ("V", buttons.first(where: \.isOn)?.stateToken ?? PDFValue.name("Off")),
            ("Kids", PDFValue.array(buttons.map(\.reference.text)))
        ]
        if existingField != nil {
            if let labels = file.resolve(existingField?["Opt"])?.elements, labels.count == existingKids.count {
                let list = buttons.map { button in
                    existingKids.firstIndex(of: button.reference).map { file.source(labels[$0].range) } ?? PDFValue.string(button.state)
                }
                shared.append(("Opt", PDFValue.array(list)))
            }
            update.set(parent, to: file.dictionary(existingField, setting: shared))
        } else {
            let first = buttons[0].dictionary
            let own = ["FT", "Ff", "T"].map { key in (key, first[key].map { file.source($0.range) }) }
            update.set(parent, to: file.dictionary(nil, setting: own + shared))
        }

        for button in buttons {
            var entries: [(String, Data?)] = [
                ("T", nil), ("FT", nil), ("Ff", nil), ("V", nil),
                ("Parent", Data(parent.text.utf8)),
                ("AS", button.isOn ? button.stateToken : PDFValue.name("Off"))
            ]
            if let look = button.look {
                let on = button.isOn ? look : selectedLook(over: look, in: file, update: &update)
                let off = button.isOn ? unselectedLook(for: look, among: buttons, in: file, update: &update) : look
                var states = Data("<< /N << ".utf8) + button.stateToken + Data(" \(on.text)".utf8)
                if let off { states += Data(" /Off \(off.text)".utf8) }
                entries.append(("AP", states + Data(" >> >>".utf8)))
            }
            update.set(button.reference, to: file.dictionary(button.dictionary, setting: entries))
        }
        return parent
    }

    /// PDFKit only draws the current state, so the selected look of the other buttons is made by
    /// putting a dot on their unselected one.
    private static func selectedLook(over look: PDFReference, in file: PDFFileReader, update: inout PDFUpdate) -> PDFReference {
        guard let box = file.pictureBox(look) else { return look }
        let dot = circle(in: box.rect, radius: min(box.rect.width, box.rect.height) / 4)
        return picture("q /Look Do Q 0 g\n\(dot) f", box: box.source, resources: "/XObject << /Look \(look.text) >>", update: &update)
    }

    /// The unselected look of a selected button: the one of another button if it has the same size,
    /// otherwise a plain circle like the one PDFKit draws.
    private static func unselectedLook(for look: PDFReference, among buttons: [Button], in file: PDFFileReader, update: inout PDFUpdate) -> PDFReference? {
        guard let box = file.pictureBox(look) else { return nil }
        for button in buttons where !button.isOn {
            if let other = button.look, file.pictureBox(other)?.rect.size == box.rect.size { return other }
        }
        let outline = circle(in: box.rect, radius: max(0, min(box.rect.width, box.rect.height) / 2 - 0.5))
        return picture("0.95 g 0 G 1 w\n\(outline) b", box: box.source, resources: "", update: &update)
    }

    private static func picture(_ drawing: String, box: Data, resources: String, update: inout PDFUpdate) -> PDFReference {
        var stream = Data("<< /Type /XObject /Subtype /Form /BBox ".utf8)
        stream.append(box)
        stream.append(Data(" /Resources << \(resources) >> /Length \(drawing.utf8.count) >>\nstream\n\(drawing)\nendstream".utf8))
        let reference = update.newReference()
        update.set(reference, to: stream)
        return reference
    }

    /// Path operators for a circle in the middle of `rect`.
    private static func circle(in rect: CGRect, radius: Double) -> String {
        let bend = radius * 0.5523
        func point(_ dx: Double, _ dy: Double) -> String {
            String(format: "%.3f %.3f", locale: Locale(identifier: "en_US_POSIX"), rect.midX + dx, rect.midY + dy)
        }
        return [
            "\(point(radius, 0)) m",
            "\(point(radius, bend)) \(point(bend, radius)) \(point(0, radius)) c",
            "\(point(-bend, radius)) \(point(-radius, bend)) \(point(-radius, 0)) c",
            "\(point(-radius, -bend)) \(point(-bend, -radius)) \(point(0, -radius)) c",
            "\(point(bend, -radius)) \(point(radius, -bend)) \(point(radius, 0)) c"
        ].joined(separator: "\n")
    }
}

// MARK: - Writing

/// New and changed objects, written after the end of the original file.
private struct PDFUpdate {

    private let file: PDFFileReader
    private var objects: [PDFReference: Data] = [:]
    private var nextNumber: Int

    init(file: PDFFileReader) {
        self.file = file
        nextNumber = max(file.trailer["Size"]?.integer ?? 0, file.highestObjectNumber + 1)
    }

    mutating func newReference() -> PDFReference {
        defer { nextNumber += 1 }
        return PDFReference(number: nextNumber, generation: 0)
    }

    mutating func set(_ reference: PDFReference, to body: Data) {
        objects[reference] = body
    }

    /// What the new version of an object refers to, or `nil` if it has not changed.
    func references(in reference: PDFReference) -> [PDFReference]? {
        objects[reference].map { body in
            body.withUnsafeBytes { bytes in
                var scanner = PDFScanner(bytes: bytes, position: 0)
                return scanner.value()?.references() ?? []
            }
        }
    }

    /// The update as bytes to append to the original file.
    func data() -> Data {
        guard !objects.isEmpty else { return Data() }
        var result = Data("\n".utf8)
        var table = "xref\n0 1\n0000000000 65535 f \n"
        for (reference, body) in objects.sorted(by: { $0.key.number < $1.key.number }) {
            table += "\(reference.number) 1\n" + String(format: "%010d %05d n \n", file.count + result.count, reference.generation)
            result.append(Data("\(reference.number) \(reference.generation) obj\n".utf8))
            result.append(body)
            result.append(Data("\nendobj\n".utf8))
        }
        let tableOffset = file.count + result.count
        result.append(Data("\(table)trailer\n".utf8))
        result.append(file.dictionary(file.trailer, setting: [
            ("Size", Data("\(nextNumber)".utf8)), ("Prev", Data("\(file.startOfTable)".utf8))
        ]))
        result.append(Data("\nstartxref\n\(tableOffset)\n%%EOF\n".utf8))
        return result
    }
}

// MARK: - Reading

private struct PDFReference: Hashable {
    let number: Int
    let generation: Int

    var text: String { "\(number) \(generation) R" }
}

/// A parsed PDF value that remembers which bytes it came from, so it can be copied unchanged.
private struct PDFValue {
    struct Entry {
        let key: String
        let keyRange: Range<Int>
        let value: PDFValue
    }

    enum Kind {
        case dictionary([Entry])
        case array([PDFValue])
        case reference(PDFReference)
        case integer(Int)
        case real(Double)
        case name(String)
        case string([UInt8])
        case other
    }

    let kind: Kind
    let range: Range<Int>

    var entries: [Entry] {
        if case .dictionary(let entries) = kind { return entries }
        return []
    }
    var elements: [PDFValue] {
        if case .array(let elements) = kind { return elements }
        return []
    }
    var reference: PDFReference? {
        if case .reference(let reference) = kind { return reference }
        return nil
    }
    var integer: Int? {
        if case .integer(let integer) = kind { return integer }
        return nil
    }
    var name: String? {
        if case .name(let name) = kind { return name }
        return nil
    }

    var number: Double? {
        if case .real(let real) = kind { return real }
        return integer.map(Double.init)
    }

    subscript(key: String) -> PDFValue? { entries.first { $0.key == key }?.value }

    /// Every object this value refers to, however deeply nested.
    func references(except keys: Set<String> = []) -> [PDFReference] {
        switch kind {
        case .reference(let reference): return [reference]
        case .array(let elements): return elements.flatMap { $0.references() }
        case .dictionary(let entries): return entries.filter { !keys.contains($0.key) }.flatMap { $0.value.references() }
        default: return []
        }
    }

    static func array(_ elements: [String]) -> Data { array(elements.map { Data($0.utf8) }) }

    static func array(_ elements: [Data]) -> Data {
        Data("[ ".utf8) + elements.joined(separator: Data(" ".utf8)) + Data(" ]".utf8)
    }

    /// A PDF text string.
    static func string(_ text: String) -> Data {
        guard text.utf8.allSatisfy({ (32..<127).contains($0) }) else {
            return Data("<FEFF\(text.utf16.map { String(format: "%04X", $0) }.joined())>".utf8)
        }
        let escaped = text.map { "\\()".contains($0) ? "\\\($0)" : String($0) }.joined()
        return Data("(\(escaped))".utf8)
    }

    /// A PDF name, with everything but plain characters escaped.
    static func name(_ text: String) -> Data {
        let plain = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.".utf8)
        return Data(("/" + text.utf8.map { plain.contains($0) ? String(UnicodeScalar($0)) : String(format: "#%02X", $0) }.joined()).utf8)
    }
}

/// Reads just enough of a PDF with classic cross-reference tables to follow its form fields.
private struct PDFFileReader {

    let trailer: PDFValue
    private let bytes: UnsafeRawBufferPointer
    let startOfTable: Int
    private var offsets: [Int: (offset: Int, generation: Int)] = [:]
    /// Widgets that got an object of their own, by reference and by where they start in the file.
    private var separated: [PDFReference: PDFValue] = [:]
    private var separatedReferences: [Int: PDFReference] = [:]

    var count: Int { bytes.count }
    var isProtected: Bool { trailer["Encrypt"] != nil }

    /// The bytes must stay valid for as long as the reader is used.
    init?(_ bytes: UnsafeRawBufferPointer, startOfTablePosition: Int) {
        self.bytes = bytes
        var scanner = PDFScanner(bytes: bytes, position: startOfTablePosition)
        guard let start = scanner.value()?.integer else { return nil }
        startOfTable = start

        var newestTrailer: PDFValue?
        var next: Int? = start
        var visited: Set<Int> = []
        while let table = next {
            guard visited.insert(table).inserted, bytes.indices.contains(table) else { return nil }
            scanner.position = table
            guard scanner.keyword("xref") else { return nil }
            while !scanner.keyword("trailer") {
                guard let first = scanner.value()?.integer, let count = scanner.value()?.integer,
                      first >= 0, count >= 0, count <= bytes.count, first <= Int(Int32.max) else { return nil }
                for number in first..<(first + count) {
                    guard let offset = scanner.value()?.integer, let generation = scanner.value()?.integer else { return nil }
                    if scanner.keyword("n") {
                        if offsets[number] == nil { offsets[number] = (offset, generation) }
                    } else if !scanner.keyword("f") {
                        return nil
                    }
                }
            }
            guard let dictionary = scanner.value(), dictionary["XRefStm"] == nil else { return nil }
            newestTrailer = newestTrailer ?? dictionary
            next = dictionary["Prev"]?.integer
        }
        guard let newestTrailer else { return nil }
        trailer = newestTrailer
    }

    func object(_ reference: PDFReference) -> PDFValue? {
        if let widget = separated[reference] { return widget }
        guard let entry = offsets[reference.number], entry.generation == reference.generation,
              bytes.indices.contains(entry.offset) else { return nil }
        var scanner = PDFScanner(bytes: bytes, position: entry.offset)
        guard scanner.value()?.integer == reference.number, scanner.value()?.integer == reference.generation,
              scanner.keyword("obj") else { return nil }
        return scanner.value()
    }

    func resolve(_ value: PDFValue?) -> PDFValue? {
        guard let reference = value?.reference else { return value }
        return object(reference)
    }

    var highestObjectNumber: Int { offsets.keys.max() ?? 0 }

    private func pages(in catalog: PDFValue) -> [(reference: PDFReference, dictionary: PDFValue)] {
        var pages: [(reference: PDFReference, dictionary: PDFValue)] = []
        var seen: Set<PDFReference> = []
        var pending = [catalog["Pages"]?.reference].compactMap { $0 }
        while let reference = pending.popLast() {
            guard seen.insert(reference).inserted, let node = object(reference) else { continue }
            if let kids = resolve(node["Kids"]) {
                pending.append(contentsOf: kids.elements.compactMap(\.reference).reversed())
            } else {
                pages.append((reference, node))
            }
        }
        return pages
    }

    /// Every widget in page order.
    func widgets(in catalog: PDFValue) -> [PDFReference] {
        var widgets: [PDFReference] = []
        var seen: Set<PDFReference> = []
        for page in pages(in: catalog) {
            for annotation in resolve(page.dictionary["Annots"])?.elements ?? [] {
                guard let reference = annotation.reference ?? separatedReferences[annotation.range.lowerBound],
                      object(reference)?["Subtype"]?.name == "Widget", seen.insert(reference).inserted else { continue }
                widgets.append(reference)
            }
        }
        return widgets
    }

    /// Fields can only be listed by reference, so widgets written directly inside a page's list of
    /// annotations get an object of their own.
    mutating func separateInlineWidgets(in catalog: PDFValue, update: inout PDFUpdate) {
        for page in pages(in: catalog) {
            guard let annotations = resolve(page.dictionary["Annots"])?.elements,
                  annotations.contains(where: Self.isInlineWidget) else { continue }
            let list = annotations.map { annotation -> Data in
                guard Self.isInlineWidget(annotation) else { return source(annotation.range) }
                let start = annotation.range.lowerBound
                let reference = separatedReferences[start] ?? update.newReference()
                separatedReferences[start] = reference
                separated[reference] = annotation
                update.set(reference, to: source(annotation.range))
                return Data(reference.text.utf8)
            }
            let newList = PDFValue.array(list)
            if let listReference = page.dictionary["Annots"]?.reference {
                update.set(listReference, to: newList)
            } else {
                update.set(page.reference, to: dictionary(page.dictionary, setting: [("Annots", newList)]))
            }
        }
    }

    private static func isInlineWidget(_ annotation: PDFValue) -> Bool {
        annotation["Subtype"]?.name == "Widget"
    }

    /// Where a picture is drawn, as numbers and as written in the file.
    func pictureBox(_ picture: PDFReference) -> (rect: CGRect, source: Data)? {
        guard let box = resolve(object(picture)?["BBox"]), let rect = rectangle(box) else { return nil }
        return (rect, source(box.range))
    }

    func rectangle(_ value: PDFValue?) -> CGRect? {
        guard let elements = resolve(value)?.elements, elements.count == 4 else { return nil }
        let corners = elements.compactMap(\.number)
        guard corners.count == 4 else { return nil }
        return CGRect(x: corners[0], y: corners[1], width: corners[2] - corners[0], height: corners[3] - corners[1]).standardized
    }

    /// The bytes between `obj` and `endobj`, including the data of a stream.
    func objectRange(_ reference: PDFReference) -> Range<Int>? {
        guard separated[reference] == nil, let value = object(reference) else { return nil }
        var scanner = PDFScanner(bytes: bytes, position: value.range.upperBound)
        guard scanner.keyword("stream") else { return value.range }
        if let length = resolve(value["Length"])?.integer, length >= 0, length <= bytes.count - scanner.position {
            var end = scanner
            end.skipLineBreak()
            end.position += length
            if end.position <= bytes.count, end.keyword("endstream") { return value.range.lowerBound..<end.position }
        }
        guard scanner.skip(past: "endstream") else { return nil }
        return value.range.lowerBound..<scanner.position
    }

    /// The outermost field around `field`, or `nil` if it has no name.
    func topLevelField(of field: PDFReference) -> PDFReference? {
        guard let top = lineage(of: field).last, object(top)?["T"] != nil else { return nil }
        return top
    }

    /// The field name including the names of the fields around it, such as `address.street`.
    func fullName(of field: PDFReference) -> String {
        lineage(of: field).reversed().compactMap { text(object($0)?["T"]) }.joined(separator: ".")
    }

    /// Looks a value up on the field itself, then on the fields around it.
    func inherited(_ key: String, by field: PDFReference) -> PDFValue? {
        lineage(of: field).lazy.compactMap { resolve(object($0)?[key]) }.first
    }

    private func lineage(of field: PDFReference) -> [PDFReference] {
        var lineage = [field]
        while let parent = object(lineage[lineage.count - 1])?["Parent"]?.reference, !lineage.contains(parent) {
            lineage.append(parent)
        }
        return lineage
    }

    /// The text of a string or name.
    func text(_ value: PDFValue?) -> String? {
        switch resolve(value)?.kind {
        case .name(let name): return name
        case .string(let bytes):
            if bytes.starts(with: [0xFE, 0xFF]) { return String(bytes: bytes.dropFirst(2), encoding: .utf16BigEndian) }
            if bytes.starts(with: [0xFF, 0xFE]) { return String(bytes: bytes.dropFirst(2), encoding: .utf16LittleEndian) }
            if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: bytes.dropFirst(3), as: UTF8.self) }
            return String(bytes: bytes, encoding: .isoLatin1)
        default: return nil
        }
    }

    // MARK: Copying

    func source(_ range: Range<Int>) -> Data { Data(bytes[range]) }

    /// Copies a dictionary byte for byte, except for the given entries. A `nil` value removes one.
    func dictionary(_ dictionary: PDFValue?, setting changes: [(key: String, value: Data?)]) -> Data {
        var result = Data("<< ".utf8)
        func append(_ key: Data, _ value: Data) {
            result.append(key)
            result.append(Data(" ".utf8))
            result.append(value)
            result.append(Data(" ".utf8))
        }
        for entry in dictionary?.entries ?? [] where !changes.contains(where: { $0.key == entry.key }) {
            append(source(entry.keyRange), source(entry.value.range))
        }
        for change in changes {
            if let value = change.value { append(PDFValue.name(change.key), value) }
        }
        result.append(Data(">>".utf8))
        return result
    }
}

private struct PDFScanner {

    static let maximumDepth = 64

    let bytes: UnsafeRawBufferPointer
    var position: Int

    private static let whitespace = Set<UInt8>([0, 9, 10, 12, 13, 32])
    private static let delimiters = Set("()<>[]{}/%".utf8)

    private var current: UInt8? { position < bytes.count ? bytes[position] : nil }

    /// Consumes `word` if it comes next as a whole token.
    mutating func keyword(_ word: String) -> Bool {
        let start = position
        skipSpace()
        if token().elementsEqual(word.utf8) { return true }
        position = start
        return false
    }

    mutating func value(depth: Int = 0) -> PDFValue? {
        guard depth < Self.maximumDepth else { return nil }
        skipSpace()
        let start = position
        guard let kind = kind(depth: depth) else { return nil }
        return PDFValue(kind: kind, range: start..<position)
    }

    private mutating func kind(depth: Int) -> PDFValue.Kind? {
        switch current {
        case UInt8(ascii: "<"):
            position += 1
            guard current == UInt8(ascii: "<") else { return hexString().map { .string($0) } }
            position += 1
            var entries: [PDFValue.Entry] = []
            while true {
                skipSpace()
                if current == UInt8(ascii: ">") {
                    position += 2
                    return position <= bytes.count ? .dictionary(entries) : nil
                }
                guard let key = value(depth: depth + 1), let name = key.name, let entry = value(depth: depth + 1) else { return nil }
                entries.append(PDFValue.Entry(key: name, keyRange: key.range, value: entry))
            }
        case UInt8(ascii: "["):
            position += 1
            var elements: [PDFValue] = []
            while true {
                skipSpace()
                if current == UInt8(ascii: "]") {
                    position += 1
                    return .array(elements)
                }
                guard let element = value(depth: depth + 1) else { return nil }
                elements.append(element)
            }
        case UInt8(ascii: "("):
            return literalString().map { .string($0) }
        case UInt8(ascii: "/"):
            position += 1
            return .name(Self.unescapedName(token()))
        default:
            let word = token()
            guard !word.isEmpty else { return nil }
            let text = String(decoding: word, as: UTF8.self)
            guard let integer = Int(text) else { return Double(text).map { .real($0) } ?? .other }
            return referenceTail(number: integer).map { .reference($0) } ?? .integer(integer)
        }
    }

    /// After an integer, consumes `generation R` if that is what follows.
    private mutating func referenceTail(number: Int) -> PDFReference? {
        let start = position
        skipSpace()
        if let generation = Int(String(decoding: token(), as: UTF8.self)), generation >= 0, keyword("R") {
            return PDFReference(number: number, generation: generation)
        }
        position = start
        return nil
    }

    private mutating func token() -> Slice<UnsafeRawBufferPointer> {
        let start = position
        while let byte = current, !Self.whitespace.contains(byte), !Self.delimiters.contains(byte) { position += 1 }
        return bytes[start..<position]
    }

    private mutating func skipSpace() {
        while let byte = current {
            if byte == UInt8(ascii: "%") {
                while let next = current, next != 10, next != 13 { position += 1 }
            } else if Self.whitespace.contains(byte) {
                position += 1
            } else {
                return
            }
        }
    }

    /// Skips the line break that separates `stream` from its data.
    mutating func skipLineBreak() {
        if current == 13 { position += 1 }
        if current == 10 { position += 1 }
    }

    mutating func skip(past word: String) -> Bool {
        let word = Array(word.utf8)
        while position + word.count <= bytes.count {
            if bytes[position] == word[0], bytes[position..<(position + word.count)].elementsEqual(word) {
                position += word.count
                return true
            }
            position += 1
        }
        return false
    }

    /// Turns `#20` and the like back into the bytes they stand for. Names are meant to be UTF-8, but
    /// some older software writes Latin-1.
    private static func unescapedName(_ token: Slice<UnsafeRawBufferPointer>) -> String {
        var bytes: [UInt8] = []
        var rest = token
        while let byte = rest.popFirst() {
            if byte == UInt8(ascii: "#"), rest.count >= 2, let value = UInt8(String(decoding: rest.prefix(2), as: UTF8.self), radix: 16) {
                bytes.append(value)
                rest = rest.dropFirst(2)
            } else {
                bytes.append(byte)
            }
        }
        return String(bytes: bytes, encoding: .utf8) ?? String(bytes: bytes, encoding: .isoLatin1) ?? ""
    }

    private mutating func hexString() -> [UInt8]? {
        var digits: [UInt8] = []
        while let byte = current {
            position += 1
            if byte == UInt8(ascii: ">") {
                if digits.count % 2 == 1 { digits.append(0) }
                return stride(from: 0, to: digits.count, by: 2).map { digits[$0] << 4 | digits[$0 + 1] }
            }
            if let digit = Character(UnicodeScalar(byte)).hexDigitValue { digits.append(UInt8(digit)) }
        }
        return nil
    }

    private mutating func literalString() -> [UInt8]? {
        var result: [UInt8] = []
        var depth = 0
        while let byte = current {
            position += 1
            switch byte {
            case UInt8(ascii: "\\"):
                result.append(contentsOf: escapedBytes())
                continue
            case UInt8(ascii: "("):
                depth += 1
                if depth == 1 { continue }
            case UInt8(ascii: ")"):
                depth -= 1
                if depth == 0 { return result }
            default: break
            }
            result.append(byte)
        }
        return nil
    }

    /// Reads what follows a backslash in a literal string.
    private mutating func escapedBytes() -> [UInt8] {
        guard let byte = current else { return [] }
        let octalDigits = UInt8(ascii: "0")...UInt8(ascii: "7")
        if octalDigits.contains(byte) {
            var value = 0
            for _ in 0..<3 {
                guard let digit = current, octalDigits.contains(digit) else { break }
                value = value * 8 + Int(digit - UInt8(ascii: "0"))
                position += 1
            }
            return [UInt8(truncatingIfNeeded: value)]
        }
        position += 1
        switch byte {
        case UInt8(ascii: "n"): return [10]
        case UInt8(ascii: "r"): return [13]
        case UInt8(ascii: "t"): return [9]
        case UInt8(ascii: "b"): return [8]
        case UInt8(ascii: "f"): return [12]
        case 13:
            if current == 10 { position += 1 }
            return []
        case 10: return []
        default: return [byte]
        }
    }
}
