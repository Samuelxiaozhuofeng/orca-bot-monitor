import Foundation

/// 调用 Gemini Decisions API 失败时的错误（不吞错，不包含 API 钥匙）。
public enum SmartFilterError: Error, LocalizedError, Equatable, Sendable {
    case missingAPIKey
    case timedOut
    case httpError(status: Int, message: String)
    case invalidResponse(String)
    case networkError(String)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "还没有设置 Gemini 钥匙"
        case .timedOut:
            return "判定超时（超过 \(Int(SmartFilterPolicy.timeout)) 秒）"
        case .httpError(let status, let message):
            return message.isEmpty ? "接口返回 HTTP \(status)" : "HTTP \(status)：\(message)"
        case .invalidResponse(let reason):
            return "返回格式异常：\(reason)"
        case .networkError(let reason):
            return "网络错误：\(reason)"
        }
    }
}

/// 分类客户端协议（便于单测注入假实现，不碰真实网络）。
public protocol SmartFilterClassifying: Sendable {
    func classify(_ input: SmartFilterInput, apiKey: String) async throws -> SmartFilterVerdict
}

/// Google Gemini Decisions API（`gemini-decision-1`）原生 URLSession 客户端。
/// 遵循官方文档 `POST https://generativelanguage.googleapis.com/v1beta/decisions`。
public final class GeminiDecisionClient: SmartFilterClassifying, Sendable {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public static let questionKey = "notify_category"
    public static let instructions = "用户正在管理多个 AI 机器人。下面是一位机器人发来的最新未读回复。请根据机器人的最新回复内容（可结合对话标题和触发来信作为上下文），判断这条回复属于哪一类，用来决定是否需要推送通知打扰主人。"

    private let endpoint: URL
    private let timeout: TimeInterval
    private let transport: Transport

    public init(endpoint: URL = SmartFilterPolicy.endpoint,
                timeout: TimeInterval = SmartFilterPolicy.timeout,
                transport: Transport? = nil) {
        self.endpoint = endpoint
        self.timeout = timeout
        if let transport {
            self.transport = transport
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = timeout
            config.timeoutIntervalForResource = timeout
            config.waitsForConnectivity = false
            let session = URLSession(configuration: config)
            self.transport = { req in try await session.data(for: req) }
        }
    }

    public func classify(_ input: SmartFilterInput, apiKey: String) async throws -> SmartFilterVerdict {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { throw SmartFilterError.missingAPIKey }

        let req = try Self.buildRequest(input: input, apiKey: trimmedKey, endpoint: endpoint, timeout: timeout)
        let started = Date()
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport(req)
        } catch let err as URLError where err.code == .timedOut {
            throw SmartFilterError.timedOut
        } catch let err as SmartFilterError {
            throw err
        } catch {
            throw SmartFilterError.networkError(error.localizedDescription)
        }
        let elapsed = Date().timeIntervalSince(started)
        return try Self.parseResponse(data: data, response: response, elapsed: elapsed)
    }

    /// 构造符合 Gemini Decisions API 官方 REST 规范的请求体。
    public static func buildRequest(input: SmartFilterInput, apiKey: String,
                                    endpoint: URL = SmartFilterPolicy.endpoint,
                                    timeout: TimeInterval = SmartFilterPolicy.timeout) throws -> URLRequest {
        var criteria: [String: String] = [:]
        for c in SmartFilterCategory.allCases {
            criteria[c.rawValue] = c.criteriaDescription
        }
        let body: [String: Any] = [
            "model": SmartFilterPolicy.model,
            "input": input.formattedInput,
            "questions": [
                Self.questionKey: [
                    "type": "choice",
                    "instructions": Self.instructions,
                    "criteria": criteria,
                ]
            ],
        ]
        let payload = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        var req = URLRequest(url: endpoint, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        req.httpBody = payload
        return req
    }

    /// 解析 Gemini Decisions API 的响应。
    public static func parseResponse(data: Data, response: URLResponse, elapsed: TimeInterval = 0) throws -> SmartFilterVerdict {
        guard let http = response as? HTTPURLResponse else {
            throw SmartFilterError.invalidResponse("不是 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw SmartFilterError.httpError(status: http.statusCode, message: extractErrorMessage(from: data))
        }
        let rawObj: Any
        do {
            rawObj = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw SmartFilterError.invalidResponse("JSON 无法解析")
        }
        guard let root = rawObj as? [String: Any],
              let answers = root["answers"] as? [String: Any],
              let answer = answers[Self.questionKey] as? [String: Any] else {
            throw SmartFilterError.invalidResponse("缺少 answers.\(Self.questionKey)")
        }
        guard let choiceRaw = answer["choice"] as? String else {
            throw SmartFilterError.invalidResponse("缺少 choice 字段")
        }
        guard let category = SmartFilterCategory(rawValue: choiceRaw) else {
            throw SmartFilterError.invalidResponse("未知类别 \(choiceRaw)")
        }
        guard let confidence = (answer["confidence"] as? NSNumber)?.doubleValue else {
            throw SmartFilterError.invalidResponse("缺少 confidence 字段")
        }
        return SmartFilterVerdict(category: category, confidence: confidence, elapsed: elapsed)
    }

    private static func extractErrorMessage(from data: Data) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = obj["error"] as? [String: Any],
           let msg = err["message"] as? String, !msg.isEmpty {
            return msg
        }
        if let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            return String(text.prefix(200))
        }
        return ""
    }
}
