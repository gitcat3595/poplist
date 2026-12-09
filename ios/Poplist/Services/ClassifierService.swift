import Foundation

struct ClassifiedTask {
    var task: PopTask
    var subtasks: [String]
}

private struct ClassifiedTaskDTO: Decodable {
    let text: String
    let timing: String
    let category: String
    let subtasks: [String]?

    enum CodingKeys: String, CodingKey {
        case text, timing, category, subtasks
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
        timing = try container.decodeIfPresent(String.self, forKey: .timing) ?? TaskTiming.thisWeek.rawValue
        category = try container.decodeIfPresent(String.self, forKey: .category) ?? TaskCategory.other.rawValue
        if let steps = try? container.decode([String].self, forKey: .subtasks) {
            subtasks = steps
        } else {
            subtasks = nil
        }
    }
}

private struct ClassifyResponse: Decodable {
    let tasks: [ClassifiedTaskDTO]
}

actor ClassifierService {
    static let shared = ClassifierService()

    private let apiURL = URL(string: Constants.classifyAPIURL)!

    /// Classifies speech into parent tasks. Sends `decompose: true` and keeps
    /// any `subtasks` the API returns. Network and decode failures fall back
    /// to on-device splitting and never surface as errors.
    func classify(transcript: String, lang: String = "en") async -> [ClassifiedTask] {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if let remote = await requestClassification(transcript: trimmed, lang: lang), !remote.isEmpty {
            let expanded = expand(remote)
            if !expanded.isEmpty { return expanded }
        }
        return localClassify(transcript: trimmed)
    }

    // MARK: - API

    private func requestClassification(transcript: String, lang: String) async -> [ClassifiedTaskDTO]? {
        var request = URLRequest(url: apiURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 15

        let body: [String: Any] = [
            "transcript": transcript,
            "categories": ["Work", "Home", "Personal", "Other"],
            "defaultTiming": "This Week",
            "lang": lang,
            "decompose": true
        ]

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return nil
            }
            return try JSONDecoder().decode(ClassifyResponse.self, from: data).tasks
        } catch {
            return nil
        }
    }

    /// Uses API subtasks when they exist. If the API left several spoken
    /// actions in one string, the local splitter separates them.
    private func expand(_ items: [ClassifiedTaskDTO]) -> [ClassifiedTask] {
        items.flatMap { item -> [ClassifiedTask] in
            let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty,
                  let category = TaskCategory(rawValue: item.category),
                  let timing = TaskTiming(rawValue: item.timing) else { return [] }

            let remoteSteps = (item.subtasks ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !remoteSteps.isEmpty {
                let task = PopTask(text: text, category: category, timing: timing, userId: "")
                return [ClassifiedTask(task: task, subtasks: remoteSteps)]
            }

            let drafts = TaskSplitter.drafts(from: text)
            if drafts.isEmpty { return [] }
            if drafts.count == 1, drafts[0].subtasks.isEmpty {
                let task = PopTask(text: text, category: category, timing: timing, userId: "")
                return [ClassifiedTask(task: task, subtasks: [])]
            }

            return drafts.map { draft in
                let sameText = draft.text == text
                let lower = draft.text.lowercased()
                let task = PopTask(
                    text: draft.text,
                    category: sameText ? category : localCategory(lower),
                    timing: sameText ? timing : localTiming(lower),
                    userId: ""
                )
                return ClassifiedTask(task: task, subtasks: draft.subtasks)
            }
        }
    }

    // MARK: - Local fallback

    private func localClassify(transcript: String) -> [ClassifiedTask] {
        TaskSplitter.drafts(from: transcript).map { draft in
            let lower = draft.text.lowercased()
            let task = PopTask(
                text: draft.text,
                category: localCategory(lower),
                timing: localTiming(lower),
                userId: ""
            )
            return ClassifiedTask(task: task, subtasks: draft.subtasks)
        }
    }

    /// Timing detection — mirrors web LOCAL_TIMING_KW
    private func localTiming(_ lower: String) -> TaskTiming {
        let todayWords  = ["today", "tonight", "now", "asap", "urgent", "immediately",
                           "今日", "今夜", "今すぐ", "急ぎ", "本日"]
        let laterWords  = ["later", "someday", "eventually", "no rush", "future",
                           "あとで", "後で", "そのうち", "いつか", "急がない"]
        if todayWords.contains(where: { lower.contains($0) }) { return .today }
        if laterWords.contains(where: { lower.contains($0) }) { return .later }
        return .thisWeek
    }

    /// Category detection — mirrors web localDetectCat including email/recipient rule
    private func localCategory(_ lower: String) -> TaskCategory {
        let emailWords    = ["email", "mail"]
        let personalRecipients = ["mom", "mum", "mummy", "dad", "daddy", "papa", "mama", "son", "daughter",
                                  "kids", "child", "children", "husband", "wife", "partner", "grandma",
                                  "grandpa", "granny", "grandad", "baby", "mother", "father", "parents",
                                  "sibling", "brother", "sister", "family", "friend"]
        let hasEmail     = emailWords.contains(where: { lower.contains($0) })
        let hasRecipient = personalRecipients.contains(where: { lower.contains($0) })
        if hasEmail && hasRecipient { return .home }

        let workWords     = ["meeting", "email", "report", "client", "call", "project", "deadline",
                             "work", "office", "invoice", "proposal", "presentation", "boss", "budget",
                             "strategy", "review", "打ち合わせ", "メール", "クライアント", "締め切り"]
        let homeWords     = ["clean", "groceries", "laundry", "dishes", "cook", "repair", "grocery",
                             "home", "house", "garden", "trash", "bill", "rent", "delivery", "buy food",
                             "掃除", "買い物", "洗濯", "料理", "ゴミ", "家賃"]
        let personalWords = ["exercise", "run", "gym", "health", "doctor", "dentist", "read", "meditate",
                             "journal", "friend", "haircut", "yoga", "hobby", "travel", "learn",
                             "ジム", "医者", "歯医者", "ランニング", "読書"]

        if workWords.contains(where:     { lower.contains($0) }) { return .work }
        if homeWords.contains(where:     { lower.contains($0) }) { return .home }
        if personalWords.contains(where: { lower.contains($0) }) { return .personal }
        return .other
    }
}

