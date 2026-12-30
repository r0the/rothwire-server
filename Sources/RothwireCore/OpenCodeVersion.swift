import Foundation

/// A parsed OpenCode version. Build metadata is ignored for comparison, while
/// prerelease versions are ordered before the corresponding stable release.
struct OpenCodeVersion: Equatable, Comparable, Sendable {
    let components: [Int]
    let prerelease: [String]

    static func parse(_ text: String) -> OpenCodeVersion? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("v") || value.hasPrefix("V") {
            value.removeFirst()
        }

        let withoutBuild = value.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)
            .first.map(String.init) ?? ""
        let coreAndPrerelease = withoutBuild.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let core = coreAndPrerelease.first.map(String.init) ?? ""
        let pieces = core.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        let numbers = pieces.compactMap { Int($0) }
        guard (1...3).contains(pieces.count),
              pieces.allSatisfy({ piece in
                  !piece.isEmpty && piece.allSatisfy { $0.isNumber }
              }),
              numbers.count == pieces.count else {
            return nil
        }
        let normalized = numbers + Array(repeating: 0, count: 3 - numbers.count)

        var prerelease: [String] = []
        if coreAndPrerelease.count > 1 {
            let text = String(coreAndPrerelease[1])
            guard !text.isEmpty else { return nil }
            prerelease = text.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard prerelease.allSatisfy({ identifier in
                !identifier.isEmpty && identifier.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
            }) else {
                return nil
            }
            // Numeric prerelease identifiers must not contain leading zeroes.
            for identifier in prerelease where identifier.count > 1
                && identifier.hasPrefix("0")
                && identifier.allSatisfy({ $0.isNumber }) {
                return nil
            }
        }
        return OpenCodeVersion(components: normalized, prerelease: prerelease)
    }

    var description: String {
        var value = components.map(String.init).joined(separator: ".")
        if !prerelease.isEmpty {
            value += "-" + prerelease.joined(separator: ".")
        }
        return value
    }

    static func < (lhs: OpenCodeVersion, rhs: OpenCodeVersion) -> Bool {
        for index in 0..<3 {
            if lhs.components[index] != rhs.components[index] {
                return lhs.components[index] < rhs.components[index]
            }
        }
        if lhs.prerelease.isEmpty || rhs.prerelease.isEmpty {
            // A stable release is newer than its prereleases.
            return !lhs.prerelease.isEmpty && rhs.prerelease.isEmpty
        }
        return comparePrerelease(lhs.prerelease, rhs.prerelease) == .orderedAscending
    }

    private static func comparePrerelease(_ lhs: [String], _ rhs: [String]) -> ComparisonResult {
        for index in 0..<max(lhs.count, rhs.count) {
            if index >= lhs.count { return .orderedAscending }
            if index >= rhs.count { return .orderedDescending }
            let left = lhs[index]
            let right = rhs[index]
            let leftNumeric = left.allSatisfy { $0.isNumber }
            let rightNumeric = right.allSatisfy { $0.isNumber }

            if leftNumeric && rightNumeric {
                // Leading zeroes were rejected by `parse`, so length and then
                // lexicographic order are sufficient for arbitrary-size numbers.
                if left.count != right.count {
                    return left.count < right.count ? .orderedAscending : .orderedDescending
                }
                if left != right {
                    return left < right ? .orderedAscending : .orderedDescending
                }
                continue
            }
            if leftNumeric != rightNumeric {
                return leftNumeric ? .orderedAscending : .orderedDescending
            }
            if left != right {
                return left < right ? .orderedAscending : .orderedDescending
            }
        }
        return .orderedSame
    }
}

enum OpenCodeVersionStatus: Equatable, Sendable {
    case checked(installed: OpenCodeVersion, latest: OpenCodeVersion)
    case failed(message: String)
}

enum OpenCodeVersionChecker {
    private struct LatestResponse: Decodable {
        let version: String
    }

    /// Executes both bounded commands. No command output is included in the
    /// failure message, since command output may contain local paths.
    static func check(runner: CommandRunning) -> OpenCodeVersionStatus {
        let installedResult = runner.run("/usr/bin/env", ["opencode", "--version"], timeout: 3)
        guard installedResult.ok, let installed = parseInstalledVersion(installedResult.stdout) else {
            return .failed(message: "Installierte Version nicht ermittelbar.")
        }

        let latestResult = runner.run(
            "/usr/bin/curl",
            ["-fsS", "-m", "5", OpenCode.latestVersionURL],
            timeout: 7
        )
        guard latestResult.ok else {
            return .failed(message: "Aktuelle Version nicht abrufbar.")
        }
        guard let data = latestResult.stdout.data(using: .utf8),
              let response = try? JSONDecoder().decode(LatestResponse.self, from: data),
              let latest = OpenCodeVersion.parse(response.version) else {
            return .failed(message: "Antwort des Versionsendpunkts ungültig.")
        }
        return .checked(installed: installed, latest: latest)
    }

    private static func parseInstalledVersion(_ output: String) -> OpenCodeVersion? {
        // Depending on the installation method, the command prints either
        // `v2.7.0` or a line containing the version as its last token.
        for token in output.split(whereSeparator: { $0.isWhitespace }).reversed() {
            if let version = OpenCodeVersion.parse(String(token)) {
                return version
            }
        }
        return nil
    }
}

/// A small in-memory cache shared by evaluations of one `CheckEvaluator`.
/// The lock also coalesces concurrent callers, so a fresh result is reused
/// without running either command again.
final class OpenCodeVersionCache: @unchecked Sendable {
    private struct Entry {
        let status: OpenCodeVersionStatus
        let checkedAt: Date
    }

    private let lock = NSLock()
    private let refreshInterval: TimeInterval
    private var entry: Entry?

    init(refreshInterval: TimeInterval = 300) {
        self.refreshInterval = max(1, refreshInterval)
    }

    func status(runner: CommandRunning, now: Date) -> OpenCodeVersionStatus {
        lock.lock()
        defer { lock.unlock() }
        if let entry, now.timeIntervalSince(entry.checkedAt) < refreshInterval {
            return entry.status
        }
        // Both commands have their own deadlines. Holding the lock during the
        // check prevents concurrent evaluations from starting duplicate probes.
        let status = OpenCodeVersionChecker.check(runner: runner)
        entry = Entry(status: status, checkedAt: now)
        return status
    }
}
