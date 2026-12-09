import Foundation

public struct ModelStore: Sendable {
    public let applicationSupportDirectory: URL
    public let bundledModelURL: URL?

    public init(applicationSupportDirectory: URL, bundledModelURL: URL? = nil) {
        self.applicationSupportDirectory = applicationSupportDirectory
        self.bundledModelURL = bundledModelURL
    }

    public func modelURL(named name: String = "gemma-4-E2B-it.litertlm") -> URL {
        applicationSupportDirectory
            .appendingPathComponent("Models", isDirectory: true)
            .appendingPathComponent(name, isDirectory: false)
    }

    public func importedModelURL(minimumSize: Int = 1) throws -> URL {
        let modelsDirectory = applicationSupportDirectory
            .appendingPathComponent("Models", isDirectory: true)

        if let bundledModelURL, isUsableModel(bundledModelURL, minimumSize: minimumSize) {
            return bundledModelURL
        }

        for directory in [modelsDirectory, applicationSupportDirectory] {
            if let model = firstUsableModel(in: directory, minimumSize: minimumSize) {
                return model
            }
        }

        if let rebuilt = try rebuildSeededModelParts(minimumSize: minimumSize) {
            return rebuilt
        }

        throw ModelStoreError.modelNotFound(modelsDirectory)
    }

    @discardableResult
    public func adoptModel(from source: URL) throws -> URL {
        guard source.pathExtension.lowercased() == "litertlm" else {
            throw ModelStoreError.unsupportedFile(source)
        }

        let destination = modelURL(named: source.lastPathComponent)
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.copyItem(at: source, to: destination)
        return destination
    }

    private func firstUsableModel(in directory: URL, minimumSize: Int) -> URL? {
        let models = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        return models.first { model in
            isUsableModel(model, minimumSize: minimumSize)
        }
    }

    private func isUsableModel(_ url: URL, minimumSize: Int) -> Bool {
        guard url.pathExtension.lowercased() == "litertlm" else { return false }
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        return values?.isRegularFile == true && (values?.fileSize ?? 0) >= minimumSize
    }

    private func rebuildSeededModelParts(minimumSize: Int) throws -> URL? {
        let fileManager = FileManager.default
        let partsPrefix = "gemma-4-E2B-it.litertlm.part-"
        let parts = ((try? fileManager.contentsOfDirectory(
            at: applicationSupportDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(partsPrefix) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !parts.isEmpty else { return nil }

        let destination = modelURL()
        let temporaryDestination = destination.appendingPathExtension("assembling")
        try fileManager.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if fileManager.fileExists(atPath: temporaryDestination.path) {
            try fileManager.removeItem(at: temporaryDestination)
        }
        guard fileManager.createFile(atPath: temporaryDestination.path, contents: nil) else {
            throw ModelStoreError.couldNotCreateModel(temporaryDestination)
        }

        let output = try FileHandle(forWritingTo: temporaryDestination)
        defer { try? output.close() }
        for part in parts {
            do {
                let input = try FileHandle(forReadingFrom: part)
                defer { try? input.close() }
                while let data = try input.read(upToCount: 1_048_576), !data.isEmpty {
                    try output.write(contentsOf: data)
                }
            }
        }
        try output.close()

        let rebuiltSize = try temporaryDestination.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard rebuiltSize >= minimumSize else {
            throw ModelStoreError.modelNotFound(applicationSupportDirectory)
        }
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.moveItem(at: temporaryDestination, to: destination)
        return destination
    }
}

public enum ModelStoreError: LocalizedError {
    case unsupportedFile(URL)
    case modelNotFound(URL)
    case couldNotCreateModel(URL)

    public var errorDescription: String? {
        switch self {
        case let .unsupportedFile(url):
            return "Expected a .litertlm model file, received \(url.lastPathComponent)."
        case let .modelNotFound(directory):
            return "No .litertlm model was imported into \(directory.path)."
        case let .couldNotCreateModel(url):
            return "Could not create the reassembled model at \(url.path)."
        }
    }
}
