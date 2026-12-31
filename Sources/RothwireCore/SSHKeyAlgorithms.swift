import Foundation

/// Counts the signature algorithms found in an authorized_keys file.
public struct SSHKeyAnalysis: Equatable, Sendable {
    public let postQuantumCount: Int
    public let classicalCount: Int
    public let unknownCount: Int

    public init(postQuantumCount: Int, classicalCount: Int, unknownCount: Int) {
        self.postQuantumCount = postQuantumCount
        self.classicalCount = classicalCount
        self.unknownCount = unknownCount
    }

    public var entryCount: Int {
        postQuantumCount + classicalCount + unknownCount
    }
}

/// Classification of OpenSSH public-key signature algorithms used in
/// authorized_keys. Key-exchange algorithms are intentionally not included:
/// they are negotiated by SSH and are not authorized_keys entry types.
public enum SSHKeyAlgorithms {
    public static let postQuantumAlgorithms: Set<String> = [
        "ssh-mldsa44-ed25519",
        "ssh-mldsa44-ed25519@openssh.com",
        "ssh-mldsa44-ed25519-cert",
        "ssh-mldsa44-ed25519-cert@openssh.com",
        "ssh-mldsa87-p384",
        "ssh-mldsa87-p384@openssh.com",
        "ssh-mldsa87-p384-cert",
        "ssh-mldsa87-p384-cert@openssh.com",
    ]

    public static let classicalAlgorithms: Set<String> = [
        "ssh-rsa",
        "ssh-rsa-cert-v01@openssh.com",
        "rsa-sha2-256",
        "rsa-sha2-512",
        "ssh-ed25519",
        "ssh-ed25519-cert-v01@openssh.com",
        "ecdsa-sha2-nistp256",
        "ecdsa-sha2-nistp256-cert-v01@openssh.com",
        "ecdsa-sha2-nistp384",
        "ecdsa-sha2-nistp384-cert-v01@openssh.com",
        "ecdsa-sha2-nistp521",
        "ecdsa-sha2-nistp521-cert-v01@openssh.com",
        "sk-ssh-ed25519@openssh.com",
        "sk-ecdsa-sha2-nistp256@openssh.com",
        "sk-ecdsa-sha2-nistp384@openssh.com",
    ]

    private static let knownAlgorithms = postQuantumAlgorithms.union(classicalAlgorithms)

    /// Extracts the algorithm token from one authorized_keys line. Options and
    /// markers may precede the algorithm; the base64 blob is used as a fallback
    /// landmark for unknown algorithm names.
    public static func algorithm(in line: String) -> String? {
        let tokens = line.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return nil }
        let blobIndex = tokens.firstIndex(where: isBase64Blob)
        let searchEnd = blobIndex ?? tokens.count
        for token in tokens.prefix(searchEnd) {
            let candidate = token.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if knownAlgorithms.contains(candidate) { return candidate }
        }
        if let blobIndex, blobIndex > 0 {
            let candidate = tokens[blobIndex - 1]
            if !candidate.hasPrefix("@") { return candidate }
        }
        return tokens.first { !$0.hasPrefix("@") }
    }

    public static func analyze(_ content: String) -> SSHKeyAnalysis {
        var postQuantum = 0
        var classical = 0
        var unknown = 0
        for rawLine in content.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            guard let algorithm = algorithm(in: line) else {
                unknown += 1
                continue
            }
            if postQuantumAlgorithms.contains(algorithm) {
                postQuantum += 1
            } else if classicalAlgorithms.contains(algorithm) {
                classical += 1
            } else {
                unknown += 1
            }
        }
        return SSHKeyAnalysis(
            postQuantumCount: postQuantum,
            classicalCount: classical,
            unknownCount: unknown
        )
    }

    private static func isBase64Blob(_ token: String) -> Bool {
        guard token.count >= 20 else { return false }
        let alphabet = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=")
        return token.unicodeScalars.allSatisfy { alphabet.contains($0) }
    }
}
