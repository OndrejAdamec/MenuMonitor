import Foundation

struct CommandOutput {
    let data: Data
    let pid: Int32

    static func read(executable: String, arguments: [String], timeout: TimeInterval = 5) -> Self? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "C"
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let pid = process.processIdentifier
        // Best effort watchdog. ps runs on its own queue even if the OS stalls it.
        let watchdog = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: watchdog)
        defer { watchdog.cancel() }
        // Drain stdout BEFORE waiting: pipe capacity is finite. stderr goes to /dev/null.
        let data = try? pipe.fileHandleForReading.readToEnd()
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0, let data else { return nil }
        return Self(data: data, pid: pid)
    }
}

struct ProcessRankings: Equatable, Sendable {
    let cpu: [RankedAppUsage]
    let ram: [RankedAppUsage]

    func rows(for mode: TopMode) -> [RankedAppUsage] { mode == .cpu ? cpu : ram }
}

enum ProcessSampler {
    static func read(appByPID: [Int32: String], limit: Int = 5) -> ProcessRankings? {
        guard let output = CommandOutput.read(executable: "/bin/ps",
                                              arguments: ["-axww", "-o", "pid=,pcpu=,rss=,comm="]) else { return nil }
        let text = String(decoding: output.data, as: UTF8.self)
        let snapshots = parse(text, appByPID: appByPID,
                              excluding: [ProcessInfo.processInfo.processIdentifier, output.pid])
        guard !snapshots.isEmpty else { return nil }
        return rankings(snapshots, limit: limit)
    }

    static func parse(_ text: String, appByPID: [Int32: String], excluding: Set<Int32>) -> [ProcessSnapshot] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(maxSplits: 3, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard fields.count == 4, let pid = Int32(fields[0]), pid > 0, !excluding.contains(pid),
                  let cpu = Double(fields[1]), cpu.isFinite, cpu >= 0,
                  let rss = UInt64(fields[2]) else { return nil }
            let (bytes, overflow) = rss.multipliedReportingOverflow(by: 1024)
            guard !overflow else { return nil }
            let command = fields[3].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !command.isEmpty else { return nil }
            let name = appByPID[pid] ?? (command as NSString).lastPathComponent
            return ProcessSnapshot(pid: pid, name: name.isEmpty ? command : name,
                                   cpuPercent: cpu, memoryBytes: bytes)
        }
    }

    static func rankings(_ snapshots: [ProcessSnapshot], limit: Int = 5) -> ProcessRankings {
        guard limit > 0 else { return ProcessRankings(cpu: [], ram: []) }
        var cpu: [ProcessSnapshot] = [], ram: [ProcessSnapshot] = []
        // O(n * k), k = 5; rank both views from one process list. Stable ties by PID.
        for item in snapshots {
            insert(item, into: &cpu, limit: limit) { a, b in
                if a.cpuPercent != b.cpuPercent { return a.cpuPercent > b.cpuPercent }
                if a.memoryBytes != b.memoryBytes { return a.memoryBytes > b.memoryBytes }
                return a.pid < b.pid
            }
            insert(item, into: &ram, limit: limit) { a, b in
                if a.memoryBytes != b.memoryBytes { return a.memoryBytes > b.memoryBytes }
                if a.cpuPercent != b.cpuPercent { return a.cpuPercent > b.cpuPercent }
                return a.pid < b.pid
            }
        }
        func row(_ item: ProcessSnapshot, cpuFirst: Bool) -> RankedAppUsage {
            let percent = String(format: "%.1f%%", item.cpuPercent)
            let memory = formattedBytes(item.memoryBytes)
            return RankedAppUsage(id: item.pid, name: item.name,
                                  primaryText: cpuFirst ? percent : memory,
                                  secondaryText: cpuFirst ? memory : percent)
        }
        return ProcessRankings(cpu: cpu.map { row($0, cpuFirst: true) },
                               ram: ram.map { row($0, cpuFirst: false) })
    }

    private static func insert(_ item: ProcessSnapshot, into list: inout [ProcessSnapshot],
                               limit: Int, before: (ProcessSnapshot, ProcessSnapshot) -> Bool) {
        if let index = list.firstIndex(where: { before(item, $0) }) {
            list.insert(item, at: index)
        } else if list.count < limit {
            list.append(item)
        }
        if list.count > limit { list.removeLast() }
    }
}
