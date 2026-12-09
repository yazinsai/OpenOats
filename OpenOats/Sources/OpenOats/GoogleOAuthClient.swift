import OatsCore

/// OpenOats' OAuth client (a "Desktop app" client in Google Cloud). An installed app can't keep its client secret
/// secret; Google's flow for these relies on PKCE and the loopback redirect instead. Until both are filled in,
/// Settings hides the Google account.
enum GoogleOAuthClient {
    static let clientID = "REPLACE_ME"
    static let clientSecret = "REPLACE_ME"

    static var configured: Bool { clientID != "REPLACE_ME" && clientSecret != "REPLACE_ME" }

    static let account = GoogleAccount(clientID: clientID, clientSecret: clientSecret)
}
