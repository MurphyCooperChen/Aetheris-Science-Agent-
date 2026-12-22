import SwiftUI
import Observation

@MainActor
@Observable
final class WorkflowCanvasViewModel {
    var workflow: ResearchWorkflow
    var selectedNodeIDs: Set<UUID> = []
    var selectedEdgeID: UUID?
    var scale: Double = 0.85
    var offset: CGSize = .zero
    var connecting: ConnectionDraft?
    var connectionHoverPort: (nodeID: UUID, portID: String)?
    var connectionHoverValid = false
    var lastIssue: WorkflowValidationIssue?
    var isReadOnly = false
    private(set) var isDraggingNodes = false
    private var movementStart: [UUID: (x: Double, y: Double)] = [:]

    private let store: WorkflowStore
    private let registry: WorkflowNodeRegistry
    private var undoStack: [ResearchWorkflow] = []
    private var redoStack: [ResearchWorkflow] = []
    private var saveWorkItem: DispatchWorkItem?
    private var viewportFinishWorkItem: DispatchWorkItem?

    init(workflow: ResearchWorkflow, store: WorkflowStore, registry: WorkflowNodeRegistry = .shared) {
        self.workflow = workflow
        self.store = store
        self.registry = registry
        scale = workflow.viewport.scale
        offset = CGSize(width: workflow.viewport.offsetX, height: workflow.viewport.offsetY)
    }

    var selectedNode: WorkflowNode? {
        guard selectedNodeIDs.count == 1, let id = selectedNodeIDs.first else { return nil }
        return workflow.node(id)
    }

    var nodeDefinitions: [WorkflowNodeDefinition] {
        registry.definitions
    }

    func definition(for node: WorkflowNode) -> WorkflowNodeDefinition? {
        registry.definition(for: node.kind)
    }

    func select(nodeID: UUID?, additive: Bool = false) {
        guard let nodeID else {
            selectedNodeIDs.removeAll()
            selectedEdgeID = nil
            return
        }
        selectedEdgeID = nil
        if additive {
            if selectedNodeIDs.contains(nodeID) {
                selectedNodeIDs.remove(nodeID)
            } else {
                selectedNodeIDs.insert(nodeID)
            }
        } else {
            selectedNodeIDs = [nodeID]
        }
    }

    func moveSelected(by translation: CGSize) {
        guard !isReadOnly, !selectedNodeIDs.isEmpty else { return }
        for index in workflow.nodes.indices where selectedNodeIDs.contains(workflow.nodes[index].id) {
            workflow.nodes[index].x += Double(translation.width)
            workflow.nodes[index].y += Double(translation.height)
        }
    }

    func nudgeSelected(byScreenTranslation translation: CGSize, checkpointBeforeMove: Bool) {
        guard !selectedNodeIDs.isEmpty else { return }
        if checkpointBeforeMove { checkpoint() }
        moveSelected(by: CGSize(width: translation.width / scale, height: translation.height / scale))
        scheduleSave()
    }

    func beginNodeMovement() {
        guard !isReadOnly, !isDraggingNodes else { return }
        checkpoint()
        movementStart = workflow.nodes
            .filter { selectedNodeIDs.contains($0.id) }
            .reduce(into: [:]) { $0[$1.id] = ($1.x, $1.y) }
        isDraggingNodes = true
    }

    func moveNodesAbsolute(translation: CGSize) {
        guard isDraggingNodes else { return }
        for index in workflow.nodes.indices {
            guard let start = movementStart[workflow.nodes[index].id] else { continue }
            workflow.nodes[index].x = start.x + Double(translation.width / scale)
            workflow.nodes[index].y = start.y + Double(translation.height / scale)
        }
    }

    func endNodeMovement() {
        guard isDraggingNodes else { return }
        isDraggingNodes = false
        movementStart.removeAll()
        scheduleSave(immediately: true)
    }

    /// - Parameter point: Coordinates in the canvas's scaled, offset coordinate space.
    func addNode(kind: String, at point: CGPoint) {
        guard !isReadOnly, let definition = registry.definition(for: kind) else { return }
        checkpoint()
        let node = placeWithoutOverlap(definition.makeNode(x: Double(point.x), y: Double(point.y)))
        workflow.nodes.append(node)
        selectedNodeIDs = [node.id]
        selectedEdgeID = nil
        scheduleSave(immediately: true)
    }

    /// Shifts a newly added node diagonally until its footprint no longer
    /// covers an existing node, so ports are never born hidden underneath
    /// another card.
    private func placeWithoutOverlap(_ node: WorkflowNode) -> WorkflowNode {
        guard !workflow.nodes.isEmpty else { return node }
        var candidate = node
        func intersectsAny() -> Bool {
            let candidateHeight = Self.estimatedHeight(candidate)
            return workflow.nodes.contains { other in
                let otherHeight = Self.estimatedHeight(other)
                return candidate.x < other.x + other.width + 16
                    && candidate.x + candidate.width + 16 > other.x
                    && candidate.y < other.y + otherHeight + 16
                    && candidate.y + candidateHeight + 16 > other.y
            }
        }
        var attempts = 0
        while intersectsAny(), attempts < 400 {
            candidate.x += 28
            candidate.y += 28
            attempts += 1
        }
        return candidate
    }

