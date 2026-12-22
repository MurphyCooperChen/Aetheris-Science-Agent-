import Foundation

struct InterruptImpact: Equatable, Identifiable {
    let id = UUID()
    var completedSteps: Int
    var totalSteps: Int
    var runningSteps: [String]
    var retainedArtifacts: [String]
    var executedCommands: [String]
    var canResume: Bool
    var resumeDetail: String?

    static func from(run: WorkflowRun, workflow: ResearchWorkflow?, canResume: Bool) -> Self {
        let states = run.nodeStates
        let completed = states.filter { $0.status == .succeeded }.count
        let running = states.filter { $0.status == .running || $0.status == .queued || $0.status == .awaitingApproval }
            .map { state in
                workflow?.nodes.first(where: { $0.id == state.nodeID })?.title ?? "执行节点"
            }
        let artifacts = states.flatMap { state in
            state.outputs.values.flatMap { value -> [String] in
                if case .fileRefs(let files) = value.payload {
                    return files.map(\.relativePath)
                }
                return []
            }
        }
        let commands = run.events.suffix(30).compactMap { event -> String? in
            guard event.kind.localizedCaseInsensitiveContains("command")
                || event.detail.localizedCaseInsensitiveContains("命令") else { return nil }
            return event.detail.isEmpty ? event.kind : event.detail
        }
        return Self(
            completedSteps: completed,
            totalSteps: workflow?.nodes.count ?? states.count,
            runningSteps: running,
            retainedArtifacts: Array(Set(artifacts)).sorted(),
            executedCommands: commands,
            canResume: canResume,
            resumeDetail: canResume
                ? "停止后保留检查点；下次从运行记录继续时，只复用版本与输入校验通过的成功输出。"
                : "当前运行没有可验证的续跑检查点；停止后保留文件，可从失败节点重新运行。"
        )
    }

    static func from(mission: ResearchMission, canResume: Bool = false, resumeDetail: String? = nil) -> Self {
        let completed = mission.tasks.filter { $0.status == .succeeded }.count
        let running = mission.tasks.filter { $0.status == .running || $0.status == .waiting }.map(\.title)
        return Self(
            completedSteps: completed,
            totalSteps: mission.tasks.count,
            runningSteps: running,
            retainedArtifacts: mission.artifacts.map(\.relativePath),
            executedCommands: mission.events.suffix(30).compactMap { event in
                guard event.kind.contains("command") || event.title.contains("命令") else { return nil }
                return event.detail
            },
            canResume: canResume,
            resumeDetail: resumeDetail
        )
    }
}

struct WorkflowStopConfirmation: Identifiable {
    let id = UUID()
    let impact: InterruptImpact
    let confirm: () -> Void
}

enum InterruptCleanupPolicy {
    /// Only explicitly marked temporary files may be cleaned. Reports, evidence,
    /// raw data, source documents, frozen artifacts and user edits are never
    /// inferred as disposable.
    static func removablePaths(from candidates: [String], protectedPaths: Set<String>) -> [String] {
        let protected = Set(protectedPaths.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "/")) })
        return candidates.filter { path in
            // Paths are mission-relative; an absolute path must never be
            // silently trimmed into a candidate relative to the task root.
            guard !path.hasPrefix("/"), !path.contains("\\") else { return false }
            let normalized = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !normalized.isEmpty,
                  !normalized.hasPrefix(".") || normalized.hasPrefix(".tmp/"),
                  !normalized.contains("../"),
                  !normalized.hasPrefix("../"),
                  !protected.contains(normalized) else { return false }
            let name = URL(fileURLWithPath: normalized).lastPathComponent.lowercased()
            let temporaryDirectory = normalized.hasPrefix("tmp/") || normalized.hasPrefix(".tmp/")
            let temporaryName = name.hasSuffix(".tmp") || name.hasSuffix(".temp") || name.hasSuffix(".lock")
            return temporaryDirectory && temporaryName
        }
    }
}
