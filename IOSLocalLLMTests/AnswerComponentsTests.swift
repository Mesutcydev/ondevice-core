import XCTest
@testable import IOSLocalLLM

final class AnswerComponentsTests: XCTestCase {

    func test_parsesAllCoreCardTypes() {
        let samples: [String] = [
            #"{"type":"table","title":"Models","columns":["Name","Size"],"rows":[["Qwen","4B"],["Llama","3B"]]}"#,
            #"{"type":"chart","kind":"bar","title":"Scores","unit":"pts","points":[["A",4],["B",7]]}"#,
            #"{"type":"chart","kind":"bar","title":"Single","points":[["Only",5]]}"#,
            #"{"type":"chart","kind":"line","title":"Trend","points":[["Mon",1],["Tue",3]]}"#,
            #"{"type":"facts","title":"Spec","rows":[["RAM","12 GB"],["Chip","A19"]]}"#,
            #"{"type":"steps","title":"Setup","items":["Install","Run","Verify"]}"#,
            #"{"type":"stats","items":[{"label":"Speed","value":"42 t/s","note":"4-bit"}]}"#,
            #"{"type":"meter","label":"Progress","value":62,"note":"Almost done"}"#,
            #"{"type":"timeline","title":"History","items":[["2024","Launch"],["2025","v2","Major"]]}"#,
            #"{"type":"checklist","title":"Tasks","items":["Build","Test","Ship"]}"#,
            #"{"type":"choices","title":"Next","options":["Go deeper","Summarize"]}"#,
            #"{"type":"options","title":"Pick","items":[{"title":"Fast","action":"Use Fast"},{"title":"Accurate","action":"Use Accurate"}]}"#,
            #"{"type":"form","title":"Prefs","fields":[{"label":"Name","kind":"text"},{"label":"Count","kind":"number","min":1,"max":5}]}"#,
            #"{"type":"note","tone":"warning","text":"Check memory headroom."}"#,
            #"{"type":"diagram","kind":"flow","title":"Flow","nodes":[{"id":"a","label":"Start","shape":"terminal"},{"id":"b","label":"Check","shape":"decision"},{"id":"c","label":"Done"}],"edges":[["a","b"],["b","c","yes"]]}"#,
            #"{"type":"compare","title":"A vs B","left":{"label":"A","points":["Fast","Small"]},"right":{"label":"B","points":["Rich","Larger"]}}"#,
        ]
        for json in samples {
            XCTAssertEqual(AnswerComponent.parse(json).count, 1, "Failed to parse: \(json)")
        }
    }

    func test_smallModelAliasesAndSinglePointRules() {
        // Line chart needs >= 2 points; bar chart accepts 1 point.
        XCTAssertTrue(AnswerComponent.parse(#"{"type":"chart","kind":"line","points":[["A",1]]}"#).isEmpty)
        XCTAssertEqual(AnswerComponent.parse(#"{"type":"graph","points":[["A",1]]}"#).count, 1)

        // Mindmap alias becomes tree diagram.
        let mindmap = AnswerComponent.parse(#"{"type":"mindmap","nodes":[{"id":"root","label":"Topic"},{"id":"a","label":"Branch"}],"edges":[["root","a"]]}"#)
        if case .diagram(let d) = mindmap.first {
            XCTAssertEqual(d.kind, .tree)
        } else {
            XCTFail("Expected tree diagram")
        }

        // Warning alias sets warning = true.
        let warn = AnswerComponent.parse(#"{"type":"warning","text":"Hot device"}"#)
        XCTAssertEqual(warn.first, .note(text: "Hot device", warning: true))
    }

    func test_mergesRepeatedTopLevelArrayKeysWithoutCorruptingNestedArrays() {
        // Small-model habit: repeated top-level "nodes" key.
        let splitNodes = #"{"type":"diagram","nodes":[{"id":"a","label":"Start"}],"edges":[["a","b"]],"nodes":[{"id":"b","label":"End"}]}"#
        let parsed = AnswerComponent.parse(splitNodes)
        if case .diagram(let d) = parsed.first {
            XCTAssertEqual(d.nodes.map(\.id), ["a", "b"])
            XCTAssertEqual(d.edges.count, 1)
        } else {
            XCTFail("Expected merged diagram")
        }

        // Nested "points" inside compare.left / compare.right must stay byte-identical.
        let compare = #"{"type":"compare","title":"Test","left":{"label":"Left","points":["one","two"]},"right":{"label":"Right","points":["three","four"]}}"#
        XCTAssertEqual(AnswerComponent.mergingRepeatedArrayKeys(in: compare), compare)
        XCTAssertEqual(AnswerComponent.parse(compare).count, 1)
    }

    func test_diagramMaterializesPhantomEndpointsAndAcceptsSingleNode() {
        let phantom = #"{"type":"diagram","nodes":[{"id":"a","label":"Start"}],"edges":[["a","finish"]]}"#
        if case .diagram(let d) = AnswerComponent.parse(phantom).first {
            XCTAssertEqual(d.nodes.map(\.id), ["a", "finish"])
            XCTAssertEqual(d.edges.count, 1)
        } else {
            XCTFail("Expected phantom endpoint materialized")
        }

        let single = #"{"type":"diagram","nodes":[{"id":"a","label":"Only"}],"edges":[]}"#
        XCTAssertEqual(AnswerComponent.parse(single).count, 1)
    }

    func test_fencingBareComponentsWrapsUnfencedJSONAndPreservesExistingFences() {
        let bare = "Here is the chart:\n\n{\"type\":\"chart\",\"kind\":\"bar\",\"points\":[[\"Q1\",10],[\"Q2\",20]]}"
        let wrapped = AnswerComponents.fencingBareComponents(bare)
        XCTAssertTrue(wrapped.contains("```cards\n"))
        XCTAssertTrue(AnswerComponents.containsComponentFence(wrapped))

        // Existing fences pass through verbatim (no nested fencing).
        let alreadyFenced = "```cards\n{\"type\":\"steps\",\"items\":[\"One\",\"Two\"]}\n```"
        XCTAssertEqual(AnswerComponents.fencingBareComponents(alreadyFenced), alreadyFenced)
    }

    func test_wantsCardsMatchesEnglishTurkishAndSlashDirectives() {
        XCTAssertTrue(AnswerComponents.wantsCards("Show a bar chart of sales"))
        XCTAssertTrue(AnswerComponents.wantsCards("Bana bir tablo ciz"))
        XCTAssertTrue(AnswerComponents.wantsCards("[CARDS DIRECTIVE] /steps: make coffee"))
        XCTAssertFalse(AnswerComponents.wantsCards("What is the capital of France?"))
    }

    func test_sanitizerCutsBareRoleLeakOutsideFencesOnly() {
        let leaked = "Here is the answer.\n\nuser\nFollow-up question?\nassistant\nSelf-answered."
        XCTAssertEqual(AssistantOutputSanitizer.clean(leaked), "Here is the answer.")

        let fenced = "Example:\n```text\nuser\nassistant\n```\nDone."
        XCTAssertEqual(AssistantOutputSanitizer.clean(fenced), fenced)
    }

    func test_nanbeigeFamilyIsRecognized() {
        XCTAssertEqual(
            OnDeviceCompatibility.recognizedFamily(repoID: "mlx-community/Nanbeige4.1-3B-4bit", kind: .text),
            "nanbeige"
        )
        XCTAssertEqual(
            OnDeviceCompatibility.recognizedFamily(repoID: "openbmb/MiniCPM-V-4_5-GGUF", kind: .vlm),
            "minicpm-v"
        )
    }
}
