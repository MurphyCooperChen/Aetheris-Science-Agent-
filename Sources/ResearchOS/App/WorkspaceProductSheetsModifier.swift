import SwiftUI

/// Keeps the already-large workspace body below the Swift type-checker limit.
/// The host is a value containing @State wrappers; passing it into a modifier
/// does not copy observable stores, only the view's state references.
struct WorkspaceProductSheetsModifier: ViewModifier {
    @Environment(WorkspaceStore.self) private var store
    let host: CodexWorkspaceView

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: host.$showingSearch) {
                GlobalSearchView(
                    results: host.searchResults,
                    query: host.globalSearchQuery,
                    searching: host.searchInFlight,
                    onQueryChange: { host.globalSearchQuery = $0 },
                    onSelect: host.openGlobalSearchResult,
                    onCancel: { host.showingSearch = false }
                )
            }
            .sheet(item: host.$missionInterrupt) { impact in
                InterruptSheet(
                    title: "停止当前研究任务？",
                    impact: impact,
                    onCancel: { host.missionInterrupt = nil },
                    onStop: {
                        host.missionInterrupt = nil
                        host.missionRunner?.stop()
                    }
                )
            }
            .sheet(item: host.$missionStartRequest) { request in
                MissionStartConfirmationSheet(
                    request: request,
                    projectName: host.selectedProject?.name ?? "未选择项目",
                    paperTitle: request.paperNodeID == nil
                        ? nil
                        : host.paperStore?.paper(id: host.selectedPaperID)?.title,
                    onConfirm: { executeCode in
                        host.confirmMissionStart(request, executeCode: executeCode)
                    },
                    onCancel: { host.missionStartRequest = nil }
                )
            }
            .sheet(isPresented: host.$showingAgentBrowser) {
                VStack(spacing: 0) {
                    HStack {
                        Text("任务浏览器")
                            .font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Button("完成") { host.showingAgentBrowser = false }
                            .keyboardShortcut(.cancelAction)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 42)
                    Divider()
                    if let runtime = host.runtime {
                        MissionBrowserView(
                            directory: store.supportDirectory,
                            controller: runtime.browserController,
                            missionID: nil,
                            onResolveApproval: { request, approved, dangerousConfirmed, scope in
                                var userInfo: [String: Any] = [
                                    "approvalID": request.id,
                                    "approved": approved,
                                    "dangerousConfirmed": dangerousConfirmed
                                ]
                                if request.supportsRemembering {
                                    userInfo["rememberScope"] = scope.rawValue
                                }
                                NotificationCenter.default.post(
                                    name: .researchOSResolveBrowserApproval,
                                    object: nil,
                                    userInfo: userInfo
                                )
                            }
                        )
                    } else {
                        Text("请先打开一个对话，再使用浏览器。")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(width: 980, height: 700)
            }
            .onReceive(NotificationCenter.default.publisher(for: .researchOSShowAgentBrowser)) { _ in
                // 有 Mission 时沿用右侧面板；普通对话弹出独立浏览器。
                if host.currentMission != nil {
                    host.missionPanelTab = .browser
                    host.missionPanelExpanded = true
                } else {
                    host.showingAgentBrowser = true
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .researchOSBrowserDidRequestApproval)) { _ in
                guard host.currentMission == nil else { return }
                host.showingAgentBrowser = true
            }
            .sheet(isPresented: host.$showingRoadmap) {
                CapabilityRoadmapView()
            }
            .sheet(item: host.$artifactVersionRequest) { request in
                host.artifactVersionsSheet(for: request)
            }
            .sheet(item: host.$workflowStopConfirmation) { confirmation in
                // WorkflowExecution.cancel() keeps checkpoints, completed
                // nodes and written files, so a single "stop" action covers
                // both semantics — do not render two identical buttons.
                InterruptSheet(
                    title: "停止当前工作流？",
                    impact: confirmation.impact,
                    onCancel: { host.workflowStopConfirmation = nil },
                    onStop: {
                        confirmation.confirm()
                        host.workflowStopConfirmation = nil
                    },
                    onResume: nil
                )
            }
            .onChange(of: host.globalSearchQuery) { _, query in
                host.globalSearchDidChange(query)
            }
            .onChange(of: host.showingSearch) { _, visible in
                host.globalSearchVisibilityDidChange(visible)
            }
            .onReceive(NotificationCenter.default.publisher(for: .researchOSShowGlobalSearch)) { _ in
                // ⌘F：聚焦全局搜索（对话/任务/论文/工作流/产物/文件六类）。
                host.globalSearchQuery = ""
                host.searchResults = []
                host.searchInFlight = false
                host.showingSearch = true
            }
            .onChange(of: host.missionStore?.missions) { _, missions in
                // 新 Mission 规划完成并生成 workflowID 后，自动打开对应画布，
                // 让"任务拆分→流程"直接可见；只处理一次，不打断后续手动切换。
                guard let pending = host.pendingAutoOpenCanvasMissionID,
                      let mission = missions?.first(where: { $0.id == pending }),
                      let workflowID = mission.workflowID,
                      let workflow = host.workflowStore.snapshot.workflows.first(where: { $0.id == workflowID })
                else { return }
                host.pendingAutoOpenCanvasMissionID = nil
                host.activeWorkflow = workflow
                host.runtime?.activeWorkflowID = workflow.id
                host.showingFileBrowser = false
                host.showingPaperWorkspace = false
                host.mainMode = .canvas
            }
    }
}
