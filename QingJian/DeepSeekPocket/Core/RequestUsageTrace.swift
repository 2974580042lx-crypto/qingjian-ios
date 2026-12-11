import Foundation

/// Counts only. The final wire payload and transient source strings are never saved.
enum RequestUsageTrace {
    static let enabledKey = "sermo.debug.requestUsage.enabled"
    private static let storageKey = "sermo.debug.requestUsage.rows.v1"
    private static let lock = NSLock()
    @TaskLocal static var projectSources: [String] = []
    @TaskLocal static var answerID: UUID?
    static var enabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    struct Row: Codable, Identifiable {
        let id: UUID
        let answerID: UUID?
        let date: Date
        let model: String
        let bytes: [String: Int]
        let images: Int
        let opaqueBytes: Int
        var usage: TokenUsage?
        var summary: String {
            let parts = bytes.keys.sorted().map { key in
                let n = bytes[key] ?? 0
                return "\(key) ≈\((n + 2) / 3) (\(n) B)"
            }.joined(separator: "，")
            let hit = usage.flatMap { $0.cacheReported ? String($0.cachedTokens) : nil } ?? "未报告"
            return "\(date.formatted(date: .abbreviated, time: .standard))  \(model)  请求 \(id.uuidString.prefix(8))"
                + (answerID.map { "  回答 " + String($0.uuidString.prefix(8)) } ?? "")
                + "\n" + parts + "\n图片 \(images) 张，不透明数据 \(opaqueBytes) B；服务端输入 \(usage.map { String($0.promptTokens) } ?? "未报告")，命中 \(hit)"
        }
    }

    static func measure(_ body: [String: Any], sources: [String]) -> Row {
        var bytes = ["系统提示": 0, "项目资料": 0, "历史消息": 0, "当前输入": 0,
                     "工具结果": 0, "工具定义": 0, "工具调用": 0, "推理文本": 0]
        var images = 0, opaque = 0
        // Match complete fragments only and count at most once per occurrence.
        func text(_ string: String, as category: String) {
            var remaining = string
            if category == "系统提示" || category == "当前输入" {
                for source in sources where !source.isEmpty {
                    if let range = remaining.range(of: source) {
                        bytes["项目资料", default: 0] += remaining[range].utf8.count
                        remaining.removeSubrange(range)
                    }
                }
            }
            bytes[category, default: 0] += remaining.utf8.count
        }
        func jsonSize(_ value: Any?) -> Int {
            guard let value, JSONSerialization.isValidJSONObject(value) else { return 0 }
            return (try? JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes]).count) ?? 0
        }
        if let instructions = body["instructions"] as? String { text(instructions, as: "系统提示") }
        bytes["工具定义"] = jsonSize(body["tools"])
        let items = (body["messages"] ?? body["input"]) as? [[String: Any]] ?? []
        let newest = items.lastIndex { $0["role"] as? String == "user" }
        for (i, item) in items.enumerated() {
            let role = item["role"] as? String
            switch item["type"] as? String {
            case "function_call_output":
                text(item["output"] as? String ?? "", as: "工具结果"); continue
            case "function_call":
                bytes["工具调用", default: 0] += jsonSize(item); continue
            case "reasoning":
                opaque += (item["encrypted_content"] as? String)?.utf8.count ?? 0
                bytes["推理文本", default: 0] += jsonSize(item["summary"]); continue
            default: break
            }
            let category = role == "system" || role == "developer" ? "系统提示"
                : role == "tool" ? "工具结果" : i == newest ? "当前输入" : "历史消息"
            if let content = item["content"] as? String { text(content, as: category) }
            for block in item["content"] as? [[String: Any]] ?? [] {
                if let value = block["text"] as? String { text(value, as: category) }
                if ["image_url", "input_image"].contains(block["type"] as? String ?? "") { images += 1 }
            }
            bytes["工具调用", default: 0] += jsonSize(item["tool_calls"])
            bytes["推理文本", default: 0] += (item["reasoning_content"] as? String)?.utf8.count ?? 0
        }
        return Row(id: UUID(), answerID: answerID, date: Date(), model: body["model"] as? String ?? "未知模型",
                   bytes: bytes, images: images, opaqueBytes: opaque)
    }

    private static func read() -> [Row] {
        guard let data = UserDefaults.standard.data(forKey: storageKey) else { return [] }
        return (try? JSONDecoder().decode([Row].self, from: data)) ?? []
    }
    static func rows() -> [Row] {
        lock.lock(); defer { lock.unlock() }
        return read()
    }
    static func clear() {
        lock.lock(); defer { lock.unlock() }
        UserDefaults.standard.removeObject(forKey: storageKey)
    }
    private static func update(_ edit: (inout [Row]) -> Void) {
        lock.lock(); defer { lock.unlock() }
        var entries = read()
        edit(&entries)
        if let data = try? JSONEncoder().encode(Array(entries.suffix(64))) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    /// Called after provider-specific conversion, individually for each retry/tool hop.
    static func observing(_ data: @autoclosure () -> Data?,
                          _ forward: @escaping @MainActor (StreamEvent) -> Void) -> @MainActor (StreamEvent) -> Void {
        guard enabled, let data = data(),
              let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return forward }
        let row = measure(body, sources: projectSources)
        update { $0.append(row) }
        return { event in
            if let usage = event.usage {
                update { rows in
                    if let i = rows.firstIndex(where: { $0.id == row.id }) { rows[i].usage = usage }
                }
            }
            forward(event)
        }
    }
}
