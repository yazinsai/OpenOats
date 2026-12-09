import Foundation
@testable import OatsCore
import Testing

/// The Google account's sign-in, Calendar events as `CalendarEvent`s, and what a Meeting still needs in Drive.
@Suite struct GoogleTests {
    @Test func pkceChallengeIsS256OfTheVerifier() {
        // RFC 7636 appendix B.
        let signIn = GoogleSignIn(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk", state: "s")
        #expect(signIn.challenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        #expect(GoogleSignIn().verifier.count == 43)
        #expect(GoogleSignIn().state != GoogleSignIn().state)
    }

    @Test func asksForExactlyTheTwoScopesOfflineWithPKCE() throws {
        let signIn = GoogleSignIn(verifier: "v", state: "st")
        let url = signIn.authorizationURL(clientID: "id.apps.googleusercontent.com", redirect: "http://127.0.0.1:5123")
        let items = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(url.absoluteString.hasPrefix("https://accounts.google.com/o/oauth2/v2/auth?"))
        #expect(items == [
            "client_id": "id.apps.googleusercontent.com", "redirect_uri": "http://127.0.0.1:5123", "response_type": "code",
            "scope": "https://www.googleapis.com/auth/calendar.events.readonly https://www.googleapis.com/auth/drive.file",
            "code_challenge": signIn.challenge, "code_challenge_method": "S256", "state": "st",
            "access_type": "offline", "prompt": "consent",
        ])
    }

    @Test func redirectGivesTheCodeOnlyForThisSignIn() throws {
        let signIn = GoogleSignIn(verifier: "v", state: "st")
        #expect(try signIn.code(fromRedirect: "/?state=st&code=4/0Ab-x&scope=a") == "4/0Ab-x")
        #expect(try signIn.code(fromRedirect: "/favicon.ico") == nil)
        #expect(throws: GoogleError.badRedirect) { try signIn.code(fromRedirect: "/?state=other&code=c") }
        #expect(throws: GoogleError.denied) { try signIn.code(fromRedirect: "/?error=access_denied&state=st") }
    }

    @Test func grantedScopesFollowWhatTheUserLeftTicked() {
        let both = "https://www.googleapis.com/auth/drive.file https://www.googleapis.com/auth/calendar.events.readonly"
        #expect(GoogleScope.granted(both) == [.calendar, .drive])
        #expect(GoogleScope.granted("https://www.googleapis.com/auth/drive.file") == [.drive])
        #expect(GoogleScope.granted("") == [])

        var google = GoogleSettings()
        google.calendarTitles = true
        google.driveCopy = true
        google.scopes = [.drive]
        #expect(!google.namesFromCalendar)
        #expect(google.copiesToDrive)
    }

    @Test func settingsWithoutGoogleDecodeToOff() throws {
        let settings = try JSONDecoder().decode(OatsCore.Settings.self, from: Data("{}".utf8))
        #expect(settings.google == GoogleSettings())
        #expect(settings.google.driveFolderName == "OpenOats")
        #expect(!settings.google.connected)
    }

    @Test(.timeLimit(.minutes(1))) func loopbackAnswersTheRedirectAndReturnsTheCode() async throws {
        let signIn = GoogleSignIn(verifier: "v", state: "st")
        let result = try await Loopback.receive { redirect in
            Task {
                _ = try? await URLSession.shared.data(from: URL(string: "\(redirect)/favicon.ico")!)
                let (page, _) = try await URLSession.shared.data(from: URL(string: "\(redirect)/?state=st&code=abc")!)
                #expect(String(decoding: page, as: UTF8.self).contains("You can close this tab"))
            }
        } accept: { try signIn.code(fromRedirect: $0) }
        #expect(result.code == "abc")
        #expect(result.redirect.hasPrefix("http://127.0.0.1:"))
    }

    // MARK: Calendar

    static func events(_ items: [[String: Any]]) throws -> [CalendarEvent] {
        try CalendarEvent.google(JSONSerialization.data(withJSONObject: ["items": items]))
    }

    static func item(_ summary: String, _ extra: [String: Any] = [:]) -> [String: Any] {
        ["summary": summary, "start": ["dateTime": "2026-12-09T10:00:00+04:00"], "end": ["dateTime": "2026-12-09T10:30:00+04:00"]]
            .merging(extra) { $1 }
    }

    @Test func googleEventsBecomeCalendarEvents() throws {
        let me = ["self": true, "responseStatus": "accepted"] as [String: Any]
        let events = try Self.events([
            Self.item("Weekly sync", ["attendees": [me, ["responseStatus": "accepted"]]]),
            Self.item("Focus"),
            Self.item("Pairing", ["hangoutLink": "https://meet.google.com/abc-defg-hij"]),
            Self.item("Vendor call", ["conferenceData": ["entryPoints": [["uri": "https://zoom.us/j/1"]]]]),
            Self.item("Interview", ["location": "https://ZOOM.us/j/2"]),
            Self.item("Offsite", ["start": ["date": "2026-12-09"], "end": ["date": "2026-12-10"]]),
            Self.item("Moved", ["status": "cancelled"]),
            Self.item("Skipped", ["attendees": [["self": true, "responseStatus": "declined"], ["responseStatus": "accepted"]]]),
        ])
        #expect(events.map(\.title) == ["Weekly sync", "Focus", "Pairing", "Vendor call", "Interview"])
        #expect(events.map(\.withOthers) == [true, false, true, true, true])
        let start = try #require(events.first?.start)
        #expect(start == ISO8601DateFormatter().date(from: "2026-12-09T06:00:00Z"))
        #expect(CalendarEvent.title(for: DateInterval(start: start + 60, duration: 1_500), in: events) == "Weekly sync")
        #expect(try CalendarEvent.google(Data("{}".utf8)) == [])
    }

    // MARK: Drive

    func finishedMeeting(drive: DriveCopy?, audio: [String] = ["mic.m4a", "system.m4a"]) throws -> (MeetingFolder, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("oats-drive-\(UUID().uuidString)")
        let folder = try MeetingStore(root: root.appendingPathComponent("Meetings")).create()
        let file = root.appendingPathComponent("2026-12-09-1000-weekly-sync.md")
        try Data("# Weekly sync".utf8).write(to: file)
        for name in audio { try Data("aac".utf8).write(to: folder.url.appendingPathComponent(name)) }
        try folder.updateStatus {
            $0.state = .done
            $0.meetingFile = file.path
            $0.meetingFileHash = "h1"
            $0.drive = drive
        }
        return (folder, file)
    }

    /// `/var` and `/private/var` are the same temporary folder.
    func resolved(_ uploads: [DriveUpload]) -> [DriveUpload] {
        uploads.map { var upload = $0; upload.file = upload.file.resolvingSymlinksInPath(); return upload }
    }

    @Test func aMarkedMeetingUploadsItsFileAndAudioOnce() throws {
        let (folder, file) = try finishedMeeting(drive: DriveCopy())
        let uploads = folder.driveUploads()
        #expect(resolved(uploads) == resolved([
            DriveUpload(key: "meeting", file: file, name: "2026-12-09-1000-weekly-sync.md", mimeType: "text/markdown", hash: "h1"),
            DriveUpload(key: "mic.m4a", file: folder.url.appendingPathComponent("mic.m4a"),
                        name: "2026-12-09-1000-weekly-sync mic.m4a", mimeType: "audio/mp4"),
            DriveUpload(key: "system.m4a", file: folder.url.appendingPathComponent("system.m4a"),
                        name: "2026-12-09-1000-weekly-sync system.m4a", mimeType: "audio/mp4"),
        ]))
        try folder.recordDriveUpload(uploads[0], id: "f-md")
        try folder.recordDriveUpload(uploads[1], id: "f-mic")
        #expect(folder.driveUploads().map(\.key) == ["system.m4a"]) // a pass cut short resumes where it stopped
        try folder.recordDriveUpload(uploads[2], id: "f-sys")
        #expect(folder.driveUploads() == [])
    }

    @Test func aRewrittenMeetingFileReplacesItsCopy() throws {
        let (folder, file) = try finishedMeeting(drive: DriveCopy())
        for upload in folder.driveUploads() { try folder.recordDriveUpload(upload, id: "id-\(upload.key)") }
        try folder.updateStatus { $0.meetingFileHash = "h2" } // Rename or Re-process
        #expect(resolved(folder.driveUploads()) == resolved([
            DriveUpload(key: "meeting", file: file, name: file.lastPathComponent, mimeType: "text/markdown", fileID: "id-meeting", hash: "h2"),
        ]))
    }

    @Test func onlyFinishedMeetingsMarkedForDriveUpload() throws {
        #expect(try finishedMeeting(drive: nil).0.driveUploads() == [])
        let (processing, _) = try finishedMeeting(drive: DriveCopy())
        try processing.updateStatus { $0.state = .processing }
        #expect(processing.driveUploads() == [])
        let (noAudio, file) = try finishedMeeting(drive: DriveCopy(), audio: [])
        try FileManager.default.removeItem(at: file)
        #expect(noAudio.driveUploads() == [])
    }
}
