# An optional Google account names Meetings from Google Calendar and copies them to Drive

Many users keep their meetings in a Google Calendar the Mac's Calendar app doesn't show, and want their Meeting files somewhere other than this Mac. Settings › General has an optional "Google account" section: Connect, then two switches, "Name Meetings after Google Calendar events" and "Copy Meetings to Google Drive". Connect is the opt-in: it turns on each switch whose scope the user granted. Drive copies only Meetings recorded while its switch is on, never older ones. The section is hidden in builds without the OAuth client secret, which the build stamps into Info.plist from `GOOGLE_CLIENT_SECRET` (a repository secret in CI) so it stays out of git.

## What is asked for, and what is sent where

Connect asks for exactly two scopes, once, so the app goes through Google's verification with the least access that does the job:

- `calendar.events.readonly`. At Stop (and when an Interrupted meeting is recovered), the app asks Google for the primary calendar's events overlapping the recording: title, times, status, location, notes, call link, and per attendee only whether it is the user and their answer. These become `CalendarEvent`s (all-day, cancelled and declined ones left out, as with EventKit) next to the local calendar's, and ADR 0006's matcher picks the title. Nothing about the Meeting is sent to Google.
- `drive.file`. The app can only see the folder and files it creates. When a Meeting finishes, its Meeting file and, if audio is kept, its `.m4a` tracks are uploaded to a folder the app creates ("OpenOats" unless renamed in Settings before the first upload). The folder is kept by ID, so the user can move or rename it in Drive; a deleted or trashed folder is replaced by a new one. The account's address is read from Drive's `about`, so no profile or email scope is needed.

Google's consent screen lets the user untick either scope. The granted `scope` of the token response is stored (`settings.google.scopes`), and the switch whose scope is missing stays off and says so. The other works.

## How

- Installed-app OAuth (RFC 8252): the default browser opens Google's consent page; a one-shot listener on `127.0.0.1:<random port>` takes the redirect; PKCE (S256) and `state` guard it. `access_type=offline`, `prompt=consent`. No Google SDK: URLSession and the Network framework.
- The refresh token is stored in the Keychain (`v2.google.refreshToken`), never in UserDefaults; access tokens are kept only in memory. Disconnect revokes the token at Google and deletes it. The `oats` child never gets it: Drive uploads run in the app after the child exits.
- Naming waits for the Google request (10 s at most) before queueing the Meeting, and falls back to the local calendar on any error.
- Drive state lives in each Meeting's `meeting.json` (`drive`: the Drive file ID per uploaded file and the Meeting file hash last uploaded). A Meeting is marked for Drive when it finishes with the switch on; the app uploads what it still lacks on launch, after each Meeting finishes, after a Rename and on Connect, one pass at a time. A rewritten Meeting file (Rename, Re-process) replaces its copy. A failed pass (offline, access removed) never marks the Meeting Needs attention: it posts one notification, shows the reason in Settings, and is tried again next time.

## Considered Options

- Google Sign-In or AppAuth SDKs: rejected; a dependency for a few hundred lines of HTTP.
- `drive` or `drive.readonly` to pick an existing folder: rejected; restricted scopes need a security assessment, and `drive.file` covers a folder the app owns.
- `openid email` to show the account: rejected; Drive's `about` gives the address with the scope already asked for.
- Separate Connect per feature (incremental authorization): rejected for now; one Connect is simpler, and granular consent already lets the user decline either.
- Uploading Meetings finished before the switch was on: left out; only Meetings that finish with it on are copied.

## Consequences

The app isn't sandboxed (hardened runtime only), so outgoing requests and the loopback listener need no entitlement. Meetings processed by the `oats` CLI alone, outside the app, aren't copied to Drive. Deleting a Meeting in OpenOats leaves its Drive copy.
