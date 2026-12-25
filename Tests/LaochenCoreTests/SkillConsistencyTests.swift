import Foundation
import XCTest
@testable import LaochenCore

final class SkillConsistencyTests: XCTestCase {
    private func loadSkillMarkdown() throws -> String {
        let testFile = URL(fileURLWithPath: #filePath)
        let repoRoot = testFile
            .deletingLastPathComponent() // LaochenCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
        let skillURL = repoRoot.appendingPathComponent("Resources/Skill/SKILL.md")
        return try String(contentsOf: skillURL, encoding: .utf8)
    }

    func testPublishedSkillMatchesBundledSkillByteForByte() throws {
        let testFile = URL(fileURLWithPath: #filePath)
        let repoRoot = testFile
            .deletingLastPathComponent() // LaochenCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
        let bundledSkill = try Data(contentsOf: repoRoot.appendingPathComponent("Resources/Skill/SKILL.md"))
        let publishedSkill = try Data(contentsOf: repoRoot.appendingPathComponent("skills/laochen-studio/SKILL.md"))
        XCTAssertEqual(publishedSkill, bundledSkill, "The published Agent Skill must match the bundled skill byte-for-byte.")
    }

    func testApplyOpReferenceMatchesEditOpKnownNames() throws {
        let md = try loadSkillMarkdown()
        guard let sectionRange = md.range(of: "## `laochen apply` Op Reference") else {
            return XCTFail("SKILL.md is missing the `laochen apply` Op Reference section.")
        }
        let section = md[sectionRange.upperBound...]
        var documented: [String: String] = [:]
        for line in section.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("## ") { break }
            guard trimmed.hasPrefix("| `") else { continue }
            let cols = trimmed.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            guard cols.count >= 2 else { continue }
            let opName = cols[0].trimmingCharacters(in: CharacterSet(charactersIn: "`"))
            documented[opName] = cols[1]
        }

        let expected = Set(EditOp.knownNames)
        let actual = Set(documented.keys)
        XCTAssertEqual(actual.subtracting(expected), [], "SKILL.md lists unknown apply ops")
        XCTAssertEqual(expected.subtracting(actual), [], "SKILL.md is missing EditOp entries")

        // Guard against stale tilt single-timestamp documentation.
        let tiltAddFields = documented["tilt.add"] ?? ""
        XCTAssertTrue(tiltAddFields.contains("`start`"))
        XCTAssertTrue(tiltAddFields.contains("`end`"))
        XCTAssertTrue(tiltAddFields.contains("`scale`"))
        XCTAssertTrue(tiltAddFields.contains("`offsetX`"))
        XCTAssertTrue(tiltAddFields.contains("`offsetY`"))
        XCTAssertFalse(tiltAddFields.contains("`time`"))

        let tiltUpdateFields = documented["tilt.update"] ?? ""
        XCTAssertTrue(tiltUpdateFields.contains("`start`"))
        XCTAssertTrue(tiltUpdateFields.contains("`end`"))
        XCTAssertFalse(tiltUpdateFields.contains("`time`"))
    }

    func testNoDuplicateNumberedH3Headings() throws {
        let md = try loadSkillMarkdown()
        var seen: [String: String] = [:]
        for line in md.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("### ") else { continue }
            let body = trimmed.dropFirst(4)
            guard let dot = body.firstIndex(of: ".") else { continue }
            let prefix = String(body[..<dot])
            guard !prefix.isEmpty, prefix.allSatisfy({ $0.isNumber || $0.isLetter }) else { continue }
            if let existing = seen[prefix] {
                XCTFail("Duplicate heading number '\(prefix).' in SKILL.md: '\(existing)' and '\(trimmed)'")
            }
            seen[prefix] = trimmed
        }
    }
}