/// One spoken task, plus steps that were actually said inside a single clause.
struct SplitDraft {
    var text: String
    var subtasks: [String]
}

/// Splits a transcript into parent tasks and, only when a single clause
/// contains several spoken actions, into subtasks.
///
/// Lists become separate parents: 「部屋を片付けて、洗濯物を干す」→ 2 parents.
/// A clause with no list punctuation keeps its wording and puts て-form
/// actions underneath it. Nothing the user did not say is added.
enum TaskSplitter {
    static func drafts(from transcript: String) -> [SplitDraft] {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let clauses = parentClauses(from: trimmed)
        if clauses.count >= 2 {
            return clauses.map { SplitDraft(text: $0, subtasks: []) }
        }

        let sentence = clauses.first ?? clean(trimmed)
        guard sentence.count > 1 else { return [] }

        let steps = verbSteps(in: sentence).map(clean).filter { $0.count > 1 }
        if steps.count >= 2 {
            return [SplitDraft(text: sentence, subtasks: steps)]
        }
        return [SplitDraft(text: sentence, subtasks: [])]
    }

    // MARK: - Parent clauses

    /// Sentence punctuation and list connectors each become their own parent.
    static func parentClauses(from transcript: String) -> [String] {
        var text = transcript.replacingOccurrences(of: "\r\n", with: "\n")
        // Keep timing words intact so 「あと」 does not eat 「あとで」.
        text = text.replacingOccurrences(of: "あとで", with: "\u{E000}")
        text = text.replacingOccurrences(of: "後で", with: "\u{E001}")

        // 「〜してから」「〜んでから」 stay on the left clause; 「から」 starts the next one.
        text = text.replacingOccurrences(
            of: "(?<=[てで])から",
            with: "\n",
            options: .regularExpression
        )
        let connectors = ["それから", "そのあと", "その後", "そして", "次に", "まず", "あと"]
        for connector in connectors {
            text = text.replacingOccurrences(of: connector, with: "\n")
        }
        text = text.replacingOccurrences(of: "\u{E000}", with: "あとで")
        text = text.replacingOccurrences(of: "\u{E001}", with: "後で")
        text = text.replacingOccurrences(
            of: "\\s+(?:and|then|also)\\s+",
            with: "\n",
            options: [.regularExpression, .caseInsensitive]
        )

        let separators = CharacterSet(charactersIn: "。．.！？!?；;\n、，,")
        return text
            .components(separatedBy: separators)
            .map(clean)
            .filter { $0.count > 1 }
    }

