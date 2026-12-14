import Foundation

struct ArchiveJobEvent {
    enum Kind {
        case progress(Int)
        case file(String)
    }
    let kind: Kind
}

/// 流式执行 7zz / bsdtar，解析百分比与当前文件名，支持取消。
final class ArchiveJob {

    private let stages: [ArchiveStage]
    private let currentDirectory: URL?
    private var processes: [Process] = []
    private var stdinPipes: [Pipe] = []
    private var buffer = Data()
    private var output = ""
    private var cancelled = false
    private var finished = false

    private let queue = DispatchQueue(label: "clipstats.archive.job")
    private static let percentRegex = try! NSRegularExpression(pattern: #"(\d{1,3})%"#)
    private static let fileRegex = try! NSRegularExpression(pattern: #"^(?:[-+TUx])\s+(.+)$"#)

    var onEvent: ((ArchiveJobEvent) -> Void)?

    init(stages: [ArchiveStage], currentDirectory: URL? = nil) {
        self.stages = stages
        self.currentDirectory = currentDirectory
    }

    func start(completion: @escaping (ArchiveCommandResult) -> Void) {
        guard !stages.isEmpty else {
            DispatchQueue.main.async {
                completion(ArchiveCommandResult(status: -1, output: "内部错误：没有可执行的解压命令", cancelled: false))
            }
            return
        }

        var previousOutput: Pipe?
        for (index, stage) in stages.enumerated() {
            let process = Process()
            process.executableURL = stage.executable
            process.arguments = stage.args
            process.environment = ArchiveRunner.environment()
            if let currentDirectory {
                process.currentDirectoryURL = currentDirectory
            }

            if let previousOutput {
                process.standardInput = previousOutput
            } else if let text = stage.stdinText {
                let pipe = Pipe()
                process.standardInput = pipe
                stdinPipes.append(pipe)
                if let data = text.data(using: .utf8) {
                    pipe.fileHandleForWriting.write(data)
                }
                try? pipe.fileHandleForWriting.close()
            } else {
                process.standardInput = FileHandle.nullDevice
            }

            if index < stages.count - 1 {
                let output = Pipe()
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                previousOutput = output
            }
            processes.append(process)
        }

        guard let last = processes.last else { return }
        let capture = Pipe()
        last.standardOutput = capture
        last.standardError = capture
        let handle = capture.fileHandleForReading

        handle.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let self else { return }
            self.queue.async { self.consume(data) }
        }

        last.terminationHandler = { [weak self] process in
            handle.readabilityHandler = nil
            let rest = handle.readDataToEndOfFile()
            guard let self else { return }
            self.queue.async {
                self.consume(rest)
                self.flushPartial()
                for other in self.processes where other !== process {
                    if other.isRunning { other.terminate() }
                    other.waitUntilExit()
                }
                self.finish(status: process.terminationStatus, completion: completion)
            }
        }

        do {
            for process in processes {
                try process.run()
            }
        } catch {
            for process in processes where process.isRunning { process.terminate() }
            DispatchQueue.main.async {
                completion(ArchiveCommandResult(
                    status: 127,
                    output: "无法启动解压引擎：\(error.localizedDescription)",
                    cancelled: false
                ))
            }
        }
    }

    func cancel() {
        // 同步设置取消并终止进程，避免调用方随后释放 self 导致 weak 闭包不执行。
        queue.sync {
            guard !cancelled, !finished else { return }
            cancelled = true
            for process in processes where process.isRunning {
                process.terminate()
            }
        }
        // 2 秒后仍未退出则强杀，避免用户点了取消却一直转圈。
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self else { return }
            self.queue.async {
                for process in self.processes where process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                }
            }
        }
    }

    deinit {
        for process in processes where process.isRunning {
            process.terminate()
        }
    }

    // MARK: - 输出解析

    private func consume(_ data: Data) {
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            let line = String(decoding: lineData, as: UTF8.self)
            parse(line)
        }
        // 7zz 用退格符覆盖同一行刷新进度；取最后一个可见片段即可。
        if !buffer.isEmpty {
            let tail = String(decoding: buffer.suffix(512), as: UTF8.self)
            parse(lastSegment(tail))
            if buffer.count > 64 * 1024, let cut = buffer.lastIndex(of: 0x08) {
                buffer.removeSubrange(buffer.startIndex...cut)
            }
        }
    }

    private func flushPartial() {
        guard !buffer.isEmpty else { return }
        let text = String(decoding: buffer, as: UTF8.self)
        parse(lastSegment(text))
        buffer.removeAll()
    }

    private func parse(_ raw: String) {
        let line = lastSegment(raw)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }

        if output.count < 200_000 {
            output += line + "\n"
        }

        let ns = line as NSString
        let full = NSRange(location: 0, length: ns.length)

        if let match = Self.percentRegex.matches(in: line, range: full).last {
            let value = Int(ns.substring(with: match.range(at: 1))) ?? 0
            let clamped = min(max(value, 0), 100)
            DispatchQueue.main.async { [weak self] in
                self?.onEvent?(ArchiveJobEvent(kind: .progress(clamped)))
            }
        }

        if let match = Self.fileRegex.firstMatch(in: line, range: full) {
            var name = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
            if name.hasSuffix("/") { name.removeLast() }
            if !name.isEmpty, !name.hasPrefix("Everything") {
                DispatchQueue.main.async { [weak self] in
                    self?.onEvent?(ArchiveJobEvent(kind: .file(name)))
                }
            }
        }
    }

    private func lastSegment(_ text: String) -> String {
        let parts = text.components(separatedBy: "\u{8}")
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return parts.last ?? ""
    }

    private func finish(status: Int32, completion: @escaping (ArchiveCommandResult) -> Void) {
        guard !finished else { return }
        finished = true
        let result = ArchiveCommandResult(status: status, output: output, cancelled: cancelled,
                                          stageStatuses: processes.map(\.terminationStatus))
        DispatchQueue.main.async {
            completion(result)
        }
    }
}
