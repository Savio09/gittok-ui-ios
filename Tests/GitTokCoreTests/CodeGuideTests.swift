import Foundation
import XCTest
@testable import GitTokCore

final class CodeGuideTests: XCTestCase {
    func testEveryEditionHasCitationsAndATestablePrediction() throws {
        XCTAssertEqual(CodeGuide.collection.map(\.id), ["tartley/colorama", "python-humanize/humanize", "un33k/python-slugify"])
        for guide in CodeGuide.collection {
            let trace = guide.trace
            XCTAssertTrue(guide.license.contains("Copyright"))
            for (i, block) in trace.blocks.enumerated() {
                let focus = try XCTUnwrap(block.excerpt.highlightedLines)
                if i + 1 < trace.blocks.count {
                    let call = guide.callNames?[i] ?? trace.blocks[i + 1].symbol
                    let lines = block.excerpt.displayLines
                    XCTAssertTrue(focus.contains { lines[$0 - block.start].contains(call + "(") },
                                  "\(trace.slug) needs to highlight the next call to \(call)")
                }
                XCTAssertTrue(try XCTUnwrap(trace.citation(block)).path.contains("/blob/\(trace.commit)/"))
                XCTAssertFalse(try XCTUnwrap(block.contribution).isEmpty)
            }
            let example = trace.blocks[guide.question.step]
            XCTAssertTrue(try XCTUnwrap(trace.testCitation(example)).path.contains("/blob/\(trace.commit)/"))
            XCTAssertTrue(try XCTUnwrap(example.test?.excerpt).code.contains("assert"))
            XCTAssertEqual(Set(guide.question.options).count, 2)
        }
    }

    func testLiveMatchRequiresIdentityAndConsistentRevisionEvidence() throws {
        let guide = try XCTUnwrap(CodeGuide.collection.last)
        let sha = guide.trace.commit
        let other = String(repeating: "b", count: 40)
        func matches(_ revisions: [String], id: Int64 = 6220331, slug: String = "un33k/python-slugify",
                     host: String = "github.com", index: String? = nil) throws -> Bool {
            let claims = revisions.map { revision in
                ["label": "File", "source": ["kind": "file", "ref": "a.py",
                    "url": "https://\(host)/\(slug)/blob/\(revision)/a.py"],
                 "explanation": "File", "supports": "A"] as [String: Any]
            }
            let data = try JSONSerialization.data(withJSONObject: [
                "id": slug, "slug": slug, "githubId": id, "owner": "un33k", "name": "python-slugify",
                "kind": "cli", "description": "", "githubUrl": "https://github.com/\(slug)",
                "sections": [["kind": "idea", "title": "Files", "claims": claims]]
            ])
            var preview = try JSONDecoder().decode(RepoPreview.self, from: data)
            preview.indexRevision = index
            return guide.matchesRevision(of: preview)
        }
        XCTAssertTrue(try matches([sha]))
        XCTAssertTrue(try matches([], index: sha))
        XCTAssertFalse(try matches([]))
        XCTAssertFalse(try matches([sha, other]))
        XCTAssertFalse(try matches([sha], index: other))
        XCTAssertFalse(try matches([sha], id: 1))
        XCTAssertFalse(try matches([sha], slug: "other/fork"))
        XCTAssertFalse(try matches([sha], host: "github.com.example.com"))
    }
}