    var currentViewport: WorkflowViewport {
        WorkflowViewport(scale: scale, offsetX: Double(offset.width), offsetY: Double(offset.height))
    }

    /// Adds a step in the simplified "flow" mental model and wires it to the
    /// currently selected step when compatible ports exist. Returns the new
    /// node id; callers decide whether to fit the viewport.
    @discardableResult
    func addFlowStep(kind: String) -> UUID? {
        guard !isReadOnly, let definition = registry.definition(for: kind), definition.isAvailable else { return nil }
        checkpoint()
        let previous = selectedNode ?? workflow.nodes.last
        let nextY: Double
        if let previous {
            nextY = previous.y + Self.estimatedHeight(previous) + 70
        } else {
            nextY = 80
        }
        var node = definition.makeNode(x: 80, y: nextY)
        node.isCollapsed = true
        workflow.nodes.append(node)
        selectedNodeIDs = [node.id]
        selectedEdgeID = nil

        if let previous {
            autoConnect(from: previous, to: node)
        }
        scheduleSave(immediately: true)
        return node.id
    }

    /// Best-effort sequential wiring for the simplified flow. Only connects
    /// when `WorkflowGraph.canConnect` accepts the pair, so type rules and
    /// cycle protection stay authoritative. Port matching is deliberately
    /// conservative: task-instruction/control inputs are never auto-wired.
    private func autoConnect(from source: WorkflowNode, to target: WorkflowNode) {
        let blockedInputs: Set<String> = ["instruction", "when", "query", "smiles", "prompt", "value"]
        let semanticPairs: [String: String] = [
            "text": "documents",
            "report": "documents",
            "quality": "report",
            "table": "tables",
            "files": "attachments",
            "papers": "paper_refs"
        ]
        var usedInputs = Set<String>()
        var connected = 0
        for output in source.outputs {
            for input in target.inputs where !blockedInputs.contains(input.id) && !usedInputs.contains(input.id) {
                guard WorkflowGraph.canConnect(
                    source: source, sourcePortID: output.id,
                    target: target, targetPortID: input.id,
                    workflow: workflow
                ) == nil else { continue }
                let exact = output.id == input.id
                let semantic = semanticPairs[output.id] == input.id
                guard exact || semantic else { continue }
                workflow.edges.append(WorkflowEdge(
                    sourceNodeID: source.id,
                    sourcePortID: output.id,
                    targetNodeID: target.id,
                    targetPortID: input.id
                ))
                usedInputs.insert(input.id)
                connected += 1
                break
            }
            if connected >= 3 { break }
        }
        if connected > 0 { lastIssue = nil }
    }

