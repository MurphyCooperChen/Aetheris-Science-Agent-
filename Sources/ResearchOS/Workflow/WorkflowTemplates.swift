import Foundation

@MainActor
enum WorkflowTemplates {
    static func literatureReview(projectID: UUID, store: WorkflowStore) -> ResearchWorkflow {
        let registry = WorkflowNodeRegistry.shared
        let input = registry.definition(for: "project_input")!.makeNode(x: 40, y: 170)
        let papers = registry.definition(for: "read_papers")!.makeNode(x: 330, y: 80)
        let agent = registry.definition(for: "agent_analysis")!.makeNode(x: 630, y: 120)
        let output = registry.definition(for: "report_output")!.makeNode(x: 930, y: 120)
        let workflow = ResearchWorkflow(
            name: "文献证据综述",
            projectID: projectID,
            nodes: [input, papers, agent, output],
            edges: [
                WorkflowEdge(sourceNodeID: input.id, sourcePortID: "papers", targetNodeID: papers.id, targetPortID: "papers"),
                WorkflowEdge(sourceNodeID: papers.id, sourcePortID: "text", targetNodeID: agent.id, targetPortID: "documents"),
                WorkflowEdge(sourceNodeID: papers.id, sourcePortID: "citations", targetNodeID: agent.id, targetPortID: "citations"),
                WorkflowEdge(sourceNodeID: agent.id, sourcePortID: "report", targetNodeID: output.id, targetPortID: "report")
            ]
        )
        store.upsert(workflow)
        store.select(id: workflow.id)
        return workflow
    }

    static func dataQuality(projectID: UUID, store: WorkflowStore) -> ResearchWorkflow {
        let registry = WorkflowNodeRegistry.shared
        let input = registry.definition(for: "project_input")!.makeNode(x: 50, y: 150)
        let dataset = registry.definition(for: "read_dataset")!.makeNode(x: 350, y: 150)
        let output = registry.definition(for: "report_output")!.makeNode(x: 650, y: 150)
        let workflow = ResearchWorkflow(
            name: "实验数据质量检查",
            projectID: projectID,
            nodes: [input, dataset, output],
            edges: [
                WorkflowEdge(sourceNodeID: input.id, sourcePortID: "datasets", targetNodeID: dataset.id, targetPortID: "dataset"),
                WorkflowEdge(sourceNodeID: dataset.id, sourcePortID: "quality", targetNodeID: output.id, targetPortID: "report")
            ]
        )
        store.upsert(workflow)
        store.select(id: workflow.id)
        return workflow
    }
}
