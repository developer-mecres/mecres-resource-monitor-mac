// Which processes are part of macOS, and which belong to somebody else.
//
// macOS keeps its own programs on a sealed, read-only volume (/System, /usr,
// /bin, /sbin): nobody else can put a file there, so the place is the proof.
// Anywhere else (/Library, /private/var) a file has to carry Apple's own
// signature. A name alone is never enough: anyone can call a program mds.
// The app reads the signatures (CodeReader.swift); the rules here are pure.

import Foundation

/// What the app read from a program's signature.
public struct CodeFacts: Equatable, Sendable {
    /// Signed by Apple as its own software. Nil when it couldn't be checked,
    /// or wasn't asked because the program's place already decides it.
    public var apple: Bool?
    /// The developer's team id ("H7UGFBUGV6"), the same for everything one
    /// company signs. Apple's own software has none.
    public var team: String?
    public init(apple: Bool?, team: String?) { self.apple = apple; self.team = team }
}

public enum ProcessOrigin {
    /// Only macOS itself can put files here.
    static let sealed = ["/System/", "/usr/", "/bin/", "/sbin/"]
    static let notSealed = ["/usr/local/", "/System/Volumes/Data/"]
    /// macOS keeps some of its own programs here, but others can write to
    /// (parts of) these too.
    static let mostlyApples = ["/Library/Apple/", "/private/var/db/"]
    static let dataVolume = "/System/Volumes/Data"

    /// The usual name of a path: the data volume is also reachable under
    /// /System, and its files are not part of macOS.
    public static func normalized(_ path: String) -> String {
        path.hasPrefix(dataVolume + "/") ? String(path.dropFirst(dataVolume.count)) : path
    }

    static func isSealed(_ path: String) -> Bool {
        sealed.contains { path.hasPrefix($0) } && !notSealed.contains { path.hasPrefix($0) }
    }

    /// Whether Apple's signature would make this program part of macOS, so
    /// it's worth checking. Developer tools and apps are not macOS.
    public static func mustProve(_ rawPath: String) -> Bool {
        let path = normalized(rawPath)
        return (path.hasPrefix("/Library/") && !path.hasPrefix("/Library/Developer/")) || path.hasPrefix("/private/var/db/")
    }

    /// Whether a program's signature tells anything its place doesn't.
    public static func needsCheck(_ rawPath: String) -> Bool {
        let path = normalized(rawPath)
        return path.hasPrefix("/") && !isSealed(path)
    }

    /// Whether a program is part of macOS. `code` is nil until it's checked.
    static func isSystem(_ path: String, code: CodeFacts?) -> Bool {
        if isSealed(path) { return true }
        guard mustProve(path) else { return false }
        if let apple = code?.apple { return apple }
        // Not checked yet: macOS where that is likely, for the moment it
        // takes. Couldn't be checked: only in the folder macOS protects.
        return code == nil ? mostlyApples.contains { path.hasPrefix($0) } : path.hasPrefix("/Library/Apple/")
    }

    /// Command line tools that apps start for themselves (zsh, python3):
    /// they count as the app's, and as macOS when no app started them.
    static func isTool(_ path: String) -> Bool { path.hasPrefix("/bin/") || path.hasPrefix("/usr/bin/") }

    /// macOS processes by name, for the rare one whose path macOS won't tell.
    /// Updated with each release. Lower case.
    static let knownNames: Set<String> = [
        "accountsd", "airportd", "amfid", "analyticsd", "apfsd", "apsd", "aslmanager", "audioaccessoryd", "audioclocksyncd", "autofsd",
        "backgroundtaskmanagementd", "backupd", "biomed", "biometrickitd", "bluetoothd", "cfprefsd", "cloudd", "colorsyncd", "configd",
        "containermanagerd", "contextstored", "coreaudiod", "corebrightnessd", "coreduetd", "coreservicesd", "corespotlightd", "cryptexd",
        "csnameddatad", "dasd", "diskarbitrationd", "diskmanagementd", "distnoted", "dock", "duetexpertd", "endpointsecurityd", "findmydeviced",
        "fseventsd", "gamepolicyd", "hidd", "iconservicesagent", "identityservicesd", "installd", "kernel_task", "kernelmanagerd", "keybagd",
        "launchd", "launchservicesd", "locationd", "logd", "loginwindow", "lsd", "mdnsresponder", "mdnsresponderhelper", "mds", "mds_stores",
        "mdworker", "mdworker_shared", "mediaremoted", "mobileassetd", "nehelper", "nesessionmanager", "netbiosd", "networkd", "notifyd",
        "nsurlsessiond", "opendirectoryd", "pboard", "powerd", "rapportd", "remoted", "remotemanagementd", "revisiond", "runningboardd",
        "sandboxd", "secd", "securityd", "securityd_service", "sharingd", "smd", "softwareupdated", "spindump", "storagekitd", "symptomsd",
        "syslogd", "sysmond", "syspolicyd", "systemstats", "systemuiserver", "tccd", "thermalmonitord", "timed", "trustd", "tzd", "usbd",
        "usermanagerd", "usernoted", "watchdogd", "wifid", "wifivelocityd", "windowmanager", "windowserver", "xprotectservice",
    ]
}