    /// 纵向流式布局：按依赖层级从上到下排列，同层节点横向并排。
    /// 与既有 `autoLayout`（从左到右）并存，供"步骤流"模式一键整理。
    func flowLayout() {
        guard workflow.nodes.count >= 2 else { return }
        checkpoint()
        let nodes = workflow.nodes
        let edges = workflow.edges
        var indegree = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, 0) })
        var children: [UUID: [UUID]] = [:]
        for edge in edges {
            guard indegree[edge.targetNodeID] != nil, indegree[edge.sourceNodeID] != nil else { continue }
            indegree[edge.targetNodeID, default: 0] += 1
            children[edge.sourceNodeID, default: []].append(edge.targetNodeID)
        }
        var levels: [[UUID]] = []
        var current = indegree.filter { $0.value == 0 }.map(\.key)
        var visited = Set<UUID>()
        while !current.isEmpty {
            current.sort { lhs, rhs in
                (nodes.firstIndex { $0.id == lhs } ?? 0) < (nodes.firstIndex { $0.id == rhs } ?? 0)
            }
            levels.append(current)
            visited.formUnion(current)
            var next: [UUID] = []
            for id in current {
                for child in children[id] ?? [] {
                    indegree[child, default: 0] -= 1
                    if indegree[child] == 0 { next.append(child) }
                }
            }
            current = next
        }
        // 环上的节点追加到末尾，保持无损。
        let remaining = nodes.map(\.id).filter { !visited.contains($0) }
        if !remaining.isEmpty { levels.append(remaining) }

        let baseX: Double = 120
        let gapY: Double = 64
        let gapX: Double = 300
        var y: Double = 60
        for level in levels {
            let totalWidth = Double(max(0, level.count - 1)) * gapX
            var maxHeight: Double = 80
            for (index, id) in level.enumerated() {
                guard let nodeIndex = workflow.nodes.firstIndex(where: { $0.id == id }) else { continue }
                let height = Self.estimatedHeight(workflow.nodes[nodeIndex])
                maxHeight = max(maxHeight, height)
                workflow.nodes[nodeIndex].x = baseX + Double(index) * gapX - totalWidth / 2
                workflow.nodes[nodeIndex].y = y
                workflow.nodes[nodeIndex].isCollapsed = true
            }
            y += maxHeight + gapY
        }
        scheduleSave(immediately: true)
    }

    /// Inserts at a pointer position measured in the canvas view's local coordinates.
    /// The node's top-left follows the pointer; callers may subtract a drag offset first.
    @discardableResult
    func addNode(kind: String, atScreenPoint point: CGPoint, viewport: WorkflowViewport) -> UUID? {
        let canvasPoint = CGPoint(
            x: (point.x - CGFloat(viewport.offsetX)) / viewport.scale,
            y: (point.y - CGFloat(viewport.offsetY)) / viewport.scale
        )
        guard let definition = registry.definition(for: kind), definition.isAvailable else { return nil }
        checkpoint()
        let node = placeWithoutOverlap(definition.makeNode(x: Double(canvasPoint.x), y: Double(canvasPoint.y)))
        workflow.nodes.append(node)
        selectedNodeIDs = [node.id]
        selectedEdgeID = nil
        scheduleSave(immediately: true)
        return node.id
    }

    func deleteEdge(_ edgeID: UUID) {
        guard !isReadOnly, workflow.edges.contains(where: { $0.id == edgeID }) else { return }
        checkpoint()
        workflow.edges.removeAll { $0.id == edgeID }
        if selectedEdgeID == edgeID { selectedEdgeID = nil }
        scheduleSave(immediately: true)
    }

    func deleteSelection() {
        guard !isReadOnly, !selectedNodeIDs.isEmpty || selectedEdgeID != nil else { return }
        checkpoint()
        if let edgeID = selectedEdgeID {
            workflow.edges.removeAll { $0.id == edgeID }
            selectedEdgeID = nil
        }
        if !selectedNodeIDs.isEmpty {
            let ids = selectedNodeIDs
            workflow.nodes.removeAll { ids.contains($0.id) }
            workflow.edges.removeAll { ids.contains($0.sourceNodeID) || ids.contains($0.targetNodeID) }
            workflow.groups.indices.forEach { index in
                workflow.groups[index].nodeIDs.removeAll { ids.contains($0) }
            }
            workflow.annotations.indices.forEach { index in
                workflow.annotations[index].targetNodeIDs.removeAll { ids.contains($0) }
            }
            selectedNodeIDs.removeAll()
        }
        scheduleSave(immediately: true)
    }

    // MARK: - Layout & alignment

    /// Card height used by layout math; mirrors WorkflowNodeCard's rows.
    static func estimatedHeight(_ node: WorkflowNode) -> Double {
        WorkflowCanvasGeometry.estimatedHeight(node)
    }

    /// Lays nodes out left-to-right by dependency level. Cycles (not expected
    /// in a valid graph) fall back to grouping by existing x to stay lossless.
    func autoLayout(selectedOnly: Bool = false) {
        let movableIDs: Set<UUID>
        if selectedOnly, selectedNodeIDs.count >= 2 {
            movableIDs = selectedNodeIDs
        } else {
            movableIDs = Set(workflow.nodes.map(\.id))
        }
        guard movableIDs.count >= 2 else { return }
        checkpoint()

        let edges = workflow.edges.filter {
            movableIDs.contains($0.sourceNodeID) && movableIDs.contains($0.targetNodeID)
        }
        let original = workflow
        var indegree = Dictionary(uniqueKeysWithValues: movableIDs.map { ($0, 0) })
        var adjacency: [UUID: [UUID]] = [:]
        for edge in edges {
            indegree[edge.targetNodeID, default: 0] += 1
            adjacency[edge.sourceNodeID, default: []].append(edge.targetNodeID)
        }
        let order = original.nodes.filter { movableIDs.contains($0.id) }.map(\.id)
        var level: [UUID: Int] = [:]
        var queue = order.filter { indegree[$0] == 0 }
        for id in queue { level[id] = 0 }
        var processed = 0
        while !queue.isEmpty {
            let id = queue.removeFirst()
            processed += 1
            for target in adjacency[id] ?? [] {
                level[target] = max(level[target] ?? 0, (level[id] ?? 0) + 1)
                indegree[target, default: 0] -= 1
                if indegree[target] == 0 { queue.append(target) }
            }
        }
        // Cyclic remainder: keep a stable level based on current x ordering.
        if processed < movableIDs.count {
            let remaining = order.filter { level[$0] == nil }
            let sorted = remaining.sorted { (original.node($0)?.x ?? 0) < (original.node($1)?.x ?? 0) }
            for (index, id) in sorted.enumerated() { level[id] = index }
        }

        let columnGap: Double = 90
        let rowGap: Double = 42
        let columns = Dictionary(grouping: movableIDs, by: { level[$0] ?? 0 })
        let startX = original.nodes.filter { movableIDs.contains($0.id) }.map(\.x).min() ?? 60
        let startY = original.nodes.filter { movableIDs.contains($0.id) }.map(\.y).min() ?? 60

        let maxLevel = columns.keys.max() ?? 0
        var columnWidths: [Int: Double] = [:]
        for node in workflow.nodes where movableIDs.contains(node.id) {
            let lvl = level[node.id] ?? 0
            columnWidths[lvl] = max(columnWidths[lvl] ?? 0, node.width)
        }
        var columnX: [Int: Double] = [:]
        var cursorX = startX
        for lvl in 0...maxLevel {
            columnX[lvl] = cursorX
            cursorX += (columnWidths[lvl] ?? 214) + columnGap
        }

        for (lvl, ids) in columns {
            let sortedIDs = ids.sorted {
                let a = original.node($0), b = original.node($1)
                if abs((a?.y ?? 0) - (b?.y ?? 0)) > 1 { return (a?.y ?? 0) < (b?.y ?? 0) }
                return (a?.x ?? 0) < (b?.x ?? 0)
            }
            var cursorY = startY
            for id in sortedIDs {
                guard let index = workflow.nodes.firstIndex(where: { $0.id == id }) else { continue }
                workflow.nodes[index].x = columnX[lvl] ?? startX
                workflow.nodes[index].y = cursorY
                cursorY += Self.estimatedHeight(workflow.nodes[index]) + rowGap
            }
        }
        scheduleSave(immediately: true)
    }

    enum Alignment {
        case left, centerX, right, top, centerY, bottom
    }

    func alignSelected(_ alignment: Alignment) {
        let nodes = workflow.nodes.filter { selectedNodeIDs.contains($0.id) }
        guard nodes.count >= 2 else { return }
        checkpoint()
        let minX = nodes.map(\.x).min() ?? 0
        let maxX = nodes.map { $0.x + $0.width }.max() ?? 0
        let minY = nodes.map(\.y).min() ?? 0
        let maxY = nodes.map { $0.y + Self.estimatedHeight($0) }.max() ?? 0
        let midX = (minX + maxX) / 2
        let midY = (minY + maxY) / 2
        for index in workflow.nodes.indices where selectedNodeIDs.contains(workflow.nodes[index].id) {
            let height = Self.estimatedHeight(workflow.nodes[index])
            switch alignment {
            case .left: workflow.nodes[index].x = minX
            case .centerX: workflow.nodes[index].x = midX - workflow.nodes[index].width / 2
            case .right: workflow.nodes[index].x = maxX - workflow.nodes[index].width
            case .top: workflow.nodes[index].y = minY
            case .centerY: workflow.nodes[index].y = midY - height / 2
            case .bottom: workflow.nodes[index].y = maxY - height
            }
        }
        scheduleSave(immediately: true)
    }

    enum Distribution {
        case horizontal, vertical
    }

    /// Distributes gap space evenly between the outermost selected nodes.
    func distributeSelected(_ distribution: Distribution) {
        let nodes = workflow.nodes.filter { selectedNodeIDs.contains($0.id) }
        guard nodes.count >= 3 else { return }
        checkpoint()
        switch distribution {
        case .horizontal:
            let sorted = nodes.sorted { $0.x < $1.x }
            guard let first = sorted.first, let last = sorted.last else { return }
            let totalWidth = sorted.map(\.width).reduce(0, +)
            let available = (last.x + last.width) - first.x
            let gap = max(24, (available - totalWidth) / Double(sorted.count - 1))
            var cursor = first.x + first.width + gap
            for node in sorted.dropFirst().dropLast() {
                setNodePosition(node.id, x: cursor, y: nil)
                cursor += node.width + gap
            }
        case .vertical:
            let sorted = nodes.sorted { $0.y < $1.y }
            guard let first = sorted.first, let last = sorted.last else { return }
            let totalHeight = sorted.map { Self.estimatedHeight($0) }.reduce(0, +)
            let available = (last.y + Self.estimatedHeight(last)) - first.y
            let gap = max(24, (available - totalHeight) / Double(sorted.count - 1))
            var cursor = first.y + Self.estimatedHeight(first) + gap
            for node in sorted.dropFirst().dropLast() {
                let height = Self.estimatedHeight(node)
                setNodePosition(node.id, x: nil, y: cursor)
                cursor += height + gap
            }
        }
        scheduleSave(immediately: true)
    }

    private func setNodePosition(_ id: UUID, x: Double?, y: Double?) {
        guard let index = workflow.nodes.firstIndex(where: { $0.id == id }) else { return }
        if let x { workflow.nodes[index].x = x }
        if let y { workflow.nodes[index].y = y }
    }

    func duplicateSelection() {
        guard !isReadOnly, !selectedNodeIDs.isEmpty else { return }
        var idMap: [UUID: UUID] = [:]
        let originals = workflow.nodes.filter { selectedNodeIDs.contains($0.id) }
        for var node in originals {
            let oldID = node.id
            node.id = UUID()
            node.x += 32
            node.y += 32
            idMap[oldID] = node.id
            workflow.nodes.append(node)
        }
        let copiedEdges = workflow.edges.filter { idMap[$0.sourceNodeID] != nil && idMap[$0.targetNodeID] != nil }
        for edge in copiedEdges {
            var copy = edge
            copy.id = UUID()
            copy.sourceNodeID = idMap[edge.sourceNodeID]!
            copy.targetNodeID = idMap[edge.targetNodeID]!
            workflow.edges.append(copy)
        }
        selectedNodeIDs = Set(idMap.values)
        scheduleSave(immediately: true)
    }

    func updateSelectedNode(_ mutate: (inout WorkflowNode) -> Void) {
        guard !isReadOnly, let id = selectedNodeIDs.first,
              let index = workflow.nodes.firstIndex(where: { $0.id == id }) else { return }
        mutate(&workflow.nodes[index])
        scheduleSave()
    }

    func beginConnection(sourceNodeID: UUID, sourcePortID: String) {
        connecting = ConnectionDraft(sourceNodeID: sourceNodeID, sourcePortID: sourcePortID, currentPoint: .zero)
        connectionHoverPort = nil
        connectionHoverValid = false
        lastIssue = nil
        // Keep the source card on top while connecting so its port stays
        // clickable even when other nodes overlap it.
        selectedEdgeID = nil
        selectedNodeIDs = [sourceNodeID]
    }

    func updateConnection(
        to point: CGPoint,
        hoveredPort: (nodeID: UUID, portID: String)? = nil,
        hoveredValid: Bool = false
    ) {
        connecting?.currentPoint = point
        connectionHoverPort = hoveredPort
        connectionHoverValid = hoveredPort != nil && hoveredValid
    }

    func canConnect(sourceNodeID: UUID, sourcePortID: String, targetNodeID: UUID, targetPortID: String) -> Bool {
        guard let source = workflow.node(sourceNodeID), let target = workflow.node(targetNodeID) else { return false }
        return WorkflowGraph.canConnect(
            source: source,
            sourcePortID: sourcePortID,
            target: target,
            targetPortID: targetPortID,
            workflow: workflow
        ) == nil
    }

    func completeConnection(targetNodeID: UUID, targetPortID: String) {
        guard let draft = connecting else { return }
        _ = connect(
            sourceNodeID: draft.sourceNodeID,
            sourcePortID: draft.sourcePortID,
            targetNodeID: targetNodeID,
            targetPortID: targetPortID
        )
        connecting = nil
        connectionHoverPort = nil
        connectionHoverValid = false
    }

    /// Validates and appends an edge. Returns false and surfaces the reason
    /// via lastIssue when the pair is rejected (duplicate, cycle, type mismatch).
    @discardableResult
    func connect(sourceNodeID: UUID, sourcePortID: String, targetNodeID: UUID, targetPortID: String) -> Bool {
        guard let source = workflow.node(sourceNodeID), let target = workflow.node(targetNodeID) else {
            return false
        }
        if let issue = WorkflowGraph.canConnect(
            source: source,
            sourcePortID: sourcePortID,
            target: target,
            targetPortID: targetPortID,
            workflow: workflow
        ) {
            lastIssue = issue
            return false
        }
        checkpoint()
        workflow.edges.append(WorkflowEdge(
            sourceNodeID: sourceNodeID,
            sourcePortID: sourcePortID,
            targetNodeID: targetNodeID,
            targetPortID: targetPortID
        ))
        lastIssue = nil
        scheduleSave(immediately: true)
        return true
    }

    /// Removes every edge feeding one input port (binding UI "断开").
    func disconnectInput(nodeID: UUID, portID: String) {
        guard workflow.edges.contains(where: { $0.targetNodeID == nodeID && $0.targetPortID == portID }) else { return }
        checkpoint()
        workflow.edges.removeAll { $0.targetNodeID == nodeID && $0.targetPortID == portID }
        scheduleSave(immediately: true)
    }

    /// Splices a new node into an existing edge: places the card on the
    /// edge's midpoint and rewires source→node→target wherever port types
    /// line up. When no compatible pair exists the old edge is kept and the
    /// node lands beside it for manual wiring.
    @discardableResult
    func insertNode(kind: String, onEdge edgeID: UUID) -> UUID? {
        guard let edgeIndex = workflow.edges.firstIndex(where: { $0.id == edgeID }) else { return nil }
        let edge = workflow.edges[edgeIndex]
        guard let source = workflow.node(edge.sourceNodeID),
              let target = workflow.node(edge.targetNodeID),
              let sourcePort = source.outputs.first(where: { $0.id == edge.sourcePortID }),
              let targetPort = target.inputs.first(where: { $0.id == edge.targetPortID }),
              let definition = registry.definition(for: kind),
              definition.isAvailable,
              let start = WorkflowCanvasLayout.portCenter(node: source, portID: sourcePort.id, isOutput: true),
              let end = WorkflowCanvasLayout.portCenter(node: target, portID: targetPort.id, isOutput: false)
        else { return nil }

        let mid = WorkflowCanvasLayout.edgeMidpoint(start, end)
        checkpoint()
        var node = definition.makeNode(x: Double(mid.x - 107), y: Double(mid.y - 50))
        node.isCollapsed = true
        node = placeWithoutOverlap(node)
        workflow.nodes.append(node)

        let newInput = node.inputs.first { $0.kind.accepts(sourcePort.kind) }
        let newOutput = node.outputs.first { targetPort.kind.accepts($0.kind) }

        var rewiredTarget = false
        if let newOutput,
           !WorkflowGraph.wouldCreateCycle(
               sourceID: node.id,
               targetID: target.id,
               edges: workflow.edges.filter { $0.id != edge.id }
           ) {
            workflow.edges.removeAll { $0.id == edge.id }
            workflow.edges.append(WorkflowEdge(
                sourceNodeID: node.id,
                sourcePortID: newOutput.id,
                targetNodeID: target.id,
                targetPortID: targetPort.id
            ))
            rewiredTarget = true
        }
        if let newInput,
           WorkflowGraph.canConnect(
               source: source,
               sourcePortID: sourcePort.id,
               target: node,
               targetPortID: newInput.id,
               workflow: workflow
           ) == nil {
            workflow.edges.append(WorkflowEdge(
                sourceNodeID: source.id,
                sourcePortID: sourcePort.id,
                targetNodeID: node.id,
                targetPortID: newInput.id
            ))
        } else if !rewiredTarget {
            lastIssue = WorkflowValidationIssue(
                nodeID: node.id,
                message: "新节点没有可接入该连线的端口类型，已放在连线旁，请手动连线"
            )
        }

        selectedNodeIDs = [node.id]
        selectedEdgeID = nil
        scheduleSave(immediately: true)
        return node.id
    }

    /// Updates the natural-language "what this step does" caption. Empty
    /// strings clear it so the card falls back to the definition subtitle.
    func updateStepNote(nodeID: UUID, note: String) {
        guard !isReadOnly, let index = workflow.nodes.firstIndex(where: { $0.id == nodeID }) else { return }
        checkpoint()
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        workflow.nodes[index].stepNote = trimmed.isEmpty ? nil : String(trimmed.prefix(500))
        scheduleSave(immediately: true)
    }

    func cancelConnection() {
        connecting = nil
        connectionHoverPort = nil
        connectionHoverValid = false
    }

    func selectNodes(in screenRect: CGRect) {
        let canvasRect = CGRect(
            x: (screenRect.minX - offset.width) / scale,
            y: (screenRect.minY - offset.height) / scale,
            width: screenRect.width / scale,
            height: screenRect.height / scale
        )
        selectedNodeIDs = Set(workflow.nodes.compactMap { node in
            let rect = CGRect(x: node.x, y: node.y, width: node.width, height: Self.estimatedHeight(node))
            return rect.intersects(canvasRect) ? node.id : nil
        })
        selectedEdgeID = nil
    }

    func addAnnotation(text: String, at point: CGPoint) {
        checkpoint()
        workflow.annotations.append(WorkflowAnnotation(
            text: text,
            x: Double(point.x),
            y: Double(point.y),
            width: 190
        ))
        scheduleSave(immediately: true)
    }

    func addGroup(title: String, nodeIDs: [UUID]) {
        guard !nodeIDs.isEmpty else { return }
        checkpoint()
        workflow.groups.append(WorkflowGroup(title: title, nodeIDs: Array(nodeIDs), tint: "gray"))
        scheduleSave(immediately: true)
    }

    func updateAnnotation(id: UUID, text: String) {
        guard let index = workflow.annotations.firstIndex(where: { $0.id == id }) else { return }
        workflow.annotations[index].text = text
        scheduleSave()
    }

    func setAnnotationConstraint(id: UUID, enabled: Bool, targetNodeIDs: Set<UUID>? = nil, targetGroupIDs: Set<UUID>? = nil) {
        guard let index = workflow.annotations.firstIndex(where: { $0.id == id }) else { return }
        checkpoint()
        workflow.annotations[index].isExecutionConstraint = enabled
        if let targetNodeIDs {
            workflow.annotations[index].targetNodeIDs = workflow.nodes.map(\.id).filter { targetNodeIDs.contains($0) }
        }
        if let targetGroupIDs {
            workflow.annotations[index].targetGroupIDs = workflow.groups.map(\.id).filter { targetGroupIDs.contains($0) }
        }
        scheduleSave(immediately: true)
    }

    func deleteGroup(id: UUID) {
        guard workflow.groups.contains(where: { $0.id == id }) else { return }
        checkpoint()
        workflow.groups.removeAll { $0.id == id }
        workflow.annotations.indices.forEach { index in
            workflow.annotations[index].targetGroupIDs.removeAll { $0 == id }
        }
        scheduleSave(immediately: true)
    }

    func setGroupBoundary(id: UUID, boundary: WorkflowGroupBoundary) {
        guard let index = workflow.groups.firstIndex(where: { $0.id == id }) else { return }
        checkpoint()
        workflow.groups[index].executionBoundary = boundary
        scheduleSave(immediately: true)
    }

    func selectEdge(_ id: UUID) {
        selectedNodeIDs.removeAll()
        selectedEdgeID = id
    }

    func setScale(_ newScale: Double, anchor: CGSize = .zero) {
        let oldScale = scale
        let nextScale = min(max(newScale, 0.08), 1.8)
        guard nextScale != oldScale else { return }
        let canvasPoint = CGPoint(
            x: (anchor.width - offset.width) / oldScale,
            y: (anchor.height - offset.height) / oldScale
        )
        scale = nextScale
        offset = CGSize(
            width: anchor.width - canvasPoint.x * nextScale,
            height: anchor.height - canvasPoint.y * nextScale
        )
    }

    func zoomButton(factor: Double, anchor: CGSize) {
        setScale(scale * factor, anchor: anchor)
        finishViewportChange()
    }

    /// Applies an incremental viewport translation without touching the
    /// persisted workflow. Call `finishViewportChange()` when the gesture ends.
    func pan(by translation: CGSize) {
        offset.width += translation.width
        offset.height += translation.height
    }

    /// Coalesces scroll-wheel events into one persisted viewport update.
    func scheduleViewportFinish(after delay: TimeInterval = 0.18) {
        viewportFinishWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.finishViewportChange()
        }
        viewportFinishWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func finishViewportChange() {
        viewportFinishWorkItem?.cancel()
        viewportFinishWorkItem = nil
        guard !isReadOnly else { return }
        workflow.viewport.scale = scale
        workflow.viewport.offsetX = Double(offset.width)
        workflow.viewport.offsetY = Double(offset.height)
        scheduleSave(immediately: true)
    }

    func center(on point: CGPoint, in size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        offset = CGSize(
            width: size.width / 2 - point.x * scale,
            height: size.height / 2 - point.y * scale
        )
        finishViewportChange()
    }

    func focusNode(_ id: UUID, in size: CGSize) {
        guard let node = workflow.node(id), size.width > 0, size.height > 0 else { return }
        offset = CGSize(
            width: size.width / 2 - (node.x + node.width / 2) * scale,
            height: size.height / 2 - (node.y + 95) * scale
        )
        finishViewportChange()
    }

    func fitToContent(in size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        guard !workflow.nodes.isEmpty else {
            scale = 0.85
            offset = CGSize(width: 40, height: 30)
            finishViewportChange()
            return
        }
        let bounds = WorkflowCanvasGeometry.contentBounds(of: workflow.nodes)
        let contentWidth = max(bounds.width, 1)
        let contentHeight = max(bounds.height, 1)
        let availableWidth = max(size.width - 100, 1)
        let availableHeight = max(size.height - 100, 1)
        // Large mission DAGs are tall. A 0.35 floor leaves most of the graph
        // off-screen, so allow a fitted overview down to 0.08; zoom controls
        // and 1:1 remain available for reading individual cards.
        scale = min(1.0, max(0.08, min(availableWidth / contentWidth, availableHeight / contentHeight)))
        offset = CGSize(
            width: 50 - bounds.minX * scale,
            height: 55 - bounds.minY * scale
        )
        finishViewportChange()
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(workflow)
        workflow = previous
        selectedNodeIDs = []
        scheduleSave(immediately: true)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(workflow)
        workflow = next
        selectedNodeIDs = []
        scheduleSave(immediately: true)
    }

    func checkpoint() {
        undoStack.append(workflow)
        if undoStack.count > 80 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    func exportWorkflow(to url: URL) throws {
        workflow.viewport.scale = scale
        workflow.viewport.offsetX = Double(offset.width)
        workflow.viewport.offsetY = Double(offset.height)
        let data = try WorkflowJSON.makeEncoder().encode(workflow)
        try data.write(to: url, options: .atomic)
    }

    private func scheduleSave(immediately: Bool = false) {
        guard !isReadOnly else { return }
        saveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.store.upsert(self.workflow)
        }
        saveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (immediately ? 0.05 : 0.45), execute: work)
    }
}

