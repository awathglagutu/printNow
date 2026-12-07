# PrintNow Owner (Flutter)

Phone app for the shop owner: see every print request, preview the actual PDF,
and **Approve & Print** or **Reject** it from anywhere the tunnel reaches.

## Screens

| Tab | What it does | API |
| --- | --- | --- |
| Connect & Unlock | Paste the tunnel URL (one-tap paste button), enter `PRINT_PIN`; later unlock with fingerprint / face / device lock | `GET /api/health`, `POST /api/auth/verify` |
| **Requests** (default) | Triage cards for `pending_approval` jobs, oldest first, with a live badge count. COLOR vs B&W chips, `pages × copies = sheets`, amber chip for custom page ranges, the customer's note, and **Preview** / **Reject** / **Approve & Print** | `GET /api/jobs`, `/approve`, `/reject`, `/preview` |
| PDF preview | Full-screen viewer (pdfrx) with a sticky Reject / Approve bar | `GET /api/jobs/{id}/preview` |
| **Queue & History** | Active / Done / Issues filter; progress bar while printing; **Reprint** only while the file still exists, otherwise a "File purged" tag | `GET /api/jobs`, `/retry`, `DELETE` |
| **Host & Settings** | Change the URL, test the connection, pick which printer approved jobs go to, large-job confirmation threshold, dry-run reminders, biometric unlock, update saved PIN, lock, forget server | `GET /api/health`, `GET /api/printers` |

**Double-sided:** when side 1 of a double-sided job finishes, the phone buzzes
and a **Side 1 is done** sheet opens with your reload instructions. A banner
stays on every tab until you tap **Backs ready** (or **Cancel backs**). Finished
double-sided jobs offer **Backs only** (reprint side 2 after a jam) and **All**.
Run **Settings → Calibrate printer** once first.

**Requests with several files:** each request (up to 5 files) is one card. Every
file shows its settings, its price, and Preview / Edit / Reject (and Approve
when there are several). The footer shows what the customer pays (COD) with
**Approve all & Print** / **Reject all**. In the PDF preview, the ‹ › arrows
step through the request's files; after you approve or reject one, it moves on
to the next waiting file.

**History pages:** Done and Issues load 10 jobs at a time from the server, with
‹ Page 2 of 5 › at the bottom. Active shows everything, since it is always short.

**As printed preview:** the PDF preview opens in **As printed** mode: page range
and pages per sheet applied, one page per printed side, in greyscale for B&W
jobs, with the total sheet count. Switch to **Original** to see the uploaded
file.

**Edit before approving:** the ⚙ button on a request card (or in the PDF
preview) opens an edit sheet for copies, color, sides, paper, pages and a
message to the customer, with **Save** or **Save & Approve**.

The status pill in the top bar shows **green** (online), **amber** (dry run) or
**red** (offline). Tap it when it's red to paste a new tunnel URL.

### Behaviour

* Polls every 3 s while anything is pending, queued or printing, and every 10 s
  when idle. Polling stops when the app goes to the background.
* Shows a SnackBar and a haptic tap when a new request arrives while the app is
  open.
* Approve and Reject buttons are disabled with a spinner the moment you tap
  them. The server's approve is also atomic, so a double tap can't print twice.
* Asks for confirmation when a job is over the sheet threshold (default 20).
  The count respects the page range, so `1-3` × 2 copies = 6 sheets.
* The URL and PIN live in the platform's secure storage (Android Keystore / iOS
  Keychain). With biometrics on, the app re-locks after 5 minutes in the
  background, and any open preview closes when it locks.

## Run it

Requires Flutter 3.29+ (pdfrx 2.x).

```powershell
cd owner_app
powershell -ExecutionPolicy Bypass -File setup_platforms.ps1   # one time
flutter run --release
```

`setup_platforms.ps1` runs `flutter create` for Android and iOS, then:

* switches `MainActivity` to `FlutterFragmentActivity` (needed by local_auth)
* adds the `INTERNET` and `USE_BIOMETRIC` permissions
* sets `minSdk = 24` and the app label
* turns off Android auto-backup so secure-storage keys aren't restored to a new
  phone, where they would fail to decrypt
* on iOS, adds the Face ID usage text and sets the deployment target to 15

You can also do these steps by hand if you prefer. Run the tests with
`flutter test`.

## First connection

1. On the PC, run `start.bat` and copy the `https://….trycloudflare.com` URL.
2. Open the app, tap the paste icon, enter your `PRINT_PIN`, and tap **Connect & Unlock**.
3. Accept the offer to unlock with biometrics next time.

When the quick-tunnel URL changes, the pill turns red. Tap it, paste the new
URL and you're back.
