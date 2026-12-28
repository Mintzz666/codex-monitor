# Architecture and privacy / 架构与隐私

## Data flow

```text
Codex app-server ──────────────┐
                               ├──► Native status menu + usage trends
Local Google client / CLI ─────┘       ├──► loopback v2 ──► WidgetKit and Badge
                                       └──► Codex cache ──► WidgetKit offline

Optional community forecast ◄── public requests to codex-reset.com
```

The widget prefers the live bridge even when the App Group has a cached reading.
It schedules per-window expiration entries. WidgetKit decides when timelines are
displayed. A reachable bridge can clear the Codex cache while still providing
Gemini values. A per-launch UUID in the App Group preferences selects one
publisher when ports overlap. Offline, the widget can use only a retained App
Group record, marked as historical. The widget retires its old private usage
cache, keeps only preferences and hides stale account details. A rendered widget
or a delivered notification can remain on screen until macOS updates it.

## macOS boundary

The app launches the locally installed Codex app-server and requests account,
rate-limit, and usage data. Codex owns authentication and token refresh. Codex
Monitor does not read browser storage. To detect an account change during a
refresh, it reads only `auth_mode` and the account ID from the selected Codex
home's local `auth.json` into process memory. It does not use, persist, log, or
send access or refresh token values; the raw account ID is not included in
snapshots or network requests. The included Badge helper uses the same minimal
identity check before accepting a shared quota snapshot.

The App Group stores the last verified Codex snapshot and widget preferences.
A separate local file at `~/Library/Application Support/Codex Monitor/usage-ledger-v1.json`
stores the current Codex fingerprint, up to seven days of quota observations,
and alert deduplication state. Only the owner can read the file. Monitor verifies
the identity again before resuming estimates. Gemini observations stay in memory for this session. Changing the responding hub process starts a new history.
If the process lifetime cannot be verified the reading is display-only.
The chart can join adjacent runs up to four minutes apart when both readings
identify the same reset and the balance has not increased. This includes
isolated samples imported from older versions. Smoothing is display-only.
Hover values, pace and forecasts use the original observations.
The default view infers the last reset from the next reset minus the window
duration. Its 100% starting point is a visual reference only. A pale line
marks a gap of more than four minutes before the first measurement. The
six-hour and seven-day views scale to the first and last available readings
within the selected period.
An account change inside the same process is not observable, so clear the
session manually.
Only an explicit handoff action copies the account-level summary. Clipboard and
notification history may be retained by macOS. No chats or task names are needed.

The TCP bridge is restricted to loopback, with at most eight simultaneous
connections and a two-second lifetime per connection. If all ports are busy,
Monitor retries with a delay that doubles from one to thirty seconds. A local
process can read the display payload. The account fingerprint binds a reading
to an account for the Badge and is **not** client authentication. The payload
can include a known plan tier, token counts, a pseudonymous fingerprint and
numeric reset-credit summaries. It excludes raw identities, arbitrary plan
labels and individual credit records. Snapshot and preference files are
atomically replaced with owner-only permissions. Old quota JSON is never
rebroadcast from disk.

## Quota selection and freshness

An explicit Codex entry in the per-product response takes precedence over
the legacy mirror, even when empty. If that entry is absent, Monitor accepts
the legacy Codex response, including older replies without a product ID.
Other products cannot supply a missing window. The weekly interval closest
to seven days wins among valid windows in the six-to-eight-day range.
A five-hour-only reply remains usable in the overview. Dual menu bar slots are
weekly only, with a dash for a missing or expired week. The widget receives
only reported nonnegative daily counts for the last seven calendar days.
A versioned snapshot distinguishes explicit zeros from old cached zeros
that may have been inserted for a missing date. Token charts leave gaps
for missing dates and reevaluate today at midnight in the selected time zone.

When a previously reported reset time
disappears, the last known boundary still retires that window. No forecast
is based on a carried-forward reset date. The menu normally polls Codex 60 seconds after a successful read, and
sooner near an upcoming reset. A failed attempt backs off for 15, 30, then
60 seconds. A crossed reset makes a cached reading stale. Only a successful
server reading can restore the displayed allowance. Each window has a 150-second
freshness limit. A change of identity or window, a long gap or a backwards clock
jump invalidates comparisons. Budget estimates use recent percentage changes
and their display resolution. They do not use Token counts or attribute usage to
a device. Once a plan has started, deadline changes can shorten it but never extend
it beyond an observed reset. The local monitor performs no task control.

## Global reset history and forecast

The app reads the public `GET /api/timeline` and `GET /api/forecast` endpoints
from [codex-reset.com](https://codex-reset.com/developers). These requests need
no authentication, use a marked `User-Agent`, and send no cookies, account
identifiers, Codex credentials, or quota-usage values.

The menu displays the source's 24-hour and 48-hour reset probabilities,
confidence and update time. While the feature is enabled, it checks the source about every five
minutes; manual refresh can request an update sooner. The client honors
`Retry-After` on HTTP 429 responses. If a forecast is over 30 minutes old or a
source check fails, the app hides the probability values and keeps cached reset
history available.

## Network behavior

- macOS: local Codex app-server and local widget data delivery; Codex itself may
  contact its service.
- GUI launches translate the active macOS HTTP/HTTPS proxy settings into the
  app-server's process environment (including Clash's configured port). Explicit
  environment proxies take precedence. Proxy ports and nodes are not hard-coded;
  the app does not change Clash rules, nodes, TUN, or the system proxy. There is
  no automatic ChatGPT or wildcard proxy bypass.
- A refresh has a 45-second budget, divided between two attempts, and supports
  both stdio CLI argument forms. Transient errors can retry; authentication
  failures are reported without repeated launches. The first quota read includes the reset credit
  count. When credits are available, the same process can request expiry details
  with up to four seconds of the remaining budget. Monitor reuses the summary
  for up to five minutes while the account and count match and the earliest
  expiry is still in the future. Only the count, earliest expiry and a
  completeness flag enter the quota snapshot. Optional credit or token details
  can be unavailable while the quota remains usable.
- Successful background refreshes wait one minute between polls. Failed reads
  retry after 15, 30, then 60 seconds. Network recovery triggers a refresh, and
  the wake handler requests fresh data independently for both services. These hooks run inside the app.
- Reset data: unauthenticated public JSON requests to codex-reset.com; no
  account-specific data is sent.
- Gemini quota comes from the local service of a running Antigravity or Gemini
  for Mac client, with a fallback to the official CLI bundled with Gemini for
  Mac. The CLI uses your Google sign-in
  to run the read-only `/usage` command. Monitor does not read Google OAuth
  tokens. It keeps the local service request token in process memory and
  sends it only to the authenticated local service. Gemini refresh is separate
  from Codex refresh.
- Project: no analytics, ads, telemetry SDK, cloud database, or Codex
  Monitor-operated backend.

## Public-release privacy controls

The published source tree excludes build directories,
DMG history, local Xcode user data, provisioning profiles, Keychain exports,
environment files, and workspace paths. Bundle and App Group identifiers use
`com.example` placeholders.

`Scripts/public_release_check.py` scans the publication tree for absolute user
paths, common token formats, private keys, personal bundle markers, and risky
credential files. It is a defense-in-depth check, not a substitute for manual
review.

## User responsibilities / 使用者责任

- Review screenshots and logs before posting them publicly.
- Never attach Codex app-server traffic containing account-specific data.
- Use unique Apple identifiers rather than committing a personal Team ID.
- Revoke credentials immediately if a token or provisioning secret is exposed.
- Report security issues privately as described in `SECURITY.md`.
