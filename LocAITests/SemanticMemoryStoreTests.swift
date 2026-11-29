import Testing
import Foundation
@testable import LocAI

// REQUIRES one change in SemanticMemoryStore.swift so tests don't touch the
// real Application Support folder. Replace the init's first lines with:
//
//   init(fileURL: URL? = nil, fileManager: FileManager = .default) {
//       if let fileURL {
//           self.fileURL = fileURL
//       } else {
//           let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
//           let directory = appSupport.appendingPathComponent("LocAI", isDirectory: true)
//           self.fileURL = directory.appendingPathComponent("semantic-memory.json")
//       }
//       guard let data = try? Data(contentsOf: self.fileURL), ... // rest unchanged

@MainActor
struct SemanticMemoryStoreTests {

    private func makeStore() throws -> (SemanticMemoryStore, URL) {
        let url = try TestSupport.makeTempDirectory().appendingPathComponent("memory.json")
        return (SemanticMemoryStore(fileURL: url), url)
    }

    @Test func startsEmpty() throws {
        let (store, _) = try makeStore()
        #expect(store.entries.isEmpty)
    }

    @Test func blankQuestionOrAnswerIsIgnored() throws {
        let (store, _) = try makeStore()
        store.remember(question: "   ", answer: "answer")
        store.remember(question: "question", answer: "\n\n")
        #expect(store.entries.isEmpty)
    }

    @Test func fieldsAreTrimmedAndCapped() throws {
        let (store, _) = try makeStore()
        store.remember(
            question: "  " + String(repeating: "q", count: 1_000) + "  ",
            answer: String(repeating: "a", count: 2_000)
        )
        #expect(store.entries[0].question.count == 700)
        #expect(store.entries[0].answer.count == 1_400)
    }

    @Test func keepsOnlyTheNewest200Entries() throws {
        let (store, _) = try makeStore()
        for i in 0..<205 {
            store.remember(question: "question \(i)", answer: "answer \(i)")
        }
        #expect(store.entries.count == 200)
        #expect(store.entries.first?.question == "question 5")
        #expect(store.entries.last?.question == "question 204")
    }

    @Test func persistsAndReloads() throws {
        let (store, url) = try makeStore()
        store.remember(question: "favourite colour", answer: "blue")
        let reloaded = SemanticMemoryStore(fileURL: url)
        #expect(reloaded.entries.count == 1)
        #expect(reloaded.entries[0].answer == "blue")
    }

    @Test func clearEmptiesStoreAndFile() throws {
        let (store, url) = try makeStore()
        store.remember(question: "q", answer: "a")
        store.clear()
        #expect(store.entries.isEmpty)
        #expect(SemanticMemoryStore(fileURL: url).entries.isEmpty)
    }

    @Test func retrievesTheRelevantEntry() throws {
        let (store, _) = try makeStore()
        store.remember(question: "How do I bake sourdough bread?", answer: "Use an active starter, flour and water.")
        store.remember(question: "Мій улюблений колір", answer: "Ти казав, що це синій колір.")
        let hits = store.relevantEntries(for: "який мій улюблений колір")
        #expect(hits.first?.question == "Мій улюблений колір")
    }

    @Test func unrelatedQueryReturnsNothing() throws {
        let (store, _) = try makeStore()
        store.remember(question: "How do I bake sourdough bread?", answer: "Use an active starter.")
        #expect(store.relevantEntries(for: "quantum chromodynamics lagrangian").isEmpty)
    }

    @Test func emptyOrSymbolOnlyQueryReturnsNothing() throws {
        let (store, _) = try makeStore()
        store.remember(question: "hello there", answer: "general kenobi")
        #expect(store.relevantEntries(for: "").isEmpty)
        #expect(store.relevantEntries(for: "?!... --").isEmpty)
    }

    @Test func respectsLimit() throws {
        let (store, _) = try makeStore()
        for i in 0..<6 {
            store.remember(question: "swift concurrency actors \(i)", answer: "actors isolate state")
        }
        #expect(store.relevantEntries(for: "swift concurrency actors", limit: 2).count == 2)
    }

    @Test func matchesInflectedForms() throws {
        // Character trigrams should bridge small word-form differences.
        let (store, _) = try makeStore()
        store.remember(question: "I am training adapters", answer: "LoRA adapters train fast")
        #expect(!store.relevantEntries(for: "trained adapter").isEmpty)
    }
}
