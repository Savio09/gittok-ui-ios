import Foundation

extension SourceTrace {
    struct Example: Codable, Sendable {
        let kind: String
        let line: Int
        let expression: String
        let expected: String
        let alternative: String
        let code: String?
    }

    public struct Prediction: Sendable {
        public let question: CodeGuide.Question
        public let expression: String?
        public let isAssertion: Bool
        public let source: Excerpt
        public let citation: URL
        public let context: Excerpt?
    }

    public var indexedLesson: Bool {
        (origin == "local_static" || origin == "sandbox_static") && blocks.first?.callerCount != nil
    }

    /// Before the reveal, show only the test setup. The full source and
    /// citations always refer to unmodified, contiguous lines in one revision.
    public func prediction(at index: Int) -> Prediction? {
        guard indexedLesson, blocks.indices.contains(index), let e = blocks[index].example,
              e.line > 0, e.line < Int.max, e.expected != e.alternative,
              [e.expression, e.expected, e.alternative].allSatisfy({
                  !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                  $0.utf8.count <= 256 && $0.rangeOfCharacter(from: .controlCharacters) == nil
              }) else { return nil }

        let block = blocks[index]
        let proof: Excerpt
        let prompt: String
        let why: String
        var context: Excerpt?
        switch e.kind {
        case "test":
            guard let test = block.test, let excerpt = test.excerpt, let callLine = test.callLine,
                  e.line >= callLine, e.line <= test.end, e.code == nil else { return nil }
            let lines = excerpt.code.components(separatedBy: "\n")
            let assertion = lines[e.line - test.start]
            guard assertion.contains(e.expression), assertion.contains(e.expected) else { return nil }
            proof = Excerpt(path: test.path, start: test.start, end: test.end, code: excerpt.code,
                            focusStart: e.line, focusEnd: e.line)
            if test.start < e.line {
                // Inline assertions can still rely on a setup block (for example, a test clock).
                let highlight = callLine < e.line ? callLine : nil
                context = Excerpt(path: test.path, start: test.start, end: e.line - 1,
                                  code: lines.prefix(e.line - test.start).joined(separator: "\n"),
                                  focusStart: highlight, focusEnd: highlight)
            }
            prompt = e.expression.count > 18 ? "What does the test expect?" : "What should \(e.expression) be?"
            why = "The assertion on line \(e.line) checks for \(e.expected)."
        case "doc":
            guard let code = e.code, code.utf8.count <= 1024, e.expression.hasPrefix(block.symbol + "("),
                  code.components(separatedBy: "\n").map({ $0.trimmingCharacters(in: .whitespaces) })
                    == [">>> " + e.expression, e.expected] else { return nil }
            proof = Excerpt(path: block.path, start: e.line, end: e.line + 1, code: code,
                            focusStart: e.line + 1, focusEnd: e.line + 1)
            prompt = "What does this call return?"
            why = "The example in \(block.symbol) shows \(e.expected)."
        default:
            return nil
        }
        guard let url = citation(path: proof.path, start: proof.start, end: proof.end) else { return nil }
        let correct = e.line % 2
        let options = correct == 0 ? [e.expected, e.alternative] : [e.alternative, e.expected]
        let question = CodeGuide.Question(step: index, prompt: prompt, options: options, answer: correct, why: why)
        let expression = e.kind == "doc" || e.expression.count > 18 ? e.expression : nil
        return Prediction(question: question, expression: expression, isAssertion: e.kind == "test",
                          source: proof, citation: url, context: context)
    }
}
