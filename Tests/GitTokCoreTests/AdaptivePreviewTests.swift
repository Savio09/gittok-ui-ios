import XCTest
@testable import GitTokCore

final class AdaptivePreviewTests: XCTestCase {
    func testDecodesCodeArchitectureAndBuildsCLILens() throws {
        let json = """
        {
          "id": "cli/cli",
          "owner": "cli",
          "name": "cli",
          "slug": "cli/cli",
          "kind": "cli",
          "language": "Go",
          "description": "GitHub official CLI",
          "github_url": "https://github.com/cli/cli",
          "architecture": {
            "lens": "cli",
            "summary": "Go command-line tool organized across cmd/gh, pkg, internal, starting at cmd/gh/main.go.",
            "readme_independent": true,
            "evidence_mode": "not_executed",
            "commit": "0123456789abcdef0123456789abcdef01234567",
            "modules": [
              {"name": "gh", "path": "cmd/gh", "role": "CLI", "file_count": 3, "url": "https://github.com/cli/cli/tree/0123456789abcdef0123456789abcdef01234567/cmd/gh"}
            ],
            "entry_points": [
              {"kind": "entry", "label": "Go entry point", "detail": "cmd/gh/main.go", "path": "cmd/gh/main.go", "lines": "12", "url": "https://github.com/cli/cli/blob/0123456789abcdef0123456789abcdef01234567/cmd/gh/main.go#L12"}
            ],
            "highlights": [
              {"kind": "command", "label": "$ gh", "detail": "Go command package", "path": "cmd/gh/main.go", "url": "https://github.com/cli/cli/blob/0123456789abcdef0123456789abcdef01234567/cmd/gh/main.go"},
              {"kind": "framework", "label": "Cobra CLI", "detail": "go.mod", "path": "go.mod"}
            ]
          }
        }
        """
        let preview = try Wire.decoder().decode(RepoPreview.self, from: Data(json.utf8))
        let blueprint = try XCTUnwrap(preview.adaptiveBlueprint)
        XCTAssertEqual(blueprint.lens, .cli)
        XCTAssertEqual(blueprint.lens.title, "Command & Binary Surface")
        XCTAssertEqual(blueprint.commitShort, "0123456")
        XCTAssertEqual(blueprint.commands.map(\.label), ["$ gh"])
        XCTAssertEqual(blueprint.highlights.map(\.label), ["Cobra CLI"])
        XCTAssertEqual(blueprint.modules.first?.safeURL?.absoluteString, "https://github.com/cli/cli/tree/0123456789abcdef0123456789abcdef01234567/cmd/gh")
        XCTAssertTrue(blueprint.readmeIndependent)
    }

    func testLibraryLensBuildsPackageCallout() throws {
        let json = """
        {
          "id": "tartley/colorama",
          "owner": "tartley",
          "name": "colorama",
          "slug": "tartley/colorama",
          "kind": "library",
          "language": "Python",
          "description": "",
          "github_url": "https://github.com/tartley/colorama",
          "architecture": {
            "lens": "library",
            "summary": "Python importable library organized across colorama, starting at colorama/__init__.py.",
            "readme_independent": true,
            "evidence_mode": "not_executed",
            "highlights": [
              {"kind": "package", "label": "colorama"},
              {"kind": "dependency_footprint", "label": "Zero runtime deps"}
            ]
          }
        }
        """
        let preview = try Wire.decoder().decode(RepoPreview.self, from: Data(json.utf8))
        let blueprint = try XCTUnwrap(preview.adaptiveBlueprint)
        XCTAssertEqual(blueprint.lens, .library)
        XCTAssertEqual(blueprint.packageCallout, "colorama · Zero runtime deps")
    }

    func testLegacyPreviewWithoutArchitectureDecodesNilBlueprint() throws {
        let json = """
        {
          "id": "any/repo",
          "owner": "any",
          "name": "repo",
          "slug": "any/repo",
          "kind": "backend",
          "description": "Legacy payload",
          "github_url": "https://github.com/any/repo"
        }
        """
        let preview = try Wire.decoder().decode(RepoPreview.self, from: Data(json.utf8))
        XCTAssertNil(preview.architecture)
        XCTAssertNil(preview.adaptiveBlueprint)
    }

    func testAllSixLensTitlesAndUnconfirmedFlag() {
        XCTAssertEqual(AdaptivePreviewLens(kind: "frontend").title, "Web App Blueprint")
        XCTAssertEqual(AdaptivePreviewLens(kind: "backend").title, "Service & API Surface")
        XCTAssertEqual(AdaptivePreviewLens(kind: "library").title, "Package & Public API")
        XCTAssertEqual(AdaptivePreviewLens(kind: "cli").title, "Command & Binary Surface")
        XCTAssertEqual(AdaptivePreviewLens(kind: "mobile").title, "Mobile App Blueprint")
        XCTAssertEqual(AdaptivePreviewLens(kind: "other").title, "Codebase Map")
        XCTAssertTrue(AdaptivePreviewLens(kind: "other").isUnconfirmed)
        XCTAssertFalse(AdaptivePreviewLens(kind: "cli").isUnconfirmed)
    }
}
