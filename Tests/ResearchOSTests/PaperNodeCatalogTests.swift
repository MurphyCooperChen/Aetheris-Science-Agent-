import Foundation
import XCTest
@testable import ResearchOS

final class PaperNodeCatalogTests: XCTestCase {
    func testCatalogContainsExactlyN01ThroughN29InOrder() {
        let expectedIDs = (1...29).map { String(format: "N%02d", $0) }

        XCTAssertEqual(PaperNodeCatalog.all.count, 29)
        XCTAssertEqual(PaperNodeCatalog.all.map(\.id), expectedIDs)
        XCTAssertEqual(Set(PaperNodeCatalog.all.map(\.id)).count, 29)
        XCTAssertEqual(Set(PaperNodeCatalog.all.map(\.id)), Set(expectedIDs))

        for id in expectedIDs {
            XCTAssertNotNil(PaperNodeCatalog.definition(id), "Missing node \(id)")
        }
        XCTAssertNil(PaperNodeCatalog.definition("N30"))
    }

    func testEveryNodeHasCompleteCapabilitiesAndExitChecks() {
        for node in PaperNodeCatalog.all {
            XCTAssertFalse(node.title.isEmpty, "\(node.id) title")
            XCTAssertFalse(node.inputSummary.isEmpty, "\(node.id) input")
            XCTAssertFalse(node.outputSummary.isEmpty, "\(node.id) output")
            XCTAssertFalse(node.agentCapabilities.isEmpty, "\(node.id) agent capabilities")
            XCTAssertFalse(node.humanResponsibility.isEmpty, "\(node.id) human responsibility")
            XCTAssertFalse(node.exitChecks.isEmpty, "\(node.id) exit checks")
            XCTAssertFalse(node.researchTypes.isEmpty, "\(node.id) research types")

            for check in node.exitChecks {
                XCTAssertFalse(
                    check.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    "\(node.id) contains an empty exit check"
                )
            }
        }
    }

    func testStageDistributionMatchesSevenPhaseSpecification() {
        let counts = PaperStage.allCases.map { PaperNodeCatalog.nodes(in: $0).count }
        XCTAssertEqual(counts, [4, 3, 4, 4, 6, 6, 2])

        XCTAssertEqual(PaperNodeCatalog.nodes(in: .conception).map(\.id), ["N01", "N02", "N03", "N04"])
        XCTAssertEqual(PaperNodeCatalog.nodes(in: .design).map(\.id), ["N05", "N06", "N07"])
        XCTAssertEqual(PaperNodeCatalog.nodes(in: .execution).map(\.id), ["N08", "N09", "N10", "N11"])
        XCTAssertEqual(PaperNodeCatalog.nodes(in: .storyline).map(\.id), ["N12", "N13", "N14", "N15"])
        XCTAssertEqual(PaperNodeCatalog.nodes(in: .internalReview).map(\.id), ["N16", "N17", "N18", "N19", "N20", "N21"])
        XCTAssertEqual(PaperNodeCatalog.nodes(in: .submission).map(\.id), ["N22", "N23", "N24", "N25", "N26", "N27"])
        XCTAssertEqual(PaperNodeCatalog.nodes(in: .publication).map(\.id), ["N28", "N29"])
    }

    func testDefaultGatesAreAttachedToExpectedNodes() {
        let expected: [String: PaperGateID] = [
            "N04": .g1,
            "N06": .g2,
            "N11": .g3,
            "N20": .g4,
            "N27": .g5,
            "N28": .g6
        ]

        var actual: [String: PaperGateID] = [:]
        for node in PaperNodeCatalog.all {
            actual[node.id] = node.defaultGate
            XCTAssertEqual(node.defaultGate, expected[node.id], "\(node.id) gate")
        }
        XCTAssertEqual(actual.compactMapValues { $0 }, expected)
    }

    func testEveryResearchTypeHasExplainedRelevanceAndPreservesCriticalGates() {
        let criticalIDs: Set<String> = ["N04", "N05", "N06", "N20", "N27", "N28"]

        for researchType in PaperResearchType.allCases {
            for node in PaperNodeCatalog.all {
                let result = PaperNodeCatalog.relevance(for: node, researchType: researchType)
                let reason = result.1.trimmingCharacters(in: .whitespacesAndNewlines)

                XCTAssertFalse(
                    reason.isEmpty,
                    "\(node.id) / \(researchType.rawValue) missing relevance reason"
                )

                if criticalIDs.contains(node.id) {
                    XCTAssertNotEqual(
                        result.0,
                        .notApplicable,
                        "\(node.id) must remain applicable for \(researchType.rawValue)"
                    )
                }

                if node.defaultGate != nil && result.0 == .optional {
                    XCTAssertTrue(
                        reason.contains("人工"),
                        "\(node.id) optional relevance must preserve human gate responsibility"
                    )
                    XCTAssertTrue(
                        reason.contains("G") || reason.contains("gate"),
                        "\(node.id) optional relevance must explicitly preserve its gate"
                    )
                }
            }
        }
    }

    func testReviewKeepsLiteratureAndManuscriptNodesWhileMarkingWetWorkClearly() throws {
        let review = PaperResearchType.review
        let n02 = try node("N02")
        let n06 = try node("N06")
        let n08 = try node("N08")

        XCTAssertEqual(PaperNodeCatalog.relevance(for: n06, researchType: review).0, .optional)
        XCTAssertEqual(PaperNodeCatalog.relevance(for: n08, researchType: review).0, .notApplicable)
        XCTAssertNotEqual(PaperNodeCatalog.relevance(for: n02, researchType: review).0, .notApplicable)

        for number in 12...21 {
            let nodeID = String(format: "N%02d", number)
            let definition = try node(nodeID)
            XCTAssertNotEqual(
                PaperNodeCatalog.relevance(for: definition, researchType: review).0,
                .notApplicable,
                "\(nodeID) must not be removed for review research"
            )
        }
    }

    func testFirstAndLastLifecycleNodesExist() throws {
        let first = try node("N01")
        let last = try node("N29")

        XCTAssertEqual(first.stage, .conception)
        XCTAssertEqual(last.stage, .publication)
        XCTAssertFalse(first.title.isEmpty)
        XCTAssertFalse(last.title.isEmpty)
    }

    private func node(_ id: String) throws -> PaperNodeDefinition {
        try XCTUnwrap(PaperNodeCatalog.definition(id), "Missing node \(id)")
    }
}
