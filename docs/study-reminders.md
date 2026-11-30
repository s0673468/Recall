# Android daily study reminders

Android owns recurrence; it does not need a running Flutter engine, a foreground
app, a network request, or another count refresh to schedule tomorrow.

## Eligibility and daily suppression

- Enabled reminders stay scheduled while the account is active. Recall
  reconciles its local count after loading or changing review state. Account
  release and disabling reminders cancel the alarm.
- Android rereads the most recent local count and its source timestamp when the
  alarm fires. A positive count is shown only within 12 hours of the snapshot
  and on the same São Paulo study day. Android asks the running app to confirm
  the owner and count within 500 ms. When the activity is closed, a read-only
  Flutter engine has up to three seconds to confirm the saved session and
  its latest owner-scoped review snapshot. An eligible alarm with an unknown,
  stale or unverified count uses the generic message. A confirmed fresh zero
  skips that delivery and keeps the next day scheduled. Verification uses
  local count, timestamp and review activity and makes no network request.
- Sign-in, sign-out, account switches and token refresh revoke the old owner's
  confirmation before changing the session. Review loads, syncs, ratings, hides
  and Undo revoke count confirmation while their local state changes. The native
  clear and reschedule run alongside the app's work. A hung or failed channel
  call cannot block auth or review. When sync finishes, the current count is
  reconciled even if nothing changed in the review queue.
- A new Android process can restore the alarm and verify its saved count.
  A saved session with a refresh token can still prove local ownership after
  its access token expires.
  The reminder stores an opaque marker derived from the access token, so a
  replacement session cannot verify the previous session's count. The token
  and account identifier stay out of the alarm. A completed sign-out attempts
  cancellation independently of the attempt to clear the owner marker.
- Studying with work remaining dismisses a posted reminder and suppresses the
  rest of that study day. The next eligible day's alarm stays scheduled.
- Study-day suppression resets at midnight America/Sao_Paulo, matching Recall's
  study-day contract. The reminder's configured wall-clock time uses the device's
  local timezone. Delivery records the study day durably before posting; a failed
  write suppresses posting. Reconciliation, time changes, repeated broadcasts and
  disable/enable cannot create a second reminder in that study day. Cancellation
  keeps this anonymous day marker, including across account changes.

## Background delivery and recovery

Every one-shot alarm attempt rearms the next local slot before posting, including
when notification permission or the channel is blocked. A permission revocation
between checking and posting is caught and leaves tomorrow armed. Reboot, package
replacement, clock and timezone broadcasts restore one pending alarm from native
preferences. A delayed alarm from an earlier study day is skipped; it cannot
become today's reminder. Existing active preferences upgrade as last-known positive
eligibility. An already-consumed reminder from an older build has no recoverable
eligibility; one app refresh is needed to seed the new schedule.

The existing `setAndAllowWhileIdle` inexact alarm requires no new permission or
exact-alarm access. The configured time is the earliest delivery target, not an
exact delivery guarantee; Android battery/Doze/OEM restrictions can delay it.
Force-stopping an Android app also prevents its background delivery until the app
is launched again. No foreground service, card scheduling, review queue or server
writes are added.

## Evidence and remaining device acceptance

`RecallReminderRecurrenceTest` uses real Android preferences and Robolectric alarms
on API 28/35, with repeated receiver dispatch and no further Dart apply. It covers
several ignored days, daily deduplication, study suppression with tomorrow retained,
zero and disabled state, reboot/update restore, blocked notifications, permission
revocation during posting, stale/early alarms, changed time and device-zone differences.
The controller/bridge tests cover transfer of today's study suppression, the BRT
boundary, settings, unknown state, permission denial and persistence failures.
The reconciliation test also checks count freshness and the notification copy
selected for known and unknown counts across synthetic sign-ins, sign-outs,
switches, syncs, ratings, setup failures and deliveries. Dart and Kotlin probe
alarms at each transition boundary and after simulated process restarts. The
Kotlin receiver tests retain the actual native preferences and alarm while
replacing the in-memory owner proof. Instrumentation tests
also cover actual notification posting when permitted, but require a device run.

A real two-day delivery is not proven by clock-controlled tests. To prove it:
install the eventual signed update on a test Android device, seed synthetic positive
workload and known review activity, enable notifications and choose a reminder time.
Background the app without force-stopping it. Record the first notification's real
delivery time, dismiss/ignore it, and leave the app unopened through the following
real day (including overnight idle). Record exactly one next-day notification and
confirm its tap opens Study. Repeat with a reboot or in-place update between days.
Then study with work remaining before the reminder: the posted/today's reminder
must disappear/stay silent and the following day's must arrive without reopening.
Separately check zero/unknown work, blocked app/channel permission, disabling and
changing the time, and confirm alarms remain inexact when exact access is denied.
Record device/Android/build versions and timing delays without account/card content.
The full CI gate and real device acceptance are separate from targeted local tests.
