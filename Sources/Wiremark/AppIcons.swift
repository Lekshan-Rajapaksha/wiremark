import AppKit
import Darwin
import SwiftUI

@MainActor
final class AppIconCatalog {
    static let shared = AppIconCatalog()

    private let images = NSCache<NSString, NSImage>()
    private var misses: [String: Date] = [:]
    private let defaults = UserDefaults.standard
    private lazy var bundleIDs = defaults.dictionary(forKey: "processAppBundleIDs") as? [String: String] ?? [:]

    private let applicationDirectories = [
        URL(fileURLWithPath: "/Applications"),
        URL(fileURLWithPath: "/System/Applications"),
        URL(fileURLWithPath: "/System/Applications/Utilities"),
        URL(fileURLWithPath: "/System/Library/CoreServices/Applications"),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
    ]

    private init() { images.countLimit = 180 }

    func icon(name: String, pid: Int32?) -> NSImage? {
        if let image = images.object(forKey: name as NSString) { return image }
        let missKey = pid.map { "\(name).\($0)" } ?? name
        if let last = misses[missKey], Date.now.timeIntervalSince(last) < 90 { return nil }
        let running = pid.flatMap { NSRunningApplication(processIdentifier: $0) }
        let workspace = NSWorkspace.shared
        let identifier = bundleIDs[name]
        let url = matchingApplication(running, name: name)
            ?? pid.flatMap { enclosingApplication(pid: $0, name: name) }
            ?? identifier.flatMap(workspace.urlForApplication(withBundleIdentifier:))
            ?? workspace.runningApplications.lazy.compactMap { self.matchingApplication($0, name: name) }.first
            ?? installedApplication(name: name)
        guard let url else {
            if misses.count > 180 { misses = misses.filter { Date.now.timeIntervalSince($0.value) < 90 } }
            misses[missKey] = .now
            return nil
        }

        if let identifier = Bundle(url: url)?.bundleIdentifier, identifier != bundleIDs[name] {
            bundleIDs[name] = identifier
            if bundleIDs.count <= 400 { defaults.set(bundleIDs, forKey: "processAppBundleIDs") }
        }
        let icon = workspace.icon(forFile: url.path)
        images.setObject(icon, forKey: name as NSString)
        return icon
    }

    private func matchingApplication(_ running: NSRunningApplication?, name: String) -> URL? {
        guard let running, let url = running.bundleURL, url.pathExtension == "app" else { return nil }
        let candidates = [running.localizedName, running.executableURL?.lastPathComponent, url.deletingPathExtension().lastPathComponent]
        return candidates.contains { $0?.caseInsensitiveCompare(name) == .orderedSame } ? url : nil
    }

    private func enclosingApplication(pid: Int32, name: String) -> URL? {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        var url = URL(fileURLWithPath: String(cString: buffer))
        let executable = url.lastPathComponent
        guard executable.caseInsensitiveCompare(name) == .orderedSame ||
              (name.count >= 15 && executable.lowercased().hasPrefix(name.lowercased())) else { return nil }
        while url.path != "/" {
            if url.pathExtension == "app" { return url }
            url.deleteLastPathComponent()
        }
        return nil
    }

    private func installedApplication(name: String) -> URL? {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return nil }
        return applicationDirectories.lazy.map {
            $0.appendingPathComponent(name, isDirectory: true).appendingPathExtension("app")
        }.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

struct AppGlyph: View {
    var name: String
    var endpoint = false
    var pid: Int32? = nil

    private struct IconRequest: Equatable {
        var name: String
        var pid: Int32?
    }

    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image, !endpoint {
                Image(nsImage: image).resizable().scaledToFit().frame(width: 27, height: 27)
            } else {
                Image(systemName: endpoint ? "globe" : "app.dashed")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(endpoint ? Ink.blue : Ink.dim)
                    .frame(width: 29, height: 29)
                    .background((endpoint ? Ink.blue : Ink.dim).opacity(0.09), in: RoundedRectangle(cornerRadius: 7))
            }
        }
        .frame(width: 30, height: 30)
        .accessibilityHidden(true)
        .task(id: IconRequest(name: name, pid: pid)) {
            image = endpoint ? nil : AppIconCatalog.shared.icon(name: name, pid: pid)
        }
    }
}
