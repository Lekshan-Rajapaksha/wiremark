import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AppIconCatalog {
    static let shared = AppIconCatalog()

    private let images = NSCache<NSString, NSImage>()
    private lazy var genericApplication = NSWorkspace.shared.icon(for: .applicationBundle).tiffRepresentation
    private var knownLocations: [String: URL] = [:]
    private var historicalOwners: [String: Set<String>] = [:]
    private var misses: [URL: Date] = [:]
    private var installedApps: Task<[InstalledApp], Never>?
    private nonisolated static let applicationDirectories = [
        URL(fileURLWithPath: "/Applications"),
        URL(fileURLWithPath: "/Applications/Utilities"),
        URL(fileURLWithPath: "/System/Applications"),
        URL(fileURLWithPath: "/System/Applications/Utilities"),
        URL(fileURLWithPath: "/System/Library/CoreServices/Applications"),
        URL(fileURLWithPath: "/System/Cryptexes/App/System/Applications"),
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
    ]

    private struct InstalledApp: Sendable {
        var url: URL
        var names: [String]
    }

    private init() { images.countLimit = 180 }

    func observe(_ applications: [String: ProcessAppLocation]) {
        for (key, location) in applications {
            knownLocations[location.identifier] = location.url
            historicalOwners[AppIdentity(stored: key).processName, default: []].insert(location.identifier)
        }
        if knownLocations.count > 500 || historicalOwners.count > 1_000 {
            knownLocations = Dictionary(applications.values.map { ($0.identifier, $0.url) },
                                        uniquingKeysWith: { first, _ in first })
            historicalOwners = [:]
            for (key, location) in applications {
                historicalOwners[AppIdentity(stored: key).processName, default: []].insert(location.identifier)
            }
        }
    }

    func icon(name: String, pid: Int32?) async -> NSImage? {
        let identity = AppIdentity(stored: name)
        if let identifier = identity.bundleIdentifier {
            return appIcon(for: identifier)
        }
        if let pid, let running = NSRunningApplication(processIdentifier: pid),
           let url = running.bundleURL, names(for: running).contains(where: { Self.matches(identity.processName, $0) }) {
            return icon(at: ProcessAppResolver.ownerApp(containing: url) ?? url)
        }
        if let owners = historicalOwners[identity.processName] {
            if owners.count == 1, let identifier = owners.first, let found = appIcon(for: identifier) {
                return found
            }
            if owners.count > 1 { return nil }
        }

        let workspace = NSWorkspace.shared
        if identity.processName.contains("."), let url = workspace.urlForApplication(withBundleIdentifier: identity.processName) {
            return icon(at: url)
        }
        let runningMatches = workspace.runningApplications.compactMap { running -> URL? in
            guard let url = running.bundleURL, names(for: running).contains(where: { Self.matches(identity.processName, $0) })
            else { return nil }
            return ProcessAppResolver.ownerApp(containing: url) ?? url
        }
        if let url = unique(runningMatches), let found = icon(at: url) { return found }
        if runningMatches.isEmpty, let url = directApp(named: identity.processName), let found = icon(at: url) {
            return found
        }
        if let url = await installedMatch(name: identity.processName), !Task.isCancelled {
            return icon(at: url)
        }
        return nil
    }

    private func appIcon(for identifier: String) -> NSImage? {
        if let url = knownLocations[identifier], let found = icon(at: url) { return found }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
        let candidates = [running.first?.bundleURL, NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier)]
        for case let url? in candidates {
            if let found = icon(at: url) { return found }
        }
        return running.lazy.compactMap(\.icon).first { isAppIcon($0) }
    }

    private func icon(at url: URL) -> NSImage? {
        let cacheKey = url.path as NSString
        if let found = images.object(forKey: cacheKey) { return found }
        if let failed = misses[url], Date.now.timeIntervalSince(failed) < 90 { return nil }
        guard let bundle = Bundle(url: url) else { return nil }

        // The declared resource also works for installed apps that are closed.
        if let file = bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
           !file.isEmpty, !file.contains("/"),
           let resource = bundle.url(forResource: file, withExtension: nil)
               ?? bundle.url(forResource: file, withExtension: "icns"),
           let icon = NSImage(contentsOf: resource), icon.isValid {
            images.setObject(icon, forKey: cacheKey)
            return icon
        }

        let workspaceIcon = NSWorkspace.shared.icon(forFile: url.path)
        if isAppIcon(workspaceIcon) {
            images.setObject(workspaceIcon, forKey: cacheKey)
            return workspaceIcon
        }
        if misses.count >= 180 { misses = misses.filter { Date.now.timeIntervalSince($0.value) < 90 } }
        misses[url] = .now
        return nil
    }

    private func isAppIcon(_ image: NSImage) -> Bool {
        guard let representation = image.tiffRepresentation else { return false }
        return representation != genericApplication
    }

    private func names(for running: NSRunningApplication) -> [String] {
        [running.localizedName, running.executableURL?.lastPathComponent,
         running.bundleURL?.deletingPathExtension().lastPathComponent, running.bundleIdentifier,
         running.bundleIdentifier?.split(separator: ".").last.map(String.init)].compactMap { $0 }
    }

    private func installedMatch(name: String) async -> URL? {
        if installedApps == nil {
            installedApps = Task.detached(priority: .utility) { Self.loadInstalledApps() }
        }
        let apps = await installedApps?.value ?? []
        let exact = apps.filter { $0.names.contains(where: { name.caseInsensitiveCompare($0) == .orderedSame }) }
        if !exact.isEmpty { return unique(exact.map(\.url)) }
        return unique(apps.filter { $0.names.contains(where: { Self.matches(name, $0) }) }.map(\.url))
    }

    private func directApp(named name: String) -> URL? {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return nil }
        let candidates = Self.applicationDirectories.map { $0.appendingPathComponent(name + ".app", isDirectory: true) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        return unique(candidates)
    }

    private func unique(_ urls: [URL]) -> URL? {
        let matches = Set(urls.map { $0.resolvingSymlinksInPath().standardizedFileURL })
        return matches.count == 1 ? matches.first : nil
    }

    nonisolated static func matches(_ processName: String, _ candidate: String) -> Bool {
        if processName.caseInsensitiveCompare(candidate) == .orderedSame { return true }
        return processName.count >= 15 && candidate.lowercased().hasPrefix(processName.lowercased())
    }

    private nonisolated static func loadInstalledApps() -> [InstalledApp] {
        // Stay within app folders and skip packages, including nested helper apps.
        let manager = FileManager.default
        return applicationDirectories.flatMap { directory -> [InstalledApp] in
            let files = (try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                          options: [.skipsHiddenFiles])) ?? []
            return files.compactMap { url in
                guard url.pathExtension.lowercased() == "app", let bundle = Bundle(url: url) else { return nil }
                let identifier = bundle.bundleIdentifier
                let names = [url.deletingPathExtension().lastPathComponent, identifier,
                             identifier?.split(separator: ".").last.map(String.init),
                             bundle.object(forInfoDictionaryKey: "CFBundleExecutable") as? String,
                             bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
                             bundle.object(forInfoDictionaryKey: "CFBundleName") as? String].compactMap { $0 }
                return InstalledApp(url: url, names: names)
            }
        }
    }
}

struct AppGlyph: View {
    var name: String
    var endpoint = false
    var pid: Int32? = nil

    private struct IconRequest: Equatable {
        var name: String
        var endpoint: Bool
        var pid: Int32?
    }

    @State private var image: NSImage?
    @State private var imageName: String?

    var body: some View {
        Group {
            if let image, imageName == name, !endpoint {
                Image(nsImage: image).resizable().scaledToFit()
                    .frame(width: 27, height: 27)
            } else {
                Image(systemName: endpoint ? "globe" : "terminal")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(endpoint ? Ink.blue : Ink.dim)
                    .frame(width: 29, height: 29)
                    .background((endpoint ? Ink.blue : Ink.dim).opacity(0.09), in: RoundedRectangle(cornerRadius: 7))
            }
        }
        .frame(width: 30, height: 30)
        .accessibilityHidden(true)
        .task(id: IconRequest(name: name, endpoint: endpoint, pid: pid)) {
            let requested = name
            let resolved = endpoint ? nil : await AppIconCatalog.shared.icon(name: name, pid: pid)
            guard !Task.isCancelled else { return }
            image = resolved
            imageName = requested
        }
    }
}
