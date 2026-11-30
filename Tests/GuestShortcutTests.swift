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
        try testReadTextParameters()
        try testJSONTextRoundTripAndBOM()
        try testDateArrayFileAndEntityCoercion()
        try testRawResponsePassThrough()
        try testValueSerializerDialogAndCollections()
        try testEntityPropertiesPreserveValues()
        try testMergeParameterFiles()
        try testMergeTextItems()
        try testMergeForActionValidation()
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
                },
                {
                  "name": "when",
                  "title": { "key": "时间" },
                  "isOptional": true,
                  "valueType": { "primitive": { "wrapper": { "typeIdentifier": 8 } } }
                },
                {
                  "name": "tags",
                  "title": { "key": "标签" },
                  "isOptional": true,
                  "valueType": { "array": { "wrapper": { "memberValueType": { "primitive": { "wrapper": { "typeIdentifier": 0 } } } } } }
                },
                {
                  "name": "matrix",
                  "title": { "key": "矩阵" },
                  "isOptional": true,
                  "valueType": { "array": { "wrapper": { "memberValueType": { "primitive": { "wrapper": { "typeIdentifier": 99 } } } } } }
                },
                {
                  "name": "doc",
                  "title": { "key": "附件" },
                  "isOptional": true,
                  "valueType": { "intents": { "wrapper": { "typeIdentifier": 12 } } }
                },
                {
                  "name": "owner",
                  "title": { "key": "负责人" },
                  "isOptional": true,
                  "valueType": { "entity": { "wrapper": { "typeName": "NoteEntity" } } }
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

        let whenField = parsedAction.fields.first { $0.id == "when" }!
        expect(whenField.kind.description == "日期时间", "date metadata resolves to an editable date field")
        expect(whenField.runtimeType == .primitive(8), "date runtimeType")

        let tagsField = parsedAction.fields.first { $0.id == "tags" }!
        expect(tagsField.kind.description == "列表（文本）", "array metadata resolves to a text list")
        expect(tagsField.runtimeType == .array(element: .primitive(0)), "array runtimeType")

        let matrixField = parsedAction.fields.first { $0.id == "matrix" }!
        expect(matrixField.kind.isEditable == false, "array of unsupported members stays unavailable")

        let docField = parsedAction.fields.first { $0.id == "doc" }!
        expect(docField.kind.description == "文件（Base64）", "file metadata resolves to base64 input")
        expect(docField.runtimeType == .file, "file runtimeType")

        let ownerField = parsedAction.fields.first { $0.id == "owner" }!
        expect(ownerField.kind.description == "实体（编号或名称）", "entity metadata resolves to id/name text")
        expect(ownerField.runtimeType == .entity(typeName: "NoteEntity"), "entity runtimeType")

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

    static func testReadTextParameters() throws {
        let fields = GuestShortcutCatalog.builtinTestApp().actions[0].fields

        let missing = try GuestShortcutArguments.readText(nil, fields: fields)
        expect(missing.isEmpty, "empty parameter text resolves to no values")
        let blank = try GuestShortcutArguments.readText("   \n", fields: fields)
        expect(blank.isEmpty, "whitespace-only parameter text resolves to no values")

        let values = try GuestShortcutArguments.readText(
            "\u{FEFF}{\"message\":\"变量文本\",\"count\":2}",
            fields: fields
        )
        expect(values["message"] as? String == "变量文本", "text parameter accepts JSON text from a magic variable")
        expect(values["count"] as? Int == 2, "text parameter keeps the JSON number type")
        expectThrows(
            try GuestShortcutArguments.readText("not JSON", fields: fields),
            containing: "JSON 词典",
            "text parameter rejects non-dictionary text"
        )
    }

    static func testJSONTextRoundTripAndBOM() throws {
        let fields = GuestShortcutCatalog.builtinTestApp().actions[0].fields
        let encoded = try GuestShortcutArguments.jsonString(["message": "a\u{FEFF}b", "count": 2])
        let decoded = try GuestShortcutArguments.readData(Data(encoded.utf8), fields: fields)
        expect(decoded["message"] as? String == "a\u{FEFF}b", "inner BOM in a value survives the text round trip")
        expect(decoded["count"] as? Int == 2, "jsonString output stays readable as parameters")
        expectThrows(
            try GuestShortcutArguments.readText("[]", fields: fields),
            containing: "JSON 词典",
            "array text is rejected as parameters"
        )
        let emptyMessage = try GuestShortcutArguments.readText("{\"message\":\"\"}", fields: fields)
        expectThrows(
            try GuestShortcutArguments.finalize(emptyMessage, fields: fields, checkRequired: true),
            containing: "缺少必填参数",
            "required text rejects an empty string"
        )
        expectThrows(
            try GuestShortcutArguments.readText(#"{"bogus":1}"#, fields: fields),
            containing: "所选快捷指令没有这个参数",
            "unknown key names the renamed action term"
        )
    }

    static func testDateArrayFileAndEntityCoercion() throws {
        let dateField = GuestShortcutField(
            id: "when",
            label: "时间",
            kind: .date,
            isOptional: true,
            defaultValue: nil,
            runtimeType: .primitive(8)
        )
        let epoch = try GuestShortcutArguments.coerce(NSNumber(value: 0), for: dateField) as? String
        expect(epoch == "1970-01-01T00:00:00.000Z", "epoch number becomes ISO 8601 date text")
        let offset = try GuestShortcutArguments.coerce("2026-11-30T17:00:00+08:00", for: dateField) as? String
        expect(offset == "2026-11-30T09:00:00.000Z", "date text normalizes an offset to UTC")
        let fractional = try GuestShortcutArguments.coerce("2026-11-30T17:00:00.500+08:00", for: dateField) as? String
        expect(fractional == "2026-11-30T09:00:00.500Z", "date text accepts fractional seconds with an offset")
        let native = try GuestShortcutArguments.coerce(Date(timeIntervalSince1970: 0), for: dateField) as? String
        expect(native == "1970-01-01T00:00:00.000Z", "a native Date becomes ISO 8601 text")
        expectThrows(
            try GuestShortcutArguments.coerce("明天", for: dateField),
            containing: "日期时间",
            "date rejects arbitrary text"
        )

        let numberList = GuestShortcutField(
            id: "scores",
            label: "分数",
            kind: .array(member: .integer),
            isOptional: true,
            defaultValue: nil,
            runtimeType: .array(element: .primitive(2))
        )
        let list = try GuestShortcutArguments.coerce(["1", 2, NSNull()], for: numberList) as? [Int]
        expect(list == [1, 2], "array coerces members and drops null entries")
        let listText = try GuestShortcutArguments.coerce("[1, \"2\"]", for: numberList) as? [Int]
        expect(listText == [1, 2], "array accepts a JSON list text")
        let blankList = try GuestShortcutArguments.coerce("  ", for: numberList) as? [Int]
        expect(blankList == [], "blank text is an empty list")
        expectThrows(
            try GuestShortcutArguments.coerce(["1", "x"], for: numberList),
            containing: "第 2 项",
            "array member failure names the item"
        )
        expectThrows(
            try GuestShortcutArguments.coerce("not JSON", for: numberList),
            containing: "JSON 列表",
            "array rejects malformed list text"
        )

        let fileField = GuestShortcutField(
            id: "doc",
            label: "附件",
            kind: .file,
            isOptional: true,
            defaultValue: nil,
            runtimeType: .file
        )
        let file = try GuestShortcutArguments.coerce("aGVsbG8=", for: fileField) as? [String: Any]
        expect(file?["base64"] as? String == "aGVsbG8=", "base64 text becomes a file descriptor")
        expect(file?["filename"] as? String == "input.bin", "file descriptor defaults its filename")
        expect(file?["typeIdentifier"] as? String == "public.data", "file descriptor defaults its type")
        let dataURL = try GuestShortcutArguments.coerce("data:text/plain;base64,aGVsbG8=", for: fileField) as? [String: Any]
        expect(dataURL?["base64"] as? String == "aGVsbG8=", "data URL is decoded into a file descriptor")
        let named = try GuestShortcutArguments.coerce(
            ["base64": "aGVsbG8=", "filename": "note.txt", "typeIdentifier": "public.plain-text"],
            for: fileField
        ) as? [String: Any]
        expect(named?["filename"] as? String == "note.txt", "file descriptor keeps the provided filename")
        expect(named?["typeIdentifier"] as? String == "public.plain-text", "file descriptor keeps the provided type")
        expectThrows(
            try GuestShortcutArguments.coerce("not*base64!", for: fileField),
            containing: "Base64",
            "file rejects invalid base64"
        )
        expectThrows(
            try GuestShortcutArguments.coerce(["filename": "note.txt"], for: fileField),
            containing: "base64",
            "file rejects a dictionary without content"
        )

        let entityField = GuestShortcutField(
            id: "owner",
            label: "负责人",
            kind: .entity(typeName: "NoteEntity"),
            isOptional: true,
            defaultValue: nil,
            runtimeType: .entity(typeName: "NoteEntity")
        )
        let entityText = try GuestShortcutArguments.coerce("User-42", for: entityField) as? String
        expect(entityText == "User-42", "entity keeps a text identifier")
        let entityNumber = try GuestShortcutArguments.coerce(NSNumber(value: 42), for: entityField) as? String
        expect(entityNumber == "42", "entity converts a numeric identifier")
        expectThrows(
            try GuestShortcutArguments.coerce("  ", for: entityField),
            containing: "实体",
            "entity rejects blank text"
        )

        let merged = try GuestShortcutArguments.mergeForAction(
            [#"{"scores":["1","2"]}"#, #"{"when":"2026-11-30T09:00:00Z","owner":"User-42"}"#],
            fields: [numberList, dateField, entityField]
        )
        expect(merged["scores"] as? [Int] == [1, 2], "action merge coerces a list value")
        expect(merged["when"] as? String == "2026-11-30T09:00:00.000Z", "action merge coerces a date value")
        expect(merged["owner"] as? String == "User-42", "action merge coerces an entity identifier")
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

    static func testMergeTextItems() throws {
        let merged = try GuestShortcutArguments.mergeText([
            "{\"message\":\"早安\",\"count\":2}",
            "  {\"enabled\":false,\"count\":0}  ",
            "\u{FEFF}{\"mode\":\"strict\",\"endpoint\":\"https://example.com\"}"
        ])
        expect(merged["message"] as? String == "早安", "text merge retains an earlier item")
        expect(merged["count"] as? Int == 0, "text merge lets a later duplicate key win")
        expect(merged["enabled"] as? Bool == false, "text merge preserves a boolean false")
        expect(merged["mode"] as? String == "strict", "text merge accepts surrounding whitespace")
        expect(merged["endpoint"] as? String == "https://example.com", "text merge keeps URL text verbatim")

        let single = try GuestShortcutArguments.mergeText(["{\"message\":\"single\"}"])
        expect(single.count == 1, "one text item merges without extra keys")

        expectThrows(try GuestShortcutArguments.mergeText([]), containing: "至少添加一个", "empty text list is rejected")
        expectThrows(try GuestShortcutArguments.mergeText(["not JSON"]), containing: "第 1 项", "invalid text item is rejected")
        expectThrows(try GuestShortcutArguments.mergeText(["{}", "  "]), containing: "第 2 项", "blank text item is rejected")
        expectThrows(try GuestShortcutArguments.mergeText(["[]"]), containing: "词典", "text merge rejects non-dictionary JSON")
    }

    static func testMergeForActionValidation() throws {
        let fields = GuestShortcutCatalog.builtinTestApp().actions[0].fields

        let none = try GuestShortcutArguments.mergeForAction(nil, fields: fields)
        expect(none.isEmpty, "nil action parameter list means no values")
        let empty = try GuestShortcutArguments.mergeForAction([], fields: fields)
        expect(empty.isEmpty, "empty action parameter list means no values")

        let merged = try GuestShortcutArguments.mergeForAction([
            "{\"message\":\"早安\"}",
            "{\"count\":\"2\"}"
        ], fields: fields)
        expect(merged["message"] as? String == "早安", "action merge keeps a valid field")
        expect(merged["count"] as? Int == 2, "action merge coerces each item against the selected action")

        expectThrows(
            try GuestShortcutArguments.mergeForAction(["{\"unknown\":1}"], fields: fields),
            containing: "不属于当前快捷指令",
            "action merge rejects fields from another app or action"
        )
        expectThrows(
            try GuestShortcutArguments.mergeForAction([
                "{\"message\":\"a\"}",
                "{\"message\":\"b\"}"
            ], fields: fields),
            containing: "同一个参数只放一项",
            "action merge rejects duplicate fields across items"
        )
        expectThrows(
            try GuestShortcutArguments.mergeForAction(["not JSON"], fields: fields),
            containing: "第 1 项",
            "action merge identifies invalid JSON"
        )
        expectThrows(
            try GuestShortcutArguments.mergeForAction(["{}", "  "], fields: fields),
            containing: "空的",
            "action merge identifies a blank item"
        )
        expectThrows(
            try GuestShortcutArguments.mergeForAction(["{\"count\":\"abc\"}"], fields: fields),
            containing: "第 1 项",
            "action merge identifies a type mismatch"
        )
    }

    static func testMergeIntentOutputRunsWithExistingArguments() async throws {
        let intent = MergeGuestArgumentsIntent()
        intent.parameters = [
            #"{"message":"运行测试"}"#,
            #"{"count":3}"#,
            #"{"enabled":false}"#
        ]
        let result = try await intent.perform()
        guard let text = result.value else {
            expect(false, "merge intent returns JSON text")
            return
        }
        let fields = GuestShortcutCatalog.builtinTestApp().actions[0].fields
        let values = try GuestShortcutArguments.readText(text, fields: fields)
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
