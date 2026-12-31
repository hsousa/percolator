import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// The published panel schemas (#1431) against the types that read panels: every property each side knows, every sample
/// decoding back to itself, the gallery valid, and the committed copies current. Regenerate the website's copies after a
/// change: `PERCOLATOR_RECORD_SCHEMAS=1 scripts/test.sh PercolatorCore --filter PanelSchemaTests`.
@Suite(.timeLimit(.minutes(1))) struct PanelSchemaTests {
    static let checkout = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let tree = SchemaValidator(root: PanelSchema.tree)
    static let manifest = SchemaValidator(root: PanelSchema.manifest)

    // MARK: - The schemas themselves

    @Test func theSchemasUseOnlyKeywordsTheTestsCheckAndEveryReferenceResolves() {
        for (name, schema) in PanelSchema.files {
            let validator = SchemaValidator(root: schema)
            Self.walkSchemas(schema) { node in
                let unknown = Set(node.keys).subtracting(SchemaValidator.keywords)
                #expect(unknown.isEmpty, "\(name) uses \(unknown)")
                if let ref = node["$ref"] { #expect(validator.resolve(.object(["$ref": ref])) != .null, "\(name): \(ref)") }
            }
            #expect(schema["$id"] == .string(PanelSchema.baseURL + name))
        }
    }

    @Test func everyDefinitionsSamplesMatchIt() {
        for validator in [Self.tree, Self.manifest] {
            let samples = SchemaSamples(validator: validator)
            for (name, definition) in validator.root["$defs"]?.objectValue ?? [:] {
                for full in [true, false] {
                    let sample = samples.sample(definition, full: full)
                    #expect(validator.errors(sample, against: definition).isEmpty, "\(name) full=\(full): \(validator.errors(sample, against: definition))")
                }
            }
            for full in [true, false] {
                let sample = samples.sample(validator.root, full: full)
                #expect(validator.errors(sample).isEmpty, "root full=\(full): \(validator.errors(sample))")
            }
        }
    }

    // MARK: - View tree against PanelTree

    /// Each object definition decodes as its Swift type (never the unknown placeholder), encodes back to the same JSON
    /// (no schema property the type drops), and the type has no stored property the schema lacks.
    @Test func everyTreeDefinitionRoundTripsThroughItsTypeWithTheSameProperties() throws {
        let samples = SchemaSamples(validator: Self.tree)
        let definitions = try #require(Self.tree.root["$defs"]?.objectValue)
        let objects = definitions.filter { $0.value["properties"] != nil }.keys
        #expect(Set(objects) == Set(Self.codecs.keys), "a definition without a codec, or a codec without a definition")
        for (name, codec) in Self.codecs.sorted(by: { $0.key < $1.key }) {
            let definition = try #require(definitions[name])
            let sample = samples.sample(definition, full: true)
            let decoded = try codec(sample)
            #expect(!decoded.isUnknown, "\(name) decoded as the unknown placeholder")
            #expect(decoded.encoded == sample, "\(name) didn't round-trip: \(sample.difference(from: decoded.encoded))")
            if let labels = decoded.labels {
                let properties = Set((definition["properties"]?.objectValue ?? [:]).keys)
                #expect(labels.subtracting(["kind"]) == properties.subtracting(["kind"]), "\(name): type \(labels), schema \(properties)")
            }
        }
    }

    @Test func theRootRoundTripsThroughPanelTree() throws {
        let sample = SchemaSamples(validator: Self.tree).sample(Self.tree.root, full: true)
        let decoded = try PercolatorJSON.decoder().decode(PanelTree.self, from: Self.data(sample))
        let encoded = try Self.json(decoded)
        #expect(encoded == sample.removing("$schema"), "\(sample.removing("$schema").difference(from: encoded))")
        let properties = Set((Self.tree.root["properties"]?.objectValue ?? [:]).keys)
        #expect(Self.labels(decoded) == properties.subtracting(["$schema"]))
    }

    /// Kinds come from the types: what the daemon accepts for panelAPI 1 is exactly what the schema lists.
    @Test func theNodeKindsAreTheOnesTheDaemonAccepts() throws {
        let samples = SchemaSamples(validator: Self.tree)
        let node = try #require(Self.tree.root["$defs"]?["node"])
        for kind in PanelSchema.nodeKinds {
            let body = samples.sample(.object(["$ref": .string("#/$defs/\(kind)")]), full: false)
            #expect(Self.tree.errors(body, against: node).isEmpty, "\(kind)")
            let tree = try PercolatorJSON.decoder().decode(PanelTree.self, from: Self.data(.object(["panelAPI": .number(1), "body": body])))
            #expect(PanelTreeCheck.firstUnknown(in: tree) == nil, "\(kind)")
        }
        let chart = JSONValue.object(["panelAPI": .number(1), "body": .object(["kind": .string("chart")])])
        #expect(!Self.tree.errors(chart).isEmpty)
        let decoded = try PercolatorJSON.decoder().decode(PanelTree.self, from: Self.data(chart))
        #expect(PanelTreeCheck.firstUnknown(in: decoded) != nil)
    }

    /// The design fixture is valid, but for its page of a kind no Percolator knows and its deliberately bad tint.
    @Test func theGalleryValidatesButItsUnknownNodePage() throws {
        let file = Self.checkout.appending(path: "packages/PercolatorUI/Sources/PercolatorUI/Resources/Panels/PanelGallery.json")
        let gallery = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file))
        let pages = try #require(gallery["pages"]?.arrayValue)
        #expect(pages.count > 3)
        for page in pages {
            let id = page["id"]?.stringValue ?? "?"
            let errors = Self.tree.errors(page["tree"] ?? .null)
            if id == "unknown" {
                #expect(!errors.isEmpty)
            } else if id == "toolbar-list" {
                // Its row with a malformed tint shows the fallback on purpose.
                #expect(errors.count == 1 && errors.allSatisfy { $0.contains("icon.tint: doesn't match") }, "\(errors)")
            } else {
                #expect(errors.isEmpty, "\(id): \(errors)")
            }
        }
    }

    /// The authoring guide's JSON examples are valid: each tree against the tree schema, each panel.json against its own.
    @Test func theGuidesExamplesAreValid() throws {
        let page = try String(contentsOf: Self.checkout.appending(path: "website/src/content/docs/docs/guides/panels.md"), encoding: .utf8)
        let blocks = page.components(separatedBy: "```json\n").dropFirst().map { $0.components(separatedBy: "\n```")[0] }
        var checked = (trees: 0, manifests: 0)
        for block in blocks {
            let value = try JSONDecoder().decode(JSONValue.self, from: Data(block.utf8))
            if value["body"] != nil {
                #expect(Self.tree.errors(value).isEmpty, "\(Self.tree.errors(value))")
                checked.trees += 1
            } else if value["run"] != nil {
                #expect(Self.manifest.errors(value).isEmpty, "\(Self.manifest.errors(value))")
                _ = try PanelManifest.parse(Data(block.utf8))
                checked.manifests += 1
            }
        }
        #expect(checked.trees >= 2 && checked.manifests >= 2)
    }

    @Test func authorsMistakesFailTheSchema() {
        let row = JSONValue.object(["id": .string("r"), "title": .string("Row")])
        func tree(_ row: JSONValue, then: JSONValue? = nil) -> JSONValue {
            var object: [String: JSONValue] = [
                "panelAPI": .number(1),
                "body": .object(["kind": .string("list"), "sections": .array([.object(["id": .string("s"), "rows": .array([row])])])]),
            ]
            object["then"] = then
            return .object(object)
        }
        #expect(Self.tree.errors(tree(row)).isEmpty)
        #expect(!Self.tree.errors(tree(row.adding("titel", .string("typo")))).isEmpty)
        #expect(!Self.tree.errors(tree(row.adding("icon", .object(["symbol": .string("star"), "tint": .string("red")])))).isEmpty)
        #expect(Self.tree.errors(tree(row.adding("icon", .object(["symbol": .string("star"), "tint": .string("#aa00ff")])))).isEmpty)
        #expect(!Self.tree.errors(tree(row, then: .object(["verb": .string("refresh")]))).isEmpty)
        #expect(!Self.tree.errors(tree(row, then: .object(["verb": .string("callback"), "id": .string("x")]))).isEmpty)
        #expect(Self.tree.errors(tree(row, then: .object(["verb": .string("copy"), "text": .string("x")]))).isEmpty)
        #expect(!Self.tree.errors(tree(row, then: .object(["verb": .string("launch.missiles")]))).isEmpty)
        #expect(!Self.tree.errors(.object(["panelAPI": .number(Double(PanelTree.currentAPI + 1)), "body": .object(["kind": .string("loading")])])).isEmpty)
    }

    @Test func staleIsABoolean() {
        func tree(_ stale: JSONValue) -> JSONValue {
            .object(["panelAPI": .number(1), "stale": stale, "body": .object(["kind": .string("loading")])])
        }
        #expect(Self.tree.errors(tree(.bool(true))).isEmpty)
        #expect(!Self.tree.errors(tree(.string("yes"))).isEmpty)
    }

    /// A spacer (#1494) is its kind alone: any field on it is a mistake.
    @Test func aSpacerTakesNoFields() {
        func tree(_ spacer: JSONValue) -> JSONValue {
            .object(["panelAPI": .number(1), "toolbar": .array([spacer]), "body": .object(["kind": .string("loading")])])
        }
        let spacer = JSONValue.object(["kind": .string("spacer")])
        #expect(Self.tree.errors(tree(spacer)).isEmpty, "\(Self.tree.errors(tree(spacer)))")
        #expect(!Self.tree.errors(tree(spacer.adding("width", .number(8)))).isEmpty)
    }

    // MARK: - Verbs against PanelCommand

    /// Each verb's fewest fields parse; each further field changes what runs (no field the daemon ignores); chaining as
    /// the daemon's rule.
    @Test func everyVerbsFieldsAreTheOnesTheDaemonReads() throws {
        let samples = SchemaSamples(validator: Self.tree)
        let chainable = try #require(Self.tree.root["$defs"]?["chainableVerb"])
        for verb in PanelCommand.Verb.allCases {
            let definition = try #require(Self.tree.root["$defs"]?["verb.\(verb.rawValue)"])
            let minimal = try Self.verb(samples.object(definition, keys: samples.keys(of: definition, full: false), depth: 0, full: true))
            let command = try PanelCommand.parse(minimal)
            #expect(command.isChainable == verb.isChainable, "\(verb)")
            #expect(Self.tree.errors(try Self.json(minimal), against: chainable).isEmpty == verb.isChainable, "\(verb)")
            let base = samples.keys(of: definition, full: false)
            for field in (definition["properties"]?.objectValue ?? [:]).keys where !base.contains(field) {
                let keys = samples.keys(of: definition, full: false, adding: field)
                let other = samples.object(definition, keys: keys, depth: 0, full: true)
                #expect(Self.tree.errors(.object(other), against: definition).isEmpty, "\(verb) + \(field)")
                let parsed = try PanelCommand.parse(Self.verb(other))
                #expect(parsed != command, "\(verb): \(field) changes nothing")
            }
        }
    }

    // MARK: - panel.json against PanelManifest

    @Test func theManifestSchemaHasExactlyTheFieldsTheParserReads() throws {
        let samples = SchemaSamples(validator: Self.manifest)
        let root = Self.manifest.root
        let base = samples.keys(of: root, full: false)
        let minimal = try PanelManifest.parse(Self.data(.object(samples.object(root, keys: base, depth: 0, full: true))))
        for field in (root["properties"]?.objectValue ?? [:]).keys where !base.contains(field) && field != "$schema" {
            let other = samples.object(root, keys: base.union([field]), depth: 0, full: true)
            #expect(try PanelManifest.parse(Self.data(.object(other))) != minimal, "\(field) changes nothing")
        }
        let full = samples.sample(root, full: true)
        #expect(Self.manifest.errors(full).isEmpty)
        let parsed = try PanelManifest.parse(Self.data(full))
        let properties = Set((root["properties"]?.objectValue ?? [:]).keys)
        #expect(Self.labels(parsed) == properties.subtracting(["$schema"]))
    }

    @Test func theRefreshObjectHasExactlyTheFieldsTheParserReads() throws {
        let samples = SchemaSamples(validator: Self.manifest)
        let refresh = try #require(Self.manifest.root["$defs"]?["refresh"])
        let none = try PanelRefreshSpec.parse(.object([:]))
        for field in (refresh["properties"]?.objectValue ?? [:]).keys {
            let value = JSONValue.object(samples.object(refresh, keys: [field], depth: 0, full: true))
            #expect(try PanelRefreshSpec.parse(value) != none, "\(field) changes nothing")
        }
        let full = try PanelRefreshSpec.parse(samples.sample(refresh, full: true))
        #expect(Self.labels(full) == Set((refresh["properties"]?.objectValue ?? [:]).keys))
        #expect(!Self.manifest.errors(.object([
            "panelAPI": .number(1), "title": .string("T"), "run": .string("./p"), "refresh": .object(["hidden": .string("sometimes")]),
        ])).isEmpty)
        #expect(!Self.manifest.errors(.object(["panelAPI": .number(1), "title": .string("T"), "run": .array([])])).isEmpty)
    }

    /// #1486: each field of a prop's descriptor is one the parser reads, and a mistake fails both.
    @Test func thePropObjectHasExactlyTheFieldsTheParserReads() throws {
        let prop = try #require(Self.manifest.root["$defs"]?["prop"])
        #expect(Set((prop["properties"]?.objectValue ?? [:]).keys) == ["default", "ask", "kind", "label", "help", "options", "choices"])
        func manifest(_ prop: JSONValue) -> JSONValue {
            .object([
                "panelAPI": .number(1), "title": .string("T"), "run": .string("./p"), "capabilities": .array([]),
                "props": .object(["state": prop]),
            ])
        }
        let options = JSONValue.array([.object(["value": .string("open"), "title": .string("Open")])])
        let picker = JSONValue.object([
            "default": .string("open"), "ask": .bool(true), "kind": .string("picker"), "label": .string("State"), "help": .string("Which"),
            "options": options,
        ])
        for good in [picker, .object(["default": .string(""), "choices": .bool(true)]), .object(["default": .string(""), "choices": .object(["dependsOn": .array([])])]),
            .string("open"), .number(3), .bool(true), .array([]), .null, .object(["default": .object([:])])] {
            #expect(Self.manifest.errors(manifest(good)).isEmpty, "\(good): \(Self.manifest.errors(manifest(good)))")
            _ = try PanelManifest.parse(Self.data(manifest(good)))
        }
        for bad in [JSONValue.object([:]), picker.removing("default"), picker.adding("kind", .string("slider")), picker.adding("ask", .string("yes")), picker.adding("options", .array([])), .object(["default": .string(""), "choices": .string("a")]), .object(["default": .string(""), "choices": .object(["dependsOn": .string("a")])])] {
            #expect(!Self.manifest.errors(manifest(bad)).isEmpty, "\(bad)")
            #expect(throws: PanelManifestError.self) { try PanelManifest.parse(Self.data(manifest(bad))) }
        }
    }

    // MARK: - Shipped copies

    @Test func theWebsitesCopiesAreCurrent() throws {
        let folder = Self.checkout.appending(path: "website/public/schemas", directoryHint: .isDirectory)
        if ProcessInfo.processInfo.environment["PERCOLATOR_RECORD_SCHEMAS"] == "1" { try PanelSchema.install(in: folder) }
        for (name, schema) in PanelSchema.files {
            let stored = try Data(contentsOf: folder.appending(path: name))
            #expect(stored == PanelSchema.encoded(schema), "website/public/schemas/\(name) is stale: rerun with PERCOLATOR_RECORD_SCHEMAS=1")
        }
    }

    @Test func installWritesOnlySchemasThatChanged() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "panel-schema-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let folder = home.appending(path: "schemas", directoryHint: .isDirectory)
        #expect(try PanelSchema.install(in: folder).sorted() == [PanelSchema.manifestFile, PanelSchema.treeFile].sorted())
        #expect(try PanelSchema.install(in: folder).isEmpty)
        let tree = folder.appending(path: PanelSchema.treeFile)
        try Data("{}".utf8).write(to: tree)
        #expect(try PanelSchema.install(in: folder) == [PanelSchema.treeFile])
        #expect(try Data(contentsOf: tree) == PanelSchema.encoded(PanelSchema.tree))
        let decoded = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: tree))
        #expect(decoded == PanelSchema.tree)
    }

    @Test func aStartingDaemonWritesThemIntoItsHome() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: { CoverageEnvironment.adding(to: ["PATH": "/usr/bin:/bin"]) },
            terminalShell: nil, registry: ProcessGroupRegistry())
        try await daemon.start()
        await daemon.stop()
        for (name, schema) in PanelSchema.files {
            #expect(try Data(contentsOf: paths.schemas.appending(path: name)) == PanelSchema.encoded(schema), "\(name)")
        }
    }

    /// Schemas only help editors: a home where they can't be written still starts.
    @Test func aDaemonThatCantWriteThemStillStarts() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
        try Data("not a folder".utf8).write(to: paths.schemas)
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: { CoverageEnvironment.adding(to: ["PATH": "/usr/bin:/bin"]) },
            terminalShell: nil, registry: ProcessGroupRegistry())
        try await daemon.start()
        await daemon.stop()
        #expect(try Data(contentsOf: paths.schemas) == Data("not a folder".utf8))
    }

    @Test func aNodeReadsBackWhatWasSet() {
        var node: PanelSchema.Node = ["type": "object"]
        node["title"] = "T"
        node["gone"] = nil
        #expect(node["title"]?.value == .string("T"))
        #expect(node["type"]?.value == .string("object"))
        #expect(node["gone"] == nil)
        #expect(node.value == .object(["type": .string("object"), "title": .string("T")]))
    }

    // MARK: - Helpers

    struct Decoded {
        var encoded: JSONValue
        var isUnknown: Bool
        /// The type's stored properties; nil when the value isn't a struct of them (an accessory, a verb).
        var labels: Set<String>?
    }

    typealias Codec = @Sendable (JSONValue) throws -> Decoded

    static let codecs: [String: Codec] = {
        var codecs: [String: Codec] = [
            "badge": codec(PanelBadge.self), "icon": codec(PanelIcon.self), "confirm": codec(PanelConfirm.self),
            "action": codec(PanelAction.self), "option": codec(PanelOption.self), "section": codec(PanelSection.self),
            "row": codec(PanelRow.self), "check": codec(PanelCheck.self), "field": codec(PanelField.self),
            "cancel": codec(PanelCancel.self), "input": codec(PanelFormField.self), "tile": codec(PanelTile.self),
            "column": codec(PanelColumn.self), "detailSection": codec(PanelDetailSection.self), "detailEntry": codec(PanelDetailEntry.self),
            "sheetForm": codec(PanelForm.self), "tableColumn": codec(PanelColumnSpec.self), "tableSort": codec(PanelTableSort.self),
            "cell": codec(PanelCell.self),
        ]
        for kind in ["segmented", "picker", "search", "toggle", "button", "spacer", "menu"] { codecs["toolbar.\(kind)"] = codec(PanelToolbarItem.self) }
        for kind in PanelSchema.nodeKinds { codecs[kind] = codec(PanelNode.self) }
        for kind in ["text", "date", "count", "symbol", "progress"] { codecs["accessory.\(kind)"] = codec(PanelAccessory.self, labels: false) }
        for verb in PanelCommand.Verb.allCases { codecs["verb.\(verb.rawValue)"] = codec(PanelVerb.self, labels: false) }
        return codecs
    }()

    static func codec<T: Codable & Sendable>(_ type: T.Type, labels: Bool = true) -> Codec {
        { value in
            let decoded = try PercolatorJSON.decoder().decode(T.self, from: data(value))
            return Decoded(encoded: try json(decoded), isUnknown: isUnknown(decoded), labels: labels ? Self.labels(decoded) : nil)
        }
    }

    /// Stored property names; an enum case's payload's (`PanelAction`'s `sheet` is its `form` key).
    static func labels(_ value: Any) -> Set<String> {
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .enum, let payload = mirror.children.first { return labels(payload.value) }
        // A table's list is encoded flat.
        if let table = value as? PanelTable { return Set(mirror.children.compactMap(\.label)).subtracting(["list"]).union(labels(table.list)) }
        return Set(mirror.children.compactMap { $0.label == "sheet" ? "form" : $0.label })
    }

    static func isUnknown(_ value: Any) -> Bool {
        let mirror = Mirror(reflecting: value)
        return mirror.displayStyle == .enum && (mirror.children.first?.label == "unknown")
    }

    static func verb(_ object: [String: JSONValue]) throws -> PanelVerb {
        try PercolatorJSON.decoder().decode(PanelVerb.self, from: data(.object(object)))
    }

    static func data(_ value: JSONValue) throws -> Data { try JSONEncoder().encode(value) }

    static func json(_ value: some Encodable) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: PercolatorJSON.encoder().encode(value))
    }

    /// Every schema object inside `schema`, the root included.
    static func walkSchemas(_ schema: JSONValue, _ visit: ([String: JSONValue]) -> Void) {
        guard case .object(let object) = schema else { return }
        visit(object)
        for (key, value) in object {
            switch key {
            case "properties", "$defs":
                for child in (value.objectValue ?? [:]).values { walkSchemas(child, visit) }
            case "items", "not", "additionalProperties": walkSchemas(value, visit)
            case "oneOf", "anyOf": for child in value.arrayValue ?? [] { walkSchemas(child, visit) }
            default: break
            }
        }
    }
}

