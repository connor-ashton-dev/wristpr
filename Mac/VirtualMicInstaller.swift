import Foundation

/// Installs the Wristpr virtual mic that ships inside the app (built by Driver/build.sh).
enum VirtualMicInstaller {
    static let installedURL = URL(fileURLWithPath: "/Library/Audio/Plug-Ins/HAL/Wristpr.driver")

    static var isInstalled: Bool { FileManager.default.fileExists(atPath: installedURL.path) }

    /// Copies the bundled driver into place and restarts Core Audio, after macOS asks for an admin password.
    /// Returns nil on success, or why it failed. Cancelling the password prompt counts as a failure.
    static func install() -> String? {
        guard let bundled = Bundle.main.url(forResource: "Wristpr", withExtension: "driver") else {
            return "This build of the app doesn't include the driver."
        }
        let command = [
            "rm -rf \(quoted(installedURL.path))",
            "cp -R \(quoted(bundled.path)) \(quoted(installedURL.path))",
            // Core Audio restarts on its own; killall only fails if it happens to be between restarts.
            "(killall coreaudiod || true)",
        ].joined(separator: " && ")
        var error: NSDictionary?
        NSAppleScript(source: "do shell script \"\(command)\" with administrator privileges")?.executeAndReturnError(&error)
        return error.map { $0[NSAppleScript.errorMessage] as? String ?? "Installation failed." }
    }

    /// Single-quotes a path for the shell, escaped again for the AppleScript string around it.
    private static func quoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\\\''") + "'"
    }
}
