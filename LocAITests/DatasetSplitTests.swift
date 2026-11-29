import Testing
@testable import LocAI

@MainActor
struct DatasetSplitTests {

    private func examples(_ count: Int) -> [String] {
        (0..<count).map { "example \($0)" }
    }

    @Test func emptyDatasetThrowsNoExamples() {
        #expect(throws: LoRATrainingError.self) {
            _ = try DatasetSplit(examples: [], batchSize: 1)
        }
    }

    @Test func holdsOutTenPercentWhenLargeEnough() throws {
        let all = examples(100)
        let split = try DatasetSplit(examples: all, batchSize: 4)
        #expect(split.validation.count == 10)
        #expect(split.train.count == 90)
        // Validation is the tail, training the head; nothing lost or duplicated.
        #expect(split.train + split.validation == all)
    }

    @Test func validationFillsAtLeastOneBatch() throws {
        // 10% of 20 would be 2, but batch size 8 forces validation up to 8.
        let split = try DatasetSplit(examples: examples(40), batchSize: 8)
        #expect(split.validation.count == 8)
        #expect(split.train.count == 32)
    }

    @Test func exactBoundaryIsAccepted() throws {
        // needed = batchSize + max(batchSize, count / 10) = 2 + 2 = 4
        let split = try DatasetSplit(examples: examples(4), batchSize: 2)
        #expect(split.train.count == 2)
        #expect(split.validation.count == 2)
    }

    @Test func tooFewExamplesReportsNumbers() {
        do {
            _ = try DatasetSplit(examples: examples(5), batchSize: 4)
            Issue.record("Expected tooFewExamples to be thrown")
        } catch let LoRATrainingError.tooFewExamples(found, needed, batchSize) {
            #expect(found == 5)
            #expect(needed == 8)
            #expect(batchSize == 4)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test(arguments: [1, 2, 3, 4, 8])
    func bothPartsAlwaysHoldAFullBatch(batchSize: Int) throws {
        // Smallest accepted dataset for this batch size.
        let split = try DatasetSplit(examples: examples(batchSize * 2), batchSize: batchSize)
        #expect(split.train.count >= batchSize)
        #expect(split.validation.count >= batchSize)
    }
}