private extension JSONValue {
    /// Where `self` and `other` first differ, as a path and both values.
    func difference(from other: JSONValue, at path: String = "$") -> String {
        switch (self, other) {
        case (.object(let mine), .object(let theirs)):
            for key in Set(mine.keys).union(theirs.keys).sorted() where mine[key] != theirs[key] {
                guard let left = mine[key], let right = theirs[key] else { return "\(path).\(key): \(mine[key].map { "\($0)" } ?? "absent") vs \(theirs[key].map { "\($0)" } ?? "absent")" }
                return left.difference(from: right, at: "\(path).\(key)")
            }
        case (.array(let mine), .array(let theirs)) where mine.count == theirs.count:
            for (index, pair) in zip(mine, theirs).enumerated() where pair.0 != pair.1 {
                return pair.0.difference(from: pair.1, at: "\(path)[\(index)]")
            }
        default: break
        }
        return self == other ? "equal" : "\(path): \(self) vs \(other)"
    }

    func adding(_ key: String, _ value: JSONValue) -> JSONValue {
        guard case .object(var object) = self else { return self }
        object[key] = value
        return .object(object)
    }

    func removing(_ key: String) -> JSONValue {
        guard case .object(var object) = self else { return self }
        object[key] = nil
        return .object(object)
    }
}
