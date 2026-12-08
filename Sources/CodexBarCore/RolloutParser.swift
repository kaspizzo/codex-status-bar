import Foundation

public final class RolloutParser {
    public init() {}

    public func parse(fileURL: URL) -> ParsedRollout {
        guard let contents = try? String(contentsOf: fileURL, encoding: .utf8) else {
            return ParsedRollout(
                path: fileURL.path,
                latestEventAt: nil,
                latestTaskStartedAt: nil,
                latestTaskCompletedAt: nil,
                latestStatusLabel: nil,
                usage: nil
            )
        }

        return parse(lines: contents.split(separator: "\n", omittingEmptySubsequences: false).map(String.init), path: fileURL.path)
    }

    struct State {
        var latestEventAt: Date?
        var latestTaskStartedAt: Date?
        var latestTaskCompletedAt: Date?
        var latestStatusLabel: String?
        var latestToolLabel: String?
        var latestUsage: UsageSnapshot?
        var metadata: SessionMetadata?
        var importedSessionIDs: Set<String> = []
        var forkedFromID: String?
        var hasOpenTask = false
        var didCompleteLastTask = false
        var lastSuccessfulCompletionAt: Date?

        func parsed(path: String) -> ParsedRollout {
            return ParsedRollout(
                path: path,
                latestEventAt: latestEventAt,
                latestTaskStartedAt: latestTaskStartedAt,
                latestTaskCompletedAt: latestTaskCompletedAt,
                latestStatusLabel: latestStatusLabel,
                usage: latestUsage,
                metadata: metadata,
                relatedSessionIDs: forkedFromID == nil ? importedSessionIDs : [],
                forkedFromID: forkedFromID,
                hasOpenTask: hasOpenTask,
                didCompleteLastTask: didCompleteLastTask,
                lastSuccessfulCompletionAt: lastSuccessfulCompletionAt
            )
        }
    }

    public func parse(lines: [String], path: String = "") -> ParsedRollout {
        var state = State()
        for line in lines where !line.isEmpty {
            append(Data(line.utf8), to: &state)
        }
        return state.parsed(path: path)
    }

    func append(_ line: Data, to state: inout State) {
        guard let root = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            return
        }

        let timestamp = DateParsing.parseISO8601(root["timestamp"] as? String)
        if let timestamp, state.latestEventAt.map({ timestamp > $0 }) ?? true {
            state.latestEventAt = timestamp
        }

        let type = root["type"] as? String
        let payload = root["payload"] as? [String: Any] ?? [:]

