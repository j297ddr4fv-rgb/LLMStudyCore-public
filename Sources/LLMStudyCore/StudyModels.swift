import Foundation

enum QuestionModelChoice: String, CaseIterable, Identifiable {
    case flash
    case plus
    case max

    var id: String { rawValue }

    var dashScopeModelName: String {
        switch self {
        case .flash:
            return "qwen3.6-flash"
        case .plus:
            return "qwen3.6-plus"
        case .max:
            return "qwen3-max"
        }
    }
}

enum CoursewareKind: String, CaseIterable, Identifiable {
    case pdf
    case pptx

    var id: String { rawValue }
}

struct ImportedCourseware: Identifiable, Hashable {
    let id: UUID
    let url: URL
    let kind: CoursewareKind
    let importedAt: Date
    var extractedText: String
}

struct ASRSegment: Identifiable, Hashable {
    enum Status: String {
        case queuedOffline
        case waitingUpload
        case uploaded
        case failed
    }

    let id: UUID
    let createdAt: Date
    let localURL: URL?
    var transcriptText: String
    var status: Status
}

struct QATurn: Identifiable, Hashable {
    enum DeliveryStatus: String, Hashable {
        case pending
        case answered
        case failed
    }

    let id: String
    let createdAt: Date
    let question: String
    let referenceIDs: [String]
    var answer: String
    let attachedImageDataURL: String?
    var status: DeliveryStatus
    var ttsAudioFileName: String?
    var ttsAudioURL: URL?
}

struct PromptBundle {
    let questionID: String
    let systemPrompt: String
    let stableContext: String
    let userQuestionPrompt: String
    let referenceIDs: [String]
}

struct ClassSession: Identifiable {
    let id: UUID
    var instance: CourseInstance
    let startedAt: Date
    var selectedQuestionModel: QuestionModelChoice
    var courseware: [ImportedCourseware]
    var asrSegments: [ASRSegment]
    var qaTurns: [QATurn]
    var pendingQuestion: String
    var latestAnswerAudioFileName: String?
    var latestAnswerAudioURL: URL?

    var persistentContextText: String {
        var sections: [String] = []
        sections.append("# Course")
        sections.append(instance.courseName)

        if !courseware.isEmpty {
            let coursewareLines = courseware.enumerated().map { index, item in
                formatCoursewareItem(index: index, item: item)
            }
            let coursewareBlock = coursewareLines.joined(separator: "\n\n")
            sections.append("# Courseware\n" + coursewareBlock)
        }

        let nonEmptySegments = asrSegments.filter { !$0.transcriptText.isEmpty }
        let uploadedSegments = nonEmptySegments.enumerated().map { index, item in
            formatASRSegment(index: index, item: item)
        }

        if !uploadedSegments.isEmpty {
            let asrBlock = uploadedSegments.joined(separator: "\n\n")
            sections.append("# Live ASR\n" + asrBlock)
        }

        return sections.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func formatCoursewareItem(index: Int, item: ImportedCourseware) -> String {
        let pageTitle = "## courseware[\(index + 1)]"
        let kindLine = "kind: \(item.kind.rawValue)"
        let nameLine = "name: \(item.url.lastPathComponent)"
        let text = item.extractedText.trimmingCharacters(in: .whitespacesAndNewlines)
        return [pageTitle, kindLine, nameLine, text].joined(separator: "\n")
    }

    private func formatASRSegment(index: Int, item: ASRSegment) -> String {
        let title = "## asr[\(index + 1)]"
        let statusLine = "status: \(item.status.rawValue)"
        let text = item.transcriptText.trimmingCharacters(in: .whitespacesAndNewlines)
        return [title, statusLine, text].joined(separator: "\n")
    }
}

struct SelfCheckItem: Identifiable {
    enum Outcome: String {
        case passed
        case failed
    }

    let id = UUID()
    let title: String
    let outcome: Outcome
    let detail: String
}

struct SelfCheckReport {
    let ranAt: Date
    let items: [SelfCheckItem]

