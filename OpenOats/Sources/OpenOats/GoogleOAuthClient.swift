import Foundation
import OatsCore

/// OpenOats' OAuth client (a "Desktop app" client in Google Cloud). An installed app can't keep its client secret
/// secret; Google's flow for these relies on PKCE and the loopback redirect instead. The secret still stays out of
/// git: the build stamps it into Info.plist from `GOOGLE_CLIENT_SECRET`. Builds without it hide the Google account.
enum GoogleOAuthClient {
    static let clientID = "401056355631-otg8vgo1n1n4tk5on19kqn71ui0bsgme.apps.googleusercontent.com"
    static let clientSecret = Bundle.main.object(forInfoDictionaryKey: "GoogleClientSecret") as? String ?? ""

    static var configured: Bool { !clientSecret.isEmpty }

    static let account = GoogleAccount(clientID: clientID, clientSecret: clientSecret)
}
