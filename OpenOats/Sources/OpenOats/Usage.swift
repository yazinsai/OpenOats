import Foundation

/// Anonymous usage counts, sent to OpenOats' PostHog project: a random ID made on this Mac, the app version, the Mac's
/// language and region settings, and for each recording its length and language. Never audio, text, titles, names or
/// accounts; the project discards IP addresses. "Share anonymous usage stats" in Settings › Advanced turns it off.
@MainActor
enum Usage {
    static func send(_ event: String, _ properties: [String: Any] = [:]) {
        // Skipped unbundled (`swift run`) and in UI tests.
        guard Bundle.main.bundleIdentifier != nil, ProcessInfo.processInfo.environment["OPENOATS_UI_TEST"] == nil,
              AppModel.shared.settings.load().shareUsage else { return }
        var props = properties
        props["app_version"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        props["macos"] = ProcessInfo.processInfo.operatingSystemVersionString
        props["region"] = Locale.current.region?.identifier
        props["system_language"] = Locale.preferredLanguages.first
        props["$geoip_disable"] = true
        props["$process_person_profile"] = false
        let body: [String: Any] = ["api_key": "phc_oYcCBdeiaGyE4Pka2pQjMWFShxFDx2P6i4SWYF7YrzJm", "event": event,
                                   "distinct_id": id, "properties": props]
        var request = URLRequest(url: URL(string: "https://us.i.posthog.com/i/v0/e/")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        URLSession.shared.dataTask(with: request).resume() // ponytail: offline events are dropped, queue them if counts look low
    }

    private static var id: String {
        if let id = UserDefaults.standard.string(forKey: "usageID") { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: "usageID")
        return id
    }
}
