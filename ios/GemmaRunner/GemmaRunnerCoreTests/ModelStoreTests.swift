import Foundation
import Testing
@testable import GemmaRunnerCore

/// `ModelStore`'s resolution order: bundle → `Application Support/Models` →
/// `Application Support` → reassembled `.part-*` chunks. Every case builds its
/// own temporary root, so the suite is safe to run in parallel.
@Suite("Model store")
struct ModelStoreTests {

    /// A fresh temporary directory, removed when the returned handle is dropped.
    ///
    /// swift-testing suites are structs with no `tearDown`, so cleanup rides on
    /// `deinit` of a class handle rather than a `defer` in each test.
    private final class TempRoot {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        deinit { try? FileManager.default.removeItem(at: url) }
    }

    @Test("Finds the first imported .litertlm model")
    func findsTheFirstImportedLiteRTLMModel() throws {
        let root = TempRoot()
        let store = ModelStore(applicationSupportDirectory: root.url)
        let installed = store.modelURL(named: "gemma-4-E2B-it.litertlm")
        try FileManager.default.createDirectory(
            at: installed.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("fixture".utf8).write(to: installed)

        #expect(try store.importedModelURL().standardizedFileURL == installed.standardizedFileURL)
    }

    @Test("Finds a device-seeded model at the Application Support root")
    func findsDeviceSeededModelAtApplicationSupportRoot() throws {
        let root = TempRoot()
        let seeded = root.url.appendingPathComponent("gemma-4-E2B-it.litertlm")
        try FileManager.default.createDirectory(at: root.url, withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: seeded)

        let store = ModelStore(applicationSupportDirectory: root.url)

        #expect(try store.importedModelURL().standardizedFileURL == seeded.standardizedFileURL)
    }

    @Test("Reassembles transfer parts when the seeded model is truncated")
    func reassemblesTransferPartsWhenSeededModelIsTruncated() throws {
        let root = TempRoot()
        try FileManager.default.createDirectory(at: root.url, withIntermediateDirectories: true)
        let name = "gemma-4-E2B-it.litertlm"
        try Data("partial".utf8).write(to: root.url.appendingPathComponent(name))
        try Data("full ".utf8).write(to: root.url.appendingPathComponent("\(name).part-000"))
        try Data("model".utf8).write(to: root.url.appendingPathComponent("\(name).part-001"))

        let store = ModelStore(applicationSupportDirectory: root.url)
        let rebuilt = try store.importedModelURL(minimumSize: 10)

        #expect(rebuilt.standardizedFileURL == store.modelURL(named: name).standardizedFileURL)
        #expect(try Data(contentsOf: rebuilt) == Data("full model".utf8))
    }

    @Test("A complete bundled model wins over Application Support")
    func usesCompleteBundledModelWhenAvailable() throws {
        let root = TempRoot()
        try FileManager.default.createDirectory(at: root.url, withIntermediateDirectories: true)
        let bundled = root.url.appendingPathComponent("gemma-4-E2B-it.litertlm")
        try Data("complete model".utf8).write(to: bundled)

        let store = ModelStore(
            applicationSupportDirectory: root.url.appendingPathComponent("Application Support"),
            bundledModelURL: bundled
        )

        #expect(
            try store.importedModelURL(minimumSize: 10).standardizedFileURL
                == bundled.standardizedFileURL
        )
    }

    @Test("Adopting a model copies it into Application Support")
    func adoptingModelCopiesItIntoApplicationSupport() throws {
        let root = TempRoot()
        let source = root.url.appendingPathComponent("gemma-4-E2B-it.litertlm")
        try FileManager.default.createDirectory(at: root.url, withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: source)

        let store = ModelStore(applicationSupportDirectory: root.url)
        let adopted = try store.adoptModel(from: source)

        #expect(adopted.lastPathComponent == "gemma-4-E2B-it.litertlm")
        #expect(FileManager.default.fileExists(atPath: adopted.path))
        #expect(try Data(contentsOf: adopted) == Data("fixture".utf8))
    }
}
