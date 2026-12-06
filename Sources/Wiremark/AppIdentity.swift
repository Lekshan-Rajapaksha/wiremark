import Darwin
import Foundation

struct AppIdentity: Equatable, Sendable {
    private static let prefix = "wiremark-app:"
    let processName: String
    let bundleIdentifier: String?

    init(processName: String, bundleIdentifier: String? = nil) {
        self.processName = processName
        self.bundleIdentifier = bundleIdentifier
    }

    init(stored: String) {
        if stored.hasPrefix(Self.prefix),
           let separator = stored.firstIndex(of: "|") {
            let identifier = stored[stored.index(stored.startIndex, offsetBy: Self.prefix.count)..<separator]
            if !identifier.isEmpty {
                self.init(processName: String(stored[stored.index(after: separator)...]), bundleIdentifier: String(identifier))
                return
            }
        }
        self.init(processName: stored)
    }

    var stored: String {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty, !bundleIdentifier.contains("|") else { return processName }
        return Self.prefix + bundleIdentifier + "|" + processName
    }
}

struct ProcessAppLocation: Sendable {
    let identifier: String
    let url: URL
}

struct ProcessAppResolver: Sendable {
    private struct Evidence: Sendable {
        let observedAt: Date
        let location: ProcessAppLocation?
    }

    private var evidence: [String: Evidence] = [:]

    mutating func location(for process: String, pid: Int32, now: Date) -> ProcessAppLocation? {
        if let cached = evidence[process],
           now.timeIntervalSince(cached.observedAt) < (cached.location == nil ? 30 : 300) {
            return cached.location
        }

        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let executable = proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0
            ? URL(fileURLWithPath: String(cString: buffer)) : nil
        let location = executable.flatMap(Self.location(forExecutable:))
        if evidence.count >= 640 {
            evidence = evidence.filter { now.timeIntervalSince($0.value.observedAt) < 300 }
            if evidence.count >= 640 { evidence.removeAll(keepingCapacity: true) }
        }
        evidence[process] = Evidence(observedAt: now, location: location)
        return location
    }

    static func location(forExecutable executable: URL) -> ProcessAppLocation? {
        guard let url = ownerApp(containing: executable),
              let identifier = Bundle(url: url)?.bundleIdentifier, !identifier.isEmpty else { return nil }
        return ProcessAppLocation(identifier: identifier, url: url)
    }

    static func ownerApp(containing executable: URL) -> URL? {
        var folder = executable.standardizedFileURL
        var owner: URL?
        while folder.pathComponents.count > 1 {
            // Framework helpers and XPC services can have their own bundle. The
            // enclosing application's icon identifies the product that owns them.
            if folder.pathExtension.lowercased() == "app" { owner = folder }
            folder.deleteLastPathComponent()
        }
        return owner
    }
}
