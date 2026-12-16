//
//  AppInfo.swift
//  CloudTune
//
//  App-wide facts shown to users (Settings → About) and sent to web services.
//

import Foundation

enum AppInfo {
    #warning("Set AppInfo.supportEmail to the real support address before release")
    /// Shown in Settings and on the App Store, and sent to MusicBrainz so they can reach us.
    static let supportEmail = "support@example.com"

    /// Public pages (GitHub Pages, from `docs/` on main).
    static let privacyPolicyURL = URL(string: "https://roberthoust.github.io/CloudTune/privacy/")
    static let supportURL = URL(string: "https://roberthoust.github.io/CloudTune/support/")

    /// The App Store ID (digits from the app's App Store link). Set once the app is live;
    /// the "Rate CloudTune" row is hidden until then.
    static let appStoreID: String? = nil

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }

    /// Opens the App Store's "write a review" page.
    static var reviewURL: URL? {
        appStoreID.flatMap { URL(string: "https://apps.apple.com/app/id\($0)?action=write-review") }
    }

    /// MusicBrainz asks every app to identify itself with a name, version and contact.
    static var userAgent: String {
        "CloudTune/\(version) ( \(supportEmail) )"
    }
}