struct ConnectionDraft: Equatable {
    let sourceNodeID: UUID
    let sourcePortID: String
    var currentPoint: CGPoint
}

/// Pure canvas coordinate and visibility math, kept independent of AppKit so
/// viewport culling and content fitting can be unit tested.
enum WorkflowCanvasGeometry {
    static let cullMargin: CGFloat = 200

    static func estimatedHeight(_ node: WorkflowNode) -> Double {
        guard !node.isCollapsed else {
            return WorkflowCanvasLayout.headerHeight
                + WorkflowCanvasLayout.stepNoteHeight
                + WorkflowCanvasLayout.stepInsertHeight
        }
        let rows = node.inputs.count + node.outputs.count
        return WorkflowCanvasLayout.headerHeight
            + WorkflowCanvasLayout.stepNoteHeight
            + WorkflowCanvasLayout.verticalPadding
            + CGFloat(rows) * WorkflowCanvasLayout.rowHeight
            + 8
    }

    static func nodeRect(_ node: WorkflowNode) -> CGRect {
        CGRect(x: node.x, y: node.y, width: node.width, height: estimatedHeight(node))
    }

    static func viewportRect(
        size: CGSize,
        scale: Double,
        offset: CGSize,
        margin: CGFloat = cullMargin
    ) -> CGRect {
        let safeScale = max(CGFloat(scale), 0.01)
        let paddedWidth = size.width + margin * 2
        let paddedHeight = size.height + margin * 2
        return CGRect(
            x: (-offset.width - margin) / safeScale,
            y: (-offset.height - margin) / safeScale,
            width: paddedWidth / safeScale,
            height: paddedHeight / safeScale
        )
    }

