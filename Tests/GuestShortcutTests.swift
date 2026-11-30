import AppIntents
import Foundation

@main
struct GuestShortcutTests {
    static var passed = 0
    static var failed = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ label: String, file: String = #fileID, line: Int = #line) {
        if condition() {
            passed += 1
        } else {
            failed += 1
            fputs("FAIL [\(file):\(line)] \(label)\n", stderr)
        }
    }

    static func expectThrows(_ block: @autoclosure () throws -> Any, containing substring: String, _ label: String) {
        do {
            _ = try block()
            failed += 1
            fputs("FAIL (expected throw) \(label)\n", stderr)
        } catch {
            let message = error.localizedDescription
            if message.contains(substring) {
                passed += 1
            } else {
                failed += 1
                fputs("FAIL (wrong message '\(message)', expected '\(substring)') \(label)\n", stderr)
            }
        }
    }

    static func main() async throws {
        try testBuiltinCatalogAndBooleanChoices()
        try testMetadataExtractionFromTempAppBundle()
        try testCoercionExpectedAndEdgeCases()
        try testCoercionAndRequiredFailureCases()
        try testRawResponsePassThrough()
        try testValueSerializerDialogAndCollections()
        try testEntityPropertiesPreserveValues()
        try testMergeParameterFiles()
        try await testMergeIntentOutputRunsWithExistingArguments()

        print("GuestShortcutTests summary: \(passed) passed, \(failed) failed.")
        if failed > 0 {
            Foundation.exit(1)
        }
    }

    // MARK: - 1. Built-in Catalog & Boolean Choice Dropdown

    static func testBuiltinCatalogAndBooleanChoices() throws {
        let builtin = GuestShortcutCatalog.builtinTestApp()
        expect(builtin.id == "builtin:LiveContainer", "builtin app id")
        expect(builtin.actions.count == 1, "builtin action count")

        let action = builtin.actions[0]
        expect(action.id == GuestShortcutCatalog.builtinTestActionID, "builtin action id")
        expect(action.fields.count == 5, "builtin fields count")

        let messageField = action.fields.first { $0.id == "message" }!
        expect(messageField.isRequired == true, "message is required")

        let countField = action.fields.first { $0.id == "count" }!
        expect(countField.isRequired == false, "count has default and is optional")
        expect(countField.defaultValue == "1", "count default value")

        let enabledField = action.fields.first { $0.id == "enabled" }!
        expect(enabledField.kind.choices == [
            .init(id: "true", label: "是"),
            .init(id: "false", label: "否")
        ], "boolean field exposes Chinese dropdown choices")
    }

    // MARK: - 2. Metadata Extraction (Expected + Hidden App Edge Case)

    static func testMetadataExtractionFromTempAppBundle() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("LCShortcutTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let appURL = tempRoot.appendingPathComponent("Demo.app", isDirectory: true)
        let metadataDir = appURL.appendingPathComponent("Metadata.appintents", isDirectory: true)
        try fm.createDirectory(at: metadataDir, withIntermediateDirectories: true)

        let infoPlist: [String: Any] = [
            "CFBundleDisplayName": "演示应用",
            "CFBundleIdentifier": "com.example.demo"
        ]
        let infoData = try PropertyListSerialization.data(fromPropertyList: infoPlist, format: .xml, options: 0)
        try infoData.write(to: appURL.appendingPathComponent("Info.plist"))

        let lcInfo: [String: Any] = ["isHidden": false, "isLocked": false]
        let lcInfoData = try PropertyListSerialization.data(fromPropertyList: lcInfo, format: .xml, options: 0)
        try lcInfoData.write(to: appURL.appendingPathComponent("LCAppInfo.plist"))

        let actionsJSON = """
        {
          "actions": {
            "SendNoteIntent": {
              "title": { "key": "发送笔记" },
              "isDiscoverable": true,
              "openAppWhenRun": true,
              "mangledTypeName": "",
              "mangledTypeNameV2": "4Demo14SendNoteIntentV",
              "parameters": [
                {
                  "name": "body",
                  "title": { "key": "正文" },
                  "isOptional": false,
                  "valueType": { "primitive": { "wrapper": { "typeIdentifier": 0 } } }
                },
                {
                  "name": "retries",
                  "title": { "key": "重试次数" },
                  "isOptional": false,
                  "valueType": { "primitive": { "wrapper": { "typeIdentifier": 2 } } },
                  "typeSpecificMetadata": [
                    "LNValueTypeSpecificMetadataKeyDefaultValue",
                    { "int": { "wrapper": 3 } }
                  ]
                },
                {
                  "name": "priority",
                  "title": { "key": "优先级" },
                  "isOptional": true,
                  "valueType": { "linkEnumeration": { "wrapper": { "identifier": "NotePriority" } } }
                },
                {
                  "name": "criteria",
                  "title": { "key": "搜索词" },
                  "isOptional": true,
                  "valueType": { "searchCriteria": { "wrapper": { "typeIdentifier": 0 } } }
                }
              ]
            },
            "FetchProfileIntent": {
              "title": { "key": "获取资料" },
              "isDiscoverable": true,
              "openAppWhenRun": false,
              "outputFlags": 1,
              "outputType": { "primitive": { "wrapper": { "typeIdentifier": 0 } } },
              "mangledTypeNameV2": "4Demo18FetchProfileIntentV",
              "parameters": []
            }
          },
          "enums": [
            {
              "identifier": "NotePriority",
              "cases": [
                { "identifier": "low", "displayRepresentation": { "title": { "key": "低" } } },
                { "identifier": "high", "displayRepresentation": { "title": { "key": "高" } } }
              ]
            }
          ]
        }
        """
        try Data(actionsJSON.utf8).write(to: metadataDir.appendingPathComponent("extract.actionsdata"))

        let parsedApp = GuestShortcutCatalog.app(at: appURL, id: "shared:Demo.app")
        expect(parsedApp != nil, "parsed Demo.app")
        expect(parsedApp?.name == "演示应用", "localized display name")
        expect(parsedApp?.bundleIdentifier == "com.example.demo", "bundleIdentifier")
        expect(parsedApp?.bundleFolderName == "Demo.app", "bundleFolderName")

        let parsedAction = parsedApp!.actions.first { $0.intentIdentifier == "SendNoteIntent" }!
        expect(parsedAction.intentIdentifier == "SendNoteIntent", "intentIdentifier")
        expect(parsedAction.mangledTypeName == "4Demo14SendNoteIntentV", "resolved mangledTypeName")
        expect(parsedAction.openAppWhenRun == true, "openAppWhenRun parsed")
        expect(parsedAction.hasDeclaredOutput == false, "SendNoteIntent has no declared output")
        expect(parsedAction.parameterGuide.contains("无返回值"), "void action subtitle indicates no output")

        let fetchAction = parsedApp!.actions.first { $0.intentIdentifier == "FetchProfileIntent" }!
        expect(fetchAction.hasDeclaredOutput == true, "FetchProfileIntent has declared output")
        expect(fetchAction.parameterGuide == "无需填写参数 · 有返回结果", "output action subtitle indicates return value")

        let retriesField = parsedAction.fields.first { $0.id == "retries" }!
        expect(retriesField.defaultValue == "3", "default int parsed from typeSpecificMetadata")
        expect(retriesField.isRequired == false, "non-optional field with defaultValue is not strictly required")

        let criteriaField = parsedAction.fields.first { $0.id == "criteria" }!
        expect(criteriaField.kind.isEditable == true, "searchCriteria is editable as text")
        expect(criteriaField.runtimeType == .searchCriteria, "searchCriteria runtimeType")

        // Edge case: hidden apps must be excluded
        let hiddenInfo: [String: Any] = ["isHidden": true, "isLocked": false]
        let hiddenData = try PropertyListSerialization.data(fromPropertyList: hiddenInfo, format: .xml, options: 0)
        try hiddenData.write(to: appURL.appendingPathComponent("LCAppInfo.plist"))
        expect(GuestShortcutCatalog.app(at: appURL, id: "shared:Demo.app") == nil, "hidden app skipped")
    }

    // MARK: - 3. Coercion, BOM/Null Edge Cases, and Defaults

    static func testCoercionExpectedAndEdgeCases() throws {
        let fields = GuestShortcutCatalog.builtinTestApp().actions[0].fields

        // UTF-8 BOM + stringified numbers + Chinese boolean + localized enum label + NSNull
        let bomJSON = "\u{FEFF}  {\n  \"message\": \"早安\",\n  \"count\": \"5\",\n  \"mode\": \"精确\",\n  \"enabled\": \"否\",\n  \"endpoint\": null\n}  "
        let values = try GuestShortcutArguments.readData(Data(bomJSON.utf8), fields: fields)

        expect(values["message"] as? String == "早安", "message coerced")
        expect(values["count"] as? Int == 5, "string integer coerced to Int")
        expect(values["mode"] as? String == "strict", "Chinese enum label mapped to enum id")
        expect(values["enabled"] as? Bool == false, "Chinese boolean '否' mapped to false")
        expect(values["endpoint"] == nil, "NSNull ignored")

        // Apply defaults when optional fields omitted
        let minimal = try GuestShortcutArguments.finalize(["message": "测试"], fields: fields, checkRequired: true)
        expect(minimal["count"] as? Int == 1, "default count filled")
        expect(minimal["mode"] as? String == "fast", "default mode filled")
        expect(minimal["enabled"] as? Bool == true, "default enabled filled")
    }

    // MARK: - 4. Failure & Error Cases

    static func testCoercionAndRequiredFailureCases() throws {
        let fields = GuestShortcutCatalog.builtinTestApp().actions[0].fields
        let urlField = fields.first { $0.id == "endpoint" }!
        let intField = fields.first { $0.id == "count" }!
        let modeField = fields.first { $0.id == "mode" }!

        // Relative URL without scheme must fail
        expectThrows(
            try GuestShortcutArguments.coerce("not_a_valid_url", for: urlField),
            containing: "协议头",
            "reject schemeless relative URL"
        )

        // CFBoolean must not pass as integer
        expectThrows(
            try GuestShortcutArguments.coerce(NSNumber(value: true), for: intField),
            containing: "需要整数",
            "reject CFBoolean for integer field"
        )

        // Invalid enum choice must fail with candidate hints
        expectThrows(
            try GuestShortcutArguments.coerce("unknown_mode", for: modeField),
            containing: "可选值",
            "reject invalid enum choice"
        )

        // Unknown dictionary key must fail
        expectThrows(
            try GuestShortcutArguments.readData(Data("{\"bogus\": 1}".utf8), fields: fields),
            containing: "没有这个参数：bogus",
            "reject unknown parameter key"
        )

        // Missing required parameter must fail
        expectThrows(
            try GuestShortcutArguments.finalize([:], fields: fields, checkRequired: true),
            containing: "缺少必填参数",
            "reject missing required parameter"
        )
    }

    // MARK: - 5. Raw Guest Output Pass-Through

    static func testRawResponsePassThrough() throws {
        guard #available(macOS 14.0, *) else { return }
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("LCRespTest-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let respURL = dir.appendingPathComponent("r.json")
        let binURL = dir.appendingPathComponent("r.bin")

        // 1. Void -> nil
        try Data("{\"success\":true,\"kind\":\"empty\"}".utf8).write(to: respURL)
        let voidOut = try GuestShortcutResponseDecoder.decode(responseURL: respURL, binaryURL: binURL)!.get()
        expect(voidOut == nil, "Void guest action returns nil")

        // 2. Raw text -> exact plainText bytes without wrapper text
        try Data("{\"success\":true,\"kind\":\"text\",\"value\":\"Hello Bilibili\"}".utf8).write(to: respURL)
        let textOut = try GuestShortcutResponseDecoder.decode(responseURL: respURL, binaryURL: binURL)!.get()
        expect(String(data: textOut!.data, encoding: .utf8) == "Hello Bilibili", "Text returned verbatim")

        // 3. Raw JSON -> exact JSON bytes
        try Data("{\"success\":true,\"kind\":\"json\",\"value\":{\"code\":200,\"items\":[1,2]}}".utf8).write(to: respURL)
        let jsonOut = try GuestShortcutResponseDecoder.decode(responseURL: respURL, binaryURL: binURL)!.get()
        let parsedJSON = try JSONSerialization.jsonObject(with: jsonOut!.data) as? [String: Any]
        expect(parsedJSON?["code"] as? Int == 200, "JSON object returned verbatim")

        // 4. Raw binary file -> exact bytes & filename
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47])
        try pngBytes.write(to: binURL)
        try Data("{\"success\":true,\"kind\":\"file\",\"filename\":\"shot.png\",\"typeIdentifier\":\"public.png\"}".utf8).write(to: respURL)
        let fileOut = try GuestShortcutResponseDecoder.decode(responseURL: respURL, binaryURL: binURL)!.get()
        expect(fileOut?.data == pngBytes && fileOut?.filename == "shot.png", "Binary file returned verbatim")

        // 5. Guest error -> throws exact app error message
        try Data("{\"success\":false,\"error\":\"Invalid token from app\"}".utf8).write(to: respURL)
        expectThrows(
            try GuestShortcutResponseDecoder.decode(responseURL: respURL, binaryURL: binURL)!.get() as Any,
            containing: "Invalid token from app",
            "Guest error rethrown verbatim"
        )
    }

    // MARK: - 6. Guest Value Serializer (Dialog + Collections + Encodable)

    private struct SampleItem: Codable {
        let title: String
        let views: Int
    }

    static func testValueSerializerDialogAndCollections() throws {
        guard #available(macOS 14.0, *) else { return }
        let dialog = IntentDialog("已刷新 3 个应用")
        let extracted = ShortcutBridgeValueSerializer.extractDialogString(dialog)
        expect(extracted == "已刷新 3 个应用", "IntentDialog LNStaticDeferredLocalizedString extracted")

        let items = [SampleItem(title: "视频A", views: 1024), SampleItem(title: "视频B", views: 2048)]
        let serialized = ShortcutBridgeValueSerializer.serializeToJSONObject(items, depth: 0)
        expect(JSONSerialization.isValidJSONObject(serialized), "Swift Array<Codable> serialized to valid JSON")
        let arr = serialized as? [[String: Any]]
        expect(arr?.count == 2 && arr?[0]["title"] as? String == "视频A", "Serialized elements preserved")

        let emptyDialog = IntentDialog("")
        expect(ShortcutBridgeValueSerializer.extractDialogString(emptyDialog) == nil, "Empty dialog returns nil")
    }

    private struct SampleEntity: AppEntity {
        static let typeDisplayRepresentation: TypeDisplayRepresentation = "Sample"
        static let defaultQuery = SampleEntityQuery()

        let id: String
        @Property(title: "名称") var name: String
        @Property(title: "备注") var note: String?
        @Property(title: "标签") var tags: [String]

        var displayRepresentation: DisplayRepresentation {
            DisplayRepresentation(title: "\(name)")
        }

        init(id: String, name: String, note: String?, tags: [String]) {
            self.id = id
            self.name = name
            self.note = note
            self.tags = tags
        }
    }

    private struct SampleEntityQuery: EntityQuery {
        func entities(for identifiers: [String]) async throws -> [SampleEntity] { [] }
    }

    static func testEntityPropertiesPreserveValues() throws {
        let entities = [
            SampleEntity(id: "42", name: "Example", note: nil, tags: ["工作", "快捷指令"]),
            SampleEntity(id: "43", name: "Second", note: "备注内容", tags: [])
        ]
        let serialized = ShortcutBridgeValueSerializer.serializeToJSONObject(entities, depth: 0)
        let data = try JSONSerialization.data(withJSONObject: serialized)
        let output = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]

        expect(output?.count == 2, "entity collection preserves both results")
        expect(output?[0]["id"] as? String == "42", "entity identifier remains intact")
        expect(output?[0]["name"] as? String == "Example", "entity property returns its value, not title metadata")
        expect(output?[0]["note"] is NSNull, "nil entity property becomes JSON null")
        expect(output?[0]["tags"] as? [String] == ["工作", "快捷指令"], "entity array property retains elements")
        expect(output?[1]["note"] as? String == "备注内容", "non-nil optional entity property retains its value")
        expect(output?[1]["tags"] as? [String] == [], "empty entity array property remains empty")
        expect(output?[0].keys.sorted() == ["id", "name", "note", "tags"], "entity output excludes property wrapper internals")
    }

    static func testMergeParameterFiles() throws {
        let inputs = [
            Data("{\"message\":\"早安\",\"count\":2}".utf8),
            Data("{\"enabled\":false,\"count\":0}".utf8),
            Data("{\"mode\":\"strict\",\"endpoint\":\"https://example.com\"}".utf8)
        ]
        let merged = try GuestShortcutArguments.mergeData(inputs)
        expect(merged["message"] as? String == "早安", "merge retains text from an earlier parameter file")
        expect(merged["count"] as? Int == 0, "later parameter file overrides a duplicate key, including zero")
        expect(merged["enabled"] as? Bool == false, "merge retains false as a boolean")
        expect(merged["mode"] as? String == "strict", "merge retains a third parameter file")
        expect(merged["endpoint"] as? String == "https://example.com", "merge retains URL text verbatim")

        let single = try GuestShortcutArguments.mergeData([Data("{\"message\":\"single\"}".utf8)])
        expect(single.count == 1 && single["message"] as? String == "single", "one parameter can be merged without filling unrelated defaults")
        let unicode = try GuestShortcutArguments.mergeData([Data("\u{FEFF}{\"message\":\"a\u{FEFF}b\",\"note\":null}".utf8)])
        expect(unicode["message"] as? String == "a\u{FEFF}b", "merge accepts UTF-8 BOM without altering text contents")
        expect(unicode["note"] is NSNull, "merge preserves JSON null")

        expectThrows(try GuestShortcutArguments.mergeData([]), containing: "至少添加一个", "empty merge input is rejected")
        expectThrows(
            try GuestShortcutArguments.mergeData([inputs[0], Data("not JSON".utf8)]),
            containing: "第 2 项",
            "invalid merge input identifies the failing row"
        )
        expectThrows(try GuestShortcutArguments.mergeData([Data("[1,2]".utf8)]), containing: "词典", "merge rejects non-dictionary JSON")
    }

    static func testMergeIntentOutputRunsWithExistingArguments() async throws {
        let intent = MergeGuestArgumentsIntent()
        intent.parameters = [
            try GuestShortcutArguments.file(["message": "运行测试"]),
            try GuestShortcutArguments.file(["count": 3]),
            try GuestShortcutArguments.file(["enabled": false])
        ]
        let result = try await intent.perform()
        guard let file = result.value else {
            expect(false, "merge intent returns a parameter file")
            return
        }
        let fields = GuestShortcutCatalog.builtinTestApp().actions[0].fields
        let values = try GuestShortcutArguments.read(file, fields: fields)
        let resolved = try GuestShortcutArguments.finalize(values, fields: fields, checkRequired: true)
        expect(resolved["message"] as? String == "运行测试", "merge output plugs into the existing execution parameter reader")
        expect(resolved["count"] as? Int == 3, "merge intent includes a second selected parameter result")
        expect(resolved["enabled"] as? Bool == false, "merge intent includes a third selected parameter result")
        expect(resolved["mode"] as? String == "fast", "execution applies defaults after merging")

        intent.parameters = []
        do {
            _ = try await intent.perform()
            expect(false, "merge intent rejects an empty list")
        } catch {
            expect(error.localizedDescription.contains("至少添加一个"), "merge intent rejects an empty list")
        }
    }
}