    // MARK: - Subtasks inside one clause

    /// Splits conjunctive て / で forms. Auxiliaries such as 「ておく」 stay one step.
    static func verbSteps(in sentence: String) -> [String] {
        let chars = Array(sentence)
        guard !chars.isEmpty else { return [] }

        let auxiliaries = [
            "しま", "おく", "いる", "いた", "ください", "下さい", "みる", "くる",
            "あげ", "もら", "おる", "くれ", "ある", "いく", "きる", "あげる",
            "もらう", "いう", "でき", "すぎ", "たい", "から", "ない", "ね", "よ"
        ]
        let badEndings = ["につい", "におい", "ように", "くらい", "ばかり"]
        let particles: Set<Character> = ["は", "が", "を", "に", "へ", "と", "も", "の", "ね", "よ", "わ", "か"]

        var parts: [String] = []
        var buf = ""

        for (index, ch) in chars.enumerated() {
            let tail = index + 1 < chars.count ? String(chars[(index + 1)...]) : ""
            let deVerb = ch == "で" && (buf.hasSuffix("い") || buf.hasSuffix("ん"))
            let isBoundary = ch == "て" || deVerb
            let leftOK = buf.count >= 4 || (buf.count >= 2 && buf.contains { "をにがはでへ".contains($0) })
            let blockedEnding = badEndings.contains { buf.hasSuffix($0) }
            let startsWithParticle = tail.first.map { particles.contains($0) } ?? true
            let blockedTail = startsWithParticle
                || auxiliaries.contains { tail.hasPrefix($0) }
                || tail.count < 2

            if isBoundary && leftOK && !blockedEnding && !blockedTail {
                let left = (buf + String(ch)).trimmingCharacters(in: .whitespacesAndNewlines)
                if left.count > 1 {
                    parts.append(left)
                }
                buf = ""
                continue
            }
            buf.append(ch)
        }

        let rest = buf.trimmingCharacters(in: .whitespacesAndNewlines)
        if rest.count > 1 {
            parts.append(rest)
        }
        return parts.count > 1 ? parts : []
    }

    static func clean(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let leading = ["そして", "それから", "そのあと", "その後", "次に", "まず", "また", "あと", "and ", "also ", "then ", "next "]
        var didStrip = true
        while didStrip {
            didStrip = false
            for prefix in leading {
                if prefix == "あと", text.hasPrefix("あとで") { continue }
                if prefix == "まず", text.hasPrefix("まずは") { continue }
                if text.lowercased().hasPrefix(prefix.lowercased()) {
                    text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                    didStrip = true
                }
            }
        }
        let trailing = CharacterSet(charactersIn: "。．.！？!?；;、，, ")
        while let scalar = text.unicodeScalars.last, trailing.contains(scalar) {
            text.unicodeScalars.removeLast()
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