    var summaryLine: String {
        let passed = items.filter { $0.outcome == .passed }.count
        return "\(passed)/\(items.count) passed"
    }
}

struct AppLogEntry: Identifiable, Hashable {
    enum Level: String, Hashable {
        case info
        case error
    }

    let id: UUID
    let createdAt: Date
    let category: String
    let level: Level
    let message: String
    let metadata: [String: String]

    func exportLine(using formatter: ISO8601DateFormatter) -> String {
        let timestamp = formatter.string(from: createdAt)
        let metadataText: String
        if metadata.isEmpty {
            metadataText = "-"
        } else {
            metadataText = metadata
                .sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value)" }
                .joined(separator: " | ")
        }
        return "[\(timestamp)] [\(level.rawValue.uppercased())] [\(category)] \(message)\n\(metadataText)"
    }
}

enum QuestionReferenceParser {
    static func parse(_ raw: String) -> (referenceIDs: [String], questionText: String) {
        let pieces = raw.split(whereSeparator: \.isWhitespace)
        var references: [String] = []
        var remainder: [String] = []

        for piece in pieces {
            let token = String(piece)
            if token.hasPrefix("@"), token.dropFirst().uppercased().hasPrefix("Q-") {
                references.append(String(token.dropFirst()).uppercased())
            } else {
                remainder.append(token)
            }
        }
        return (references, remainder.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

enum PromptComposer {
    static let systemPrompt = """
    你是课堂实时学习助手。回答必须基于提供的课件、实时 ASR 和用户显式引用的历史问答。
    如果上下文不够，就明确说明资料不足，不要猜测。
    回答以中文为主，核心术语可保留英文。
    """

    static func buildPrompt(
        questionID: String,
        rawQuestion: String,
        session: ClassSession
    ) -> PromptBundle {
        let parsed = QuestionReferenceParser.parse(rawQuestion)
        let referenceBlock = buildReferenceBlock(referenceIDs: parsed.referenceIDs, session: session)
        let normalizedQuestion = parsed.questionText.isEmpty ? "[empty]" : parsed.questionText
        let promptLines = [
            "Question ID: \(questionID)",
            "Question:",
            normalizedQuestion,
            "",
            "Referenced prior QA:",
            referenceBlock,
            "",
            "Requirements:",
            "- Start with a direct answer.",
            "- Then give concise evidence grounded in the class materials.",
            "- If the source is uncertain, say so clearly.",
            "- Output plain text only."
        ]
        let userPrompt = promptLines.joined(separator: "\n")

        return PromptBundle(
            questionID: questionID,
            systemPrompt: systemPrompt,
            stableContext: session.persistentContextText,
            userQuestionPrompt: userPrompt,
            referenceIDs: parsed.referenceIDs
        )
    }

    static func buildReferenceBlock(referenceIDs: [String], session: ClassSession) -> String {
        guard !referenceIDs.isEmpty else {
            return "[none]"
        }
        let chunks = referenceIDs.map { refID in
            formatReferenceBlock(referenceID: refID, session: session)
        }
        return chunks.joined(separator: "\n\n")
    }

    private static func formatReferenceBlock(referenceID: String, session: ClassSession) -> String {
        guard let turn = session.qaTurns.first(where: { $0.id == referenceID }) else {
            return "\(referenceID): [missing]"
        }
        let lines = [
            "ID: \(turn.id)",
            "Question: \(turn.question)",
            "Answer:",
            turn.answer
        ]
        return lines.joined(separator: "\n")
    }
}

struct AppSettings {
    var apiKey: String
    var baseURL: String
    var asrModel: String
    var ttsModel: String
    var ttsVoice: String
    var ttsLanguageType: String
    var useMockBackend: Bool

    static let `default` = AppSettings(
        apiKey: "",
        baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1",
        asrModel: "qwen3-asr-flash",
        ttsModel: "qwen3-tts-flash",
        ttsVoice: "Cherry",
        ttsLanguageType: "English",
        useMockBackend: false
    )
}
