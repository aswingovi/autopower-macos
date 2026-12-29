import Foundation

public enum PowerManagerError: LocalizedError, Equatable {
    case authorizationRequired
    case commandFailed(exitCode: Int32, message: String)
    case invalidUsername
    case authorizationCancelled

    public var errorDescription: String? {
        switch self {
        case .authorizationRequired:
            return "One-time power control authorization is required to run pmset without prompting for a password."
        case .commandFailed(let exitCode, let message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "pmset failed with exit code \(exitCode)."
            }
            return "pmset failed (exit \(exitCode)): \(trimmed)"
        case .invalidUsername:
            return "Unable to validate the current macOS username for sudoers authorization."
        case .authorizationCancelled:
            return "Administrator authorization was cancelled."
        }
    }
}

public protocol PowerManaging: AnyObject {
    func readCurrentState() -> PowerModeSnapshot
    func isAuthorizedForPowerControl() -> Bool
    func setBatteryPowerMode(_ mode: PowerMode) throws
    func installOneTimeAuthorization() throws
    func revokeOneTimeAuthorization() throws
}

public enum PmsetParser {
    /// Parses output from `pmset -g custom` to extract `lowpowermode` for Battery Power and AC Power.
    public static func parseCustomOutput(_ output: String) -> (battery: PowerMode?, ac: PowerMode?) {
        enum Section {
            case none
            case battery
            case ac
        }

        var currentSection: Section = .none
        var batteryMode: PowerMode?
        var acMode: PowerMode?

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Battery Power:") {
                currentSection = .battery
                continue
            } else if line.hasPrefix("AC Power:") {
                currentSection = .ac
                continue
            }

            let tokens = line.split(whereSeparator: \.isWhitespace)
            guard tokens.count >= 2, tokens[0] == "lowpowermode" else { continue }

            let mode: PowerMode?
            switch tokens[1] {
            case "0":
                mode = .normal
            case "1":
                mode = .lowPower
            default:
                mode = nil
            }

            switch currentSection {
            case .battery:
                batteryMode = mode
            case .ac:
                acMode = mode
            case .none:
                break
            }
        }

        return (batteryMode, acMode)
    }
}

public final class SystemPowerManager: PowerManaging {
    public static let sudoersFilePath = "/etc/sudoers.d/autopower"
    private let logger: DiagnosticsLogger

    public init(logger: DiagnosticsLogger = .shared) {
        self.logger = logger
    }

    public func readCurrentState() -> PowerModeSnapshot {
        let systemLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let result = runProcess(executable: "/usr/bin/pmset", arguments: ["-g", "custom"])
        if result.exitCode == 0 {
            let parsed = PmsetParser.parseCustomOutput(result.stdout)
            return PowerModeSnapshot(
                batteryMode: parsed.battery,
                acMode: parsed.ac,
                systemLowPowerEnabled: systemLowPower
            )
        } else {
            logger.warning("Failed to read pmset -g custom (exit \(result.exitCode)): \(result.stderr)")
            return PowerModeSnapshot(
                batteryMode: nil,
                acMode: nil,
                systemLowPowerEnabled: systemLowPower
            )
        }
    }

    public func isAuthorizedForPowerControl() -> Bool {
        // Verify non-interactive sudo permits both exact pmset commands without executing them.
        let checkNormal = runProcess(
            executable: "/usr/bin/sudo",
            arguments: ["-n", "-l", "/usr/bin/pmset", "-b", "lowpowermode", "0"]
        )
        guard checkNormal.exitCode == 0 else { return false }

        let checkLow = runProcess(
            executable: "/usr/bin/sudo",
            arguments: ["-n", "-l", "/usr/bin/pmset", "-b", "lowpowermode", "1"]
        )
        return checkLow.exitCode == 0
    }

    public func setBatteryPowerMode(_ mode: PowerMode) throws {
        let result = runProcess(
            executable: "/usr/bin/sudo",
            arguments: ["-n", "/usr/bin/pmset", "-b", "lowpowermode", mode.pmsetValue]
        )
        if result.exitCode == 0 {
            logger.info("Executed: sudo -n /usr/bin/pmset -b lowpowermode \(mode.pmsetValue)")
            return
        }

        let lowerStderr = result.stderr.lowercased()
        if lowerStderr.contains("password is required")
            || lowerStderr.contains("a password is required")
            || lowerStderr.contains("not allowed to execute")
            || lowerStderr.contains("interactive authentication") {
            logger.warning("Power control authorization missing when setting \(mode.displayName).")
            throw PowerManagerError.authorizationRequired
        }

        logger.error("Failed to set \(mode.displayName) (exit \(result.exitCode)): \(result.stderr)")
        throw PowerManagerError.commandFailed(exitCode: result.exitCode, message: result.stderr)
    }

    public func installOneTimeAuthorization() throws {
        let username = NSUserName()
        guard Self.isValidUsername(username) else {
            throw PowerManagerError.invalidUsername
        }

        let ruleLine = "\(username) ALL=(root) NOPASSWD: /usr/bin/pmset -b lowpowermode 0, /usr/bin/pmset -b lowpowermode 1"
        let shellScript = """
        set -euo pipefail
        TMP_FILE=$(/usr/bin/mktemp /tmp/autopower-sudoers.XXXXXX)
        trap '/bin/rm -f "$TMP_FILE"' EXIT
        /bin/cat <<'EOF' > "$TMP_FILE"
        # AutoPower: allow passwordless toggling of battery Low Power Mode only
        \(ruleLine)
        EOF
        /bin/chmod 0440 "$TMP_FILE"
        /usr/sbin/chown root:wheel "$TMP_FILE"
        /usr/sbin/visudo -cf "$TMP_FILE"
        /bin/mkdir -p /etc/sudoers.d
        /bin/mv "$TMP_FILE" \(Self.sudoersFilePath)
        /bin/chmod 0440 \(Self.sudoersFilePath)
        /usr/sbin/chown root:wheel \(Self.sudoersFilePath)
        """

        try runAdminShellScript(shellScript)
        logger.info("Installed one-time power control authorization at \(Self.sudoersFilePath) for user '\(username)'.")
    }

    public func revokeOneTimeAuthorization() throws {
        let shellScript = "/bin/rm -f \(Self.sudoersFilePath)"
        try runAdminShellScript(shellScript)
        logger.info("Revoked one-time power control authorization (\(Self.sudoersFilePath)).")
    }

    public static func isValidUsername(_ username: String) -> Bool {
        guard !username.isEmpty, username.count <= 64 else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return username.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private func runAdminShellScript(_ shellScript: String) throws {
        let escaped = shellScript
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")

        let appleScript = "do shell script \"\(escaped)\" with administrator privileges"
        let result = runProcess(executable: "/usr/bin/osascript", arguments: ["-e", appleScript])
        if result.exitCode == 0 {
            return
        }
        if result.stderr.contains("(-128)") || result.stderr.lowercased().contains("user canceled") {
            throw PowerManagerError.authorizationCancelled
        }
        throw PowerManagerError.commandFailed(exitCode: result.exitCode, message: result.stderr)
    }

    private func runProcess(executable: String, arguments: [String]) -> (exitCode: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            return (-1, "", error.localizedDescription)
        }

        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
        let stderr = String(data: stderrData, encoding: .utf8) ?? ""
        return (process.terminationStatus, stdout, stderr)
    }
}