    static let fullRenderNodeThreshold = 40

    /// Small graphs avoid culling entirely; larger graphs only pay for cards
    /// near the viewport.
    static func renderNodeIDs(
        _ nodes: [WorkflowNode],
        in viewport: CGRect,
        cullingThreshold: Int = fullRenderNodeThreshold
    ) -> Set<UUID> {
        guard nodes.count > cullingThreshold else {
            return Set(nodes.map(\.id))
        }
        return visibleNodeIDs(nodes, in: viewport)
    }

    static func visibleNodeIDs(
        _ nodes: [WorkflowNode],
        in viewport: CGRect
    ) -> Set<UUID> {
        Set(nodes.compactMap { node in
            nodeRect(node).intersects(viewport) ? node.id : nil
        })
    }

    /// Keeps every edge attached to a visible card. For edges whose two cards
    /// are both outside the viewport, retain long curves whose coarse bounds
    /// still cross the padded viewport.
    static func visibleEdgeIDs(
        _ edges: [WorkflowEdge],
        nodes: [WorkflowNode],
        visibleNodeIDs: Set<UUID>,
        viewport: CGRect
    ) -> Set<UUID> {
        let nodesByID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        return Set(edges.compactMap { edge in
            if visibleNodeIDs.contains(edge.sourceNodeID)
                || visibleNodeIDs.contains(edge.targetNodeID) {
                return edge.id
            }
            guard let source = nodesByID[edge.sourceNodeID],
                  let target = nodesByID[edge.targetNodeID] else { return nil }
            let sourceRect = nodeRect(source)
            let targetRect = nodeRect(target)
            let edgeBounds = sourceRect.union(targetRect)
            return edgeBounds.intersects(viewport) ? edge.id : nil
        })
    }

