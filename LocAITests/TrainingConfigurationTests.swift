import Testing
import Foundation
@testable import LocAI

@MainActor
struct TrainingConfigurationTests {

    private func makeConfiguration(
        dataset: URL,
        model: URL,
        layers: Int = 4,
        batch: Int = 1,
        iterations: Int = 10,
        learningRate: Float = 1e-5
    ) -> LoRATrainingConfiguration {
        LoRATrainingConfiguration(
            datasetURL: dataset,
            modelDirectory: model,
            adapterDirectory: FileManager.default.temporaryDirectory,
            exportDirectory: nil,
            loraLayers: layers,
            batchSize: batch,
            iterations: iterations,
            learningRate: learningRate
        )
    }

    private func makeValidModelDirectory() throws -> URL {
        let dir = try TestSupport.makeTempDirectory()
        try "{}".write(to: dir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        return dir
    }

    @Test func validConfigurationPasses() throws {
        let dataset = try TestSupport.makeTempFile("data.jsonl", contents: "{\"text\":\"hi\"}\n")
        let model = try makeValidModelDirectory()
        try makeConfiguration(dataset: dataset, model: model).validate()
    }

    @Test func missingDatasetFileIsRejected() throws {
        let model = try makeValidModelDirectory()
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("nope-\(UUID().uuidString).jsonl")
        #expect(throws: LoRATrainingError.self) {
            try makeConfiguration(dataset: missing, model: model).validate()
        }
    }

    @Test func datasetPathThatIsADirectoryIsRejected() throws {
        let model = try makeValidModelDirectory()
        let directory = try TestSupport.makeTempDirectory()
        #expect(throws: LoRATrainingError.self) {
            try makeConfiguration(dataset: directory, model: model).validate()
        }
    }

    @Test func modelDirectoryWithoutConfigJSONIsRejected() throws {
        let dataset = try TestSupport.makeTempFile("data.jsonl", contents: "{}")
        let emptyModel = try TestSupport.makeTempDirectory()
        #expect(throws: LoRATrainingError.self) {
            try makeConfiguration(dataset: dataset, model: emptyModel).validate()
        }
    }

    @Test(arguments: [
        (0, 1, 10, Float(1e-5)),
        (4, 0, 10, Float(1e-5)),
        (4, 1, 0, Float(1e-5)),
        (4, 1, 10, Float(0)),
        (-1, 1, 10, Float(1e-5)),
    ])
    func nonPositiveHyperparametersAreRejected(layers: Int, batch: Int, iterations: Int, learningRate: Float) throws {
        let dataset = try TestSupport.makeTempFile("data.jsonl", contents: "{}")
        let model = try makeValidModelDirectory()
        #expect(throws: LoRATrainingError.self) {
            try makeConfiguration(
                dataset: dataset, model: model,
                layers: layers, batch: batch, iterations: iterations, learningRate: learningRate
            ).validate()
        }
    }
}
