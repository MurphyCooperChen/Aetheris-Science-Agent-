import Foundation

// MARK: - Bibliography and claim audit

struct CitationIssue: Equatable, Identifiable {
    let id: UUID
    let kind: String
    let citationKey: String?
    let claimID: UUID?
    let message: String

    init(
        id: UUID = UUID(),
        kind: String,
        citationKey: String? = nil,
        claimID: UUID? = nil,
        message: String
    ) {
        self.id = id
        self.kind = kind
        self.citationKey = citationKey
        self.claimID = claimID
        self.message = message
    }
}

enum PaperBibliographyEngine {
    static let missingSource = "missingSource"
    static let orphanCitation = "orphanCitation"
    static let unverifiedSource = "unverifiedSource"
    static let contradictedEvidence = "contradictedEvidence"

    /// Checks manuscript citation keys against the separately stored bibliography.
    /// Verification is only reported here; this method never changes source metadata.
    static func audit(paper: ResearchPaper, bibliography: [BibliographyEntry] = []) -> [CitationIssue] {
        var issues: [CitationIssue] = []
        var citedKeys: [String] = []
        var citedKeySet = Set<String>()

        for manuscript in paper.manuscripts {
            for revision in manuscript.revisions {
                for section in revision.sections {
                    for rawKey in section.citationKeys {
                        let key = normalizedKey(rawKey)
                        guard !key.isEmpty, !citedKeySet.contains(key) else { continue }
                        citedKeySet.insert(key)
                        citedKeys.append(rawKey.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                }
            }
        }

        for displayedKey in citedKeys {
            let key = normalizedKey(displayedKey)
            let entries = bibliography.filter { normalizedKey($0.citationKey) == key }
            guard let entry = entries.first else {
                issues.append(CitationIssue(
                    kind: missingSource,
                    citationKey: displayedKey,
                    message: "正文引文「\(displayedKey)」在文献表中不存在。"
                ))
                continue
            }
            if !entry.metadataVerified {
                issues.append(CitationIssue(
                    kind: unverifiedSource,
                    citationKey: displayedKey,
                    message: "引文「\(displayedKey)」的题录元数据尚未经人工核验。"
                ))
            }
        }

        for entry in bibliography {
            let key = normalizedKey(entry.citationKey)
            guard !citedKeySet.contains(key) else { continue }
            let displayKey = entry.citationKey.trimmingCharacters(in: .whitespacesAndNewlines)
            issues.append(CitationIssue(
                kind: orphanCitation,
                citationKey: displayKey.isEmpty ? nil : displayKey,
                message: displayKey.isEmpty
                    ? "文献条目的 citationKey 为空，且无法与正文引文对应。"
                    : "文献表条目「\(displayKey)」未被任何稿件章节引用。"
            ))
        }

        for claim in paper.claims {
            if claim.evidenceLinks.isEmpty {
                issues.append(CitationIssue(
                    kind: missingSource,
                    claimID: claim.id,
                    message: "主张「\(claimDisplay(claim))」没有任何证据或来源链接。"
                ))
            }

            for link in claim.evidenceLinks {
                if link.stance == .contradict {
                    issues.append(CitationIssue(
                        kind: contradictedEvidence,
                        claimID: claim.id,
                        message: "主张「\(claimDisplay(claim))」存在相互矛盾的证据，需要复核主张边界或结论。"
                    ))
                }

                guard link.sourceType == .literature, !link.verifiedByHuman else { continue }
                let entry = matchingEntry(for: link, in: bibliography)
                if let entry, entry.metadataVerified { continue }

                issues.append(CitationIssue(
                    kind: unverifiedSource,
                    claimID: claim.id,
                    message: "主张「\(claimDisplay(claim))」的文献证据尚未经人工核验。"
                ))
            }
        }

        return issues
    }

    /// Returns whether a human has enough identifiers to check the source.
    /// A non-empty DOI/sourceID alone does not prove that the source is real or verified.
    static func canMarkVerified(entry: BibliographyEntry) -> Bool {
        !normalizedKey(entry.citationKey).isEmpty
            && !entry.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (!normalizedIdentifier(entry.doi).isEmpty
                || !normalizedIdentifier(entry.sourceID).isEmpty)
    }

    private static func claimDisplay(_ claim: Claim) -> String {
        let text = claim.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? claim.id.uuidString : text
    }

    private static func matchingEntry(
        for link: EvidenceLink,
        in bibliography: [BibliographyEntry]
    ) -> BibliographyEntry? {
        let source = normalizedIdentifier(link.sourceID)
        guard !source.isEmpty else { return nil }
        return bibliography.first { entry in
            let identifiers = [entry.citationKey, entry.doi, entry.sourceID, entry.id.uuidString]
            return identifiers.contains { normalizedIdentifier($0) == source }
        }
    }

    private static func normalizedKey(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func normalizedIdentifier(_ value: String) -> String {
        var identifier = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if identifier.hasPrefix("https://doi.org/") {
            identifier.removeFirst("https://doi.org/".count)
        } else if identifier.hasPrefix("http://doi.org/") {
            identifier.removeFirst("http://doi.org/".count)
        } else if identifier.hasPrefix("doi:") {
            identifier.removeFirst("doi:".count)
        }
        return identifier.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Review response closure

enum PaperScholarlyError: LocalizedError, Equatable {
    case incompleteResponses([String])

    var errorDescription: String? {
        switch self {
        case .incompleteResponses(let identifiers):
            return "仍有审稿意见未完成闭环：\(identifiers.joined(separator: "、"))"
        }
    }
}

enum PaperReviewEngine {
    /// Returns the comments that do not yet satisfy the response and traceability requirements.
    static func missingClosure(for round: ReviewRound) -> [UUID] {
        round.comments.compactMap { comment in
            guard let response = round.responses.first(where: { $0.commentID == comment.id }) else {
                return comment.id
            }

            let hasReply = hasText(response.responseFinal) || hasText(response.responseDraft)
            let hasLocator = !response.sectionLocators.isEmpty
                || !response.evidenceArtifactVersionIDs.isEmpty
            let hasAuthorConfirmation = response.authorStatus != .draft
            let isClosed = response.isClosed
            let indicatesCannotFulfill = response.disposition == .cannotFulfill
                || response.authorStatus == .cannotFulfillExplained
            let satisfiesCannotFulfill = !indicatesCannotFulfill
                || (response.authorStatus == .cannotFulfillExplained && hasText(response.responseFinal))

            return hasReply && hasLocator && hasAuthorConfirmation && isClosed && satisfiesCannotFulfill
                ? nil
                : comment.id
        }
    }

    static func close(roundID: UUID, submission: inout SubmissionRecord) throws {
        guard let roundIndex = submission.rounds.firstIndex(where: { $0.id == roundID }) else {
            throw PaperScholarlyError.incompleteResponses(["找不到审稿轮次：\(roundID.uuidString)"])
        }

        let missing = missingClosure(for: submission.rounds[roundIndex])
        guard missing.isEmpty else {
            throw PaperScholarlyError.incompleteResponses(missing.map(\.uuidString))
        }

        for responseIndex in submission.rounds[roundIndex].responses.indices {
            submission.rounds[roundIndex].responses[responseIndex].isClosed = true
        }
        submission.rounds[roundIndex].decision = "closed"
    }

    /// Creates blank response placeholders without drafting, confirming, or closing them.
    static func prepareResponses(round: inout ReviewRound) {
        let existingCommentIDs = Set(round.responses.map(\.commentID))
        for comment in round.comments where !existingCommentIDs.contains(comment.id) {
            round.responses.append(ResponseItem(commentID: comment.id))
        }
    }

    private static func hasText(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
