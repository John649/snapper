import AppKit

enum Settings {
    static let defaults: UserDefaults = {
        let defaults = UserDefaults.standard
        defaults.register(defaults: ["previewMacScreenshots": true, "recordSound": true])
        return defaults
    }()

    /// Also preview and copy what Cmd + Shift + 3, 4 and 5 save to the Desktop.
    static var previewMacScreenshots: Bool {
        get { defaults.bool(forKey: "previewMacScreenshots") }
        set { defaults.set(newValue, forKey: "previewMacScreenshots") }
    }

    static var recordingFormat: RecordingFormat {
        get { defaults.string(forKey: "recordingFormat").flatMap(RecordingFormat.init) ?? .mp4 }
        set { defaults.set(newValue.rawValue, forKey: "recordingFormat") }
    }

    static var recordSound: Bool {
        get { defaults.bool(forKey: "recordSound") }
        set { defaults.set(newValue, forKey: "recordSound") }
    }
}