    static func contentBounds(of nodes: [WorkflowNode]) -> CGRect {
        nodes.reduce(into: CGRect.null) { bounds, node in
            bounds = bounds.union(nodeRect(node))
        }
    }

    /// 旧版 Mission 图常把全部节点放在 (60,60)。只在发现这种大面积堆叠时
    /// 自动整理一次，避免覆盖用户已经手动调整过的布局。
    static func needsAutomaticArrangement(_ nodes: [WorkflowNode]) -> Bool {
        guard nodes.count >= 3 else { return false }
        let origins = Set(nodes.map { "\(Int($0.x.rounded())):\(Int($0.y.rounded()))" })
        if origins.count == 1 { return true }

        var heavilyOverlapped = Set<UUID>()
        for (index, node) in nodes.enumerated() {
            let first = nodeRect(node)
            for other in nodes[(index + 1)...] {
                let second = nodeRect(other)
                let intersection = first.intersection(second)
                guard !intersection.isNull else { continue }
                let overlapArea = intersection.width * intersection.height
                let smallerArea = min(first.width * first.height, second.width * second.height)
                if smallerArea > 0, overlapArea / smallerArea > 0.45 {
                    heavilyOverlapped.insert(node.id)
                    heavilyOverlapped.insert(other.id)
                }
            }
        }
        return heavilyOverlapped.count >= Int(ceil(Double(nodes.count) * 0.6))
    }
}
