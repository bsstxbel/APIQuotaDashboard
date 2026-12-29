import Foundation

extension BalanceService {
    // Drain both streams in bounded chunks. Never wait for EOF from an inherited pipe.
    static func runCommand(_ process: Process, timeout: TimeInterval) async throws -> Data {
        try Task.checkCancellation()
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        let handles = [outputPipe.fileHandleForReading, errorPipe.fileHandleForReading]
        var streams = handles.map { pollfd(fd: $0.fileDescriptor, events: Int16(POLLIN), revents: 0) }
        for stream in streams {
            guard fcntl(stream.fd, F_SETFL, O_NONBLOCK) != -1 else { throw POSIXError(.EIO) }
        }
        var buffers = [Data(), Data()]
        var bytes = [UInt8](repeating: 0, count: 65536)
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        try process.run()
        defer {
            if process.isRunning {
                process.terminate()
                if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
            }
            for handle in handles { try? handle.close() }
        }
        while true {
            try Task.checkCancellation()
            if ProcessInfo.processInfo.systemUptime >= deadline {
                throw NSError(domain: "APIQuotaDashboard.arkcli", code: 408,
                    userInfo: [NSLocalizedDescriptionKey: "arkcli 操作超时，请重试"])
            }
            let finished = !process.isRunning
            let ready = poll(&streams, 2, 0)
            if ready < 0 {
                if errno == EINTR { continue }
                throw POSIXError(.EIO)
            }
            if ready == 0 {
                if finished { break }
                try await Task.sleep(nanoseconds: 20_000_000)
                continue
            }
            for i in streams.indices where streams[i].revents != 0 {
                let count = Darwin.read(streams[i].fd, &bytes, 65536)
                if count == 0 { streams[i].fd = -1 }
                else if count > 0 {
                    let limit = i == 0 ? 16 * 1024 * 1024 : 65536
                    if i == 0 && buffers[i].count + count > limit { throw POSIXError(.EFBIG) }
                    buffers[i].append(contentsOf: bytes.prefix(min(count, limit - buffers[i].count)))
                } else if errno != EAGAIN && errno != EINTR { throw POSIXError(.EIO) }
            }
        }
        let data = buffers[0]
        guard process.terminationStatus == 0 else {
            let errorData = buffers[1]
            let message = String(data: errorData, encoding: .utf8) ?? "arkcli exited with code \(process.terminationStatus)"
            throw NSError(
                domain: "APIQuotaDashboard.arkcli",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: message]
            )
        }
        return data
    }
}
