import Foundation

/// MCP stdio 传输：每行一个 JSON-RPC 对象，不向 stdout 打印日志。
@MainActor
enum AgentMCPStdio {
    static func run(handler: AgentMCPRequestHandler) {
        let input = FileHandle.standardInput
        let output = FileHandle.standardOutput
        var buffer = Data()
        while true {
            let chunk = input.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: buffer.startIndex..<newline)
                buffer.removeSubrange(buffer.startIndex...newline)
                guard !line.isEmpty, let response = handler.handle(data: line) else { continue }
                output.write(response)
                output.write(Data([0x0A]))
            }
        }
        if !buffer.isEmpty, let response = handler.handle(data: buffer) {
            output.write(response)
            output.write(Data([0x0A]))
        }
    }

    /// 同一二进制的 `--mcp-research` 入口。工作区由调用方显式传入，
    /// 不继承用户 shell 的当前目录，也不默认暴露整个主目录。
    static func runIfRequested(arguments: [String] = CommandLine.arguments) -> Bool {
        guard arguments.contains("--mcp-research") else { return false }
        var workspace: URL?
        if let index = arguments.firstIndex(of: "--workspace"), index + 1 < arguments.count {
            workspace = URL(fileURLWithPath: arguments[index + 1]).standardizedFileURL
        }
        guard let workspace else {
            FileHandle.standardError.write(Data("--mcp-research requires --workspace <absolute path>\n".utf8))
            exit(2)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: workspace.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            FileHandle.standardError.write(Data("Invalid Aetheris workspace\n".utf8))
            exit(2)
        }
        let handler = AgentMCPRequestHandler(
            tools: AgentMCPToolFactory.workspace(rootURL: workspace)
        )
        run(handler: handler)
        exit(0)
    }
}
