// The suggestion under an alert's details on the Activity screen: what the
// user can do next, with a button where one helps (owner, 21 Dec).

public enum SuggestionAction: String, Equatable, Sendable {
    case openFullDiskAccess, openMemory, openCPU, openDisks, openNetwork
}

public struct Suggestion: Equatable, Sendable {
    public var text: String
    public var button: String?
    public var action: SuggestionAction?

    public init(text: String, button: String? = nil, action: SuggestionAction? = nil) {
        self.text = text
        self.button = button
        self.action = action
    }
}

public enum Suggestions {
    public static let repo = "https://github.com/developer-mecres/mecres-resource-monitor-mac"
    /// System Settings > Privacy & Security > Full Disk Access.
    public static let fullDiskAccessURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"

    static let noFolder = "Couldn't name the folder"
    static let noApp = "Unknown app"

    /// A storage spike that couldn't name the folder, or couldn't name the
    /// exact app (only a likely one, or none).
    public static func lacksSource(_ e: Entry) -> Bool {
        guard e.kind == .storageSpike else { return false }
        // The swap files: both what grew and why are known.
        if e.details.contains(where: { $0.label == "Because of" }) { return false }
        let folder = e.details.first { $0.label == "Folder" }?.value
        let app = e.details.first { $0.label == "Written by" }?.value
        let noFolder = folder == nil || folder == Suggestions.noFolder || folder?.isEmpty == true
        let noApp = app == nil || app == Suggestions.noApp || app?.isEmpty == true
        return noFolder || noApp
    }

    /// What the Network tab says where the others show an alert.
    public static let network = Suggestion(
        text: "There are no network alerts. The Network screen shows who uses the network now. What macOS doesn't "
            + "count per app, such as very short connections, is under \"Everything else\".",
        button: "Open Network", action: .openNetwork)

    public static func forEntry(_ e: Entry, hasFullDiskAccess: Bool) -> Suggestion {
        switch e.kind {
        case .storageSpike:
            guard lacksSource(e) else {
                return Suggestion(text: "The Disks screen shows the biggest folders on this drive, so you can see what grew.",
                                  button: "Open Disks", action: .openDisks)
            }
            if hasFullDiskAccess {
                return Suggestion(text: "Full Disk Access is on, so new alerts can name the folder. Naming the exact app that wrote "
                                      + "the files needs Apple's Endpoint Security permission, which the app doesn't have yet, so it "
                                      + "names the app that most likely did it. The Disks screen shows the biggest folders now.",
                                  button: "Open Disks", action: .openDisks)
            }
            return Suggestion(text: "To see which folder grew and which app caused it, give Mecres Resource Monitor Full Disk Access "
                                  + "(System Settings > Privacy & Security > Full Disk Access). The app never changes any setting on "
                                  + "your Mac. Its source code is public at \(repo) and is scanned with Semgrep before every release.",
                              button: "Open Full Disk Access settings", action: .openFullDiskAccess)
        case .storage:
            return Suggestion(text: "This drive is nearly full. The Disks screen lists its folders by size, biggest first, so you "
                                  + "can find what to clean up or move.",
                              button: "Open Disks", action: .openDisks)
        case .memory, .memorySpike:
            return Suggestion(text: "The Memory screen lists every app by the memory it uses now, biggest first. Quitting or "
                                  + "restarting the biggest ones frees memory.",
                              button: "Open Memory", action: .openMemory)
        case .cpu, .cpuSpike:
            return Suggestion(text: "The CPU screen lists what is busy right now, so you can see which app is using the processor. "
                                  + "Quitting or restarting it brings the CPU use down.",
                              button: "Open CPU", action: .openCPU)
        case .network:
            return Suggestion(text: "This alert is from an older version: the app no longer gives network alerts. The Network "
                                  + "screen shows the current download and upload speed.",
                              button: "Open Network", action: .openNetwork)
        }
    }
}