        if type == "session_meta" {
            let parsedMetadata = parseSessionMetadata(from: payload, rootTimestamp: timestamp)
            if let parsedForkedFromID = parsedMetadata.forkedFromID?.nilIfEmpty,
               parsedForkedFromID != parsedMetadata.id {
                state.forkedFromID = parsedForkedFromID
            }

            if state.metadata == nil || state.metadata?.id?.nilIfEmpty == nil {
                state.metadata = parsedMetadata
            } else if let id = parsedMetadata.id?.nilIfEmpty, id != state.metadata?.id {
                state.importedSessionIDs.insert(id)
            }
        } else if type == "compacted" {
            if state.hasOpenTask {
                state.latestStatusLabel = "Compacting context"
            }
        } else if type == "event_msg" {
            let payloadType = payload["type"] as? String
            switch payloadType {
            case "task_started":
                state.latestTaskStartedAt = Self.lifecycleDate(payload["started_at"], fallback: timestamp)
                state.hasOpenTask = true
                state.didCompleteLastTask = false
                state.latestStatusLabel = "Thinking..."
                state.latestToolLabel = nil
            case "task_complete":
                state.latestTaskCompletedAt = Self.lifecycleDate(payload["completed_at"], fallback: timestamp)
                state.lastSuccessfulCompletionAt = state.latestTaskCompletedAt ?? state.lastSuccessfulCompletionAt
                state.hasOpenTask = false
                state.didCompleteLastTask = true
                state.latestStatusLabel = nil
                state.latestToolLabel = nil
            case "turn_aborted":
                state.latestTaskCompletedAt = Self.lifecycleDate(payload["completed_at"], fallback: timestamp)
                state.hasOpenTask = false
                state.didCompleteLastTask = false
                state.latestStatusLabel = nil
                state.latestToolLabel = nil
            case "token_count":
                if let timestamp, let usage = parseUsage(from: payload, capturedAt: timestamp) {
                    state.latestUsage = usage
                }
            case "agent_message":
                if state.hasOpenTask {
                    state.latestStatusLabel = "Writing update"
                }
            case "context_compacted":
                if state.hasOpenTask {
                    state.latestStatusLabel = "Compacting context"
                }
            case "agent_reasoning":
                if state.hasOpenTask {
                    state.latestStatusLabel = "Reasoning"
                }
            case "thread_goal_updated":
                if state.hasOpenTask {
                    state.latestToolLabel = "Updating goal"
                    state.latestStatusLabel = "Updating goal"
                }
            case "thread_settings_applied":
                if state.hasOpenTask {
                    state.latestToolLabel = "Applying settings"
                    state.latestStatusLabel = "Applying settings"
                }
            case "thread_rolled_back":
                if state.hasOpenTask {
                    state.latestToolLabel = "Rolling back"
                    state.latestStatusLabel = "Rolling back"
                }
            case "image_generation_end":
                if state.hasOpenTask {
                    state.latestStatusLabel = StatusLabelMapper.reviewLabel(after: "Creating image")
                }
            case "patch_apply_end":
                if state.hasOpenTask {
                    state.latestToolLabel = "Editing"
                    state.latestStatusLabel = "Editing"
                }
            case "web_search_end":
                if state.hasOpenTask {
                    state.latestStatusLabel = StatusLabelMapper.reviewLabel(after: "Searching web")
                }
            case "mcp_tool_call_start", "mcp_tool_call_end":
                if state.hasOpenTask {
                    let invocation = payload["invocation"] as? [String: Any]
                    let label = StatusLabelMapper.label(
                        forMCPServer: invocation?["server"] as? String,
                        toolName: invocation?["tool"] as? String
                    )
                    state.latestToolLabel = label
                    state.latestStatusLabel = payloadType == "mcp_tool_call_start"
                        ? label
                        : StatusLabelMapper.reviewLabel(after: label)
                }
            default:
                break
            }
        } else if type == "response_item" {
            let payloadType = payload["type"] as? String
            switch payloadType {
            case "reasoning":
                if state.hasOpenTask {
                    state.latestStatusLabel = "Reasoning"
                }
            case "message":
                if state.hasOpenTask {
                    state.latestStatusLabel = "Writing update"
                }
            case "function_call", "custom_tool_call":
                if state.hasOpenTask {
                    let label = StatusLabelMapper.label(forToolName: payload["name"] as? String)
                    state.latestToolLabel = label
                    state.latestStatusLabel = Self.requiresApproval(arguments: payload["arguments"])
                        ? "Waiting for approval"
                        : label
                }
            case "function_call_output", "custom_tool_call_output":
                if state.hasOpenTask {
                    state.latestStatusLabel = StatusLabelMapper.reviewLabel(after: state.latestToolLabel)
                }
            case "image_generation_call":
                if state.hasOpenTask {
                    state.latestToolLabel = "Creating image"
                    state.latestStatusLabel = "Creating image"
                }
            case "web_search_call":
                if state.hasOpenTask {
                    state.latestToolLabel = "Searching web"
                    state.latestStatusLabel = "Searching web"
                }
            case "tool_search_call":
                if state.hasOpenTask {
                    state.latestToolLabel = "Searching tools"
                    state.latestStatusLabel = "Searching tools"
                }
            case "tool_search_output":
                if state.hasOpenTask {
                    state.latestStatusLabel = StatusLabelMapper.reviewLabel(after: state.latestToolLabel)
                }
            default:
                break
            }
        }
    }

    private static func lifecycleDate(_ value: Any?, fallback: Date?) -> Date? {
        doubleValue(value).map(Date.init(timeIntervalSince1970:)) ?? fallback
    }

    private static func requiresApproval(arguments value: Any?) -> Bool {
        let arguments: [String: Any]?
        if let value = value as? [String: Any] {
            arguments = value
        } else if let value = value as? String,
                  let data = value.data(using: .utf8),
                  let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            arguments = parsed
        } else {
            arguments = nil
        }

        return arguments?["sandbox_permissions"] as? String == "require_escalated"
    }

    private func parseSessionMetadata(from payload: [String: Any], rootTimestamp: Date?) -> SessionMetadata {
        let timestamp = DateParsing.parseISO8601(payload["timestamp"] as? String) ?? rootTimestamp
        let id = (payload["id"] as? String)?.nilIfEmpty ?? (payload["session_id"] as? String)?.nilIfEmpty
        let source = payload["source"] as? String
            ?? ((payload["source"] as? [String: Any])?["subagent"] != nil ? "subagent" : nil)

        return SessionMetadata(
            id: id,
            cwd: payload["cwd"] as? String ?? "",
            originator: payload["originator"] as? String,
            source: source,
            threadSource: payload["thread_source"] as? String,
            forkedFromID: payload["forked_from_id"] as? String,
            createdAt: timestamp
        )
    }

    private func parseUsage(from payload: [String: Any], capturedAt: Date) -> UsageSnapshot? {
        guard let rateLimits = payload["rate_limits"] as? [String: Any] ?? payload["rateLimits"] as? [String: Any] else {
            return nil
        }

        var primary: UsageWindow?
        var secondary: UsageWindow?
        let windowPayloads: [([String: Any]?, String)] = [
            (rateLimits["primary"] as? [String: Any], "5h"),
            (rateLimits["secondary"] as? [String: Any], "week"),
        ]

        for (value, fallbackLabel) in windowPayloads {
            guard let value else { continue }
            let windowMinutes = intValue(value["window_minutes"] ?? value["windowDurationMins"])
            let label: String
            switch windowMinutes {
            case 300:
                label = "5h"
            case 10_080:
                label = "week"
            default:
                label = fallbackLabel
            }

            guard let window = parseWindow(value, label: label) else { continue }
            if label == "week" {
                secondary = window
            } else {
                primary = window
            }
        }

        guard primary != nil || secondary != nil else {
            return nil
        }

        let planType = rateLimits["plan_type"] as? String ?? rateLimits["planType"] as? String
        return UsageSnapshot(primary: primary, secondary: secondary, planType: planType, capturedAt: capturedAt)
    }

    private func parseWindow(_ value: [String: Any], label: String) -> UsageWindow? {
        guard let usedPercent = doubleValue(value["used_percent"] ?? value["usedPercent"]) else {
            return nil
        }

        let windowMinutes = intValue(value["window_minutes"] ?? value["windowDurationMins"])
        let resetsAtSeconds = doubleValue(value["resets_at"] ?? value["resetsAt"])
        let resetsAt = resetsAtSeconds.map(Date.init(timeIntervalSince1970:))
        return UsageWindow(label: label, usedPercent: usedPercent, windowMinutes: windowMinutes, resetsAt: resetsAt)
    }
}

func doubleValue(_ value: Any?) -> Double? {
    switch value {
    case let value as Double:
        return value
    case let value as Float:
        return Double(value)
    case let value as Int:
        return Double(value)
    case let value as Int64:
        return Double(value)
    case let value as NSNumber:
        return value.doubleValue
    case let value as String:
        return Double(value)
    default:
        return nil
    }
}

func intValue(_ value: Any?) -> Int? {
    switch value {
    case let value as Int:
        return value
    case let value as Int64:
        return Int(value)
    case let value as NSNumber:
        return value.intValue
    case let value as String:
        return Int(value)
    default:
        return nil
    }
}
