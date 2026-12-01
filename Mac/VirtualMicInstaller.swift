import Foundation
import Security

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
        guard bundleIsUntampered() else {
            return "Wrist Mic's files have changed since it was signed. Reinstall the app, then try again."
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

    /// Checks the app on disk, driver included, still matches the signature of the running app, so the root
    /// copy below installs what was signed. shortcut: a same-user attacker could still swap the driver between
    /// this check and the copy; a signed .pkg or privileged helper closes that, worth it before public releases.
    private static func bundleIsUntampered() -> Bool {
        var running: SecCode?, runningStatic: SecStaticCode?, onDisk: SecStaticCode?, requirement: SecRequirement?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
              SecCodeCopyStaticCode(running, [], &runningStatic) == errSecSuccess, let runningStatic,
              SecCodeCopyDesignatedRequirement(runningStatic, [], &requirement) == errSecSuccess,
              SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &onDisk) == errSecSuccess, let onDisk
        else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(onDisk, flags, requirement) == errSecSuccess
    }

    /// Single-quotes a path for the shell, escaped again for the AppleScript string around it.
    private static func quoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\\\''") + "'"
    }
}
