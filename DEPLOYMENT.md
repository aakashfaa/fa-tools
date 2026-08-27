# From Mac to TestFlight — Deployment Guide

Everything up to this point was written on Windows with no Xcode available, so **nothing in this repo has ever been compiled**. This guide assumes you're starting fresh on a Mac. Follow it roughly in order — each phase depends on the previous one working.

## Phase 1 — Get it building on your Mac

1. **Clone/pull.**
   ```
   git clone https://github.com/aakashfaa/fa-tools.git
   ```
   (or `git pull` if you already have it cloned elsewhere). Open `ios/FA Tools/FA Tools.xcodeproj` in Xcode (16.x+ — the project was created with tools version 26.5).

2. **Add the two Swift Package dependencies** (Xcode → the project → the "FA Tools" target → **Package Dependencies** tab → `+`):
   - `https://github.com/supabase/supabase-swift` — add the **Supabase** product.
   - `https://github.com/weichsel/ZIPFoundation` — add the **ZIPFoundation** product.

   Nothing will compile until these resolve — `import Supabase` and `import ZIPFoundation` are used throughout.

3. **Fix whatever the compiler finds.** This codebase was written carefully (APIs verified against current docs rather than guessed, structural checks run by hand) but is realistically a first draft from a build standpoint. `ios/SETUP.md` has a prioritized list of exactly where to look first if something doesn't compile, ordered by risk — read it before you start guessing. The single highest-risk spot is the hand-written OOXML in `Docx/DocxXML.swift` / `Docx/XMLParts.swift`: it may well *compile* fine and still render wrong in Word, which a compiler can't catch for you.

4. **Signing.** `DEVELOPMENT_TEAM = RK8R946HCK` and `CODE_SIGN_STYLE = Automatic` are already set in the project — this implies an Apple Developer Program membership already exists under that team. In Xcode → Settings → Accounts, sign in with the Apple ID tied to that team so Xcode can manage signing automatically. If that team isn't available to your Apple ID, you'll need to either get added to it or change the team in the target's Signing & Capabilities tab.

5. **Build and run on a physical iPhone** — the simulator can't test camera capture, on-device dictation, or GPS/floor-plan calibration, which is most of what this app does. Plug in a device, select it as the run destination, hit ⌘R.

## Phase 2 — Verify it actually works

Work through `ios/SETUP.md` section 6 (suggested first test pass) and `ios/DEPLOYMENT.md`... actually just `ios/SETUP.md` — it has the full checklist: sign up, create a project, capture a multi-photo line item with dictation, flag/import an open item, calibrate a floor plan and place a pin, export/preview the `.docx` and compare it against `reference/Template page 1.png` / `reference/Template page 2.png`, try both email paths, and — importantly — an Airplane Mode pass to confirm the offline-first design actually holds up, followed by reconnecting and confirming `SyncService` pushes everything up and "DRAFT" numbers get replaced with real ones.

**Backend verification:**
- Run `supabase link --project-ref gfopaidnirrtyvfmgqwi` (requires the [Supabase CLI](https://supabase.com/docs/guides/cli)) inside the repo. `supabase migration list` should show all 8 migrations in `supabase/migrations/` as already applied remotely — they were applied live via MCP to this project, and the local files were written afterward to match exactly, so you should **not** need to (and shouldn't) run `supabase db push`. If `migration list` shows any as un-applied, stop and figure out why before pushing — that'd mean the local files don't actually match what's live.
- The email-send Edge Function is deployed and live, but won't deliver anywhere until you set its secret:
  ```
  supabase secrets set RESEND_API_KEY=<your Resend API key>
  supabase secrets set RESEND_FROM_EMAIL="FA Tools <reports@yourdomain.com>"
  ```
  (Second one only works once you've verified a sending domain in Resend; until then it falls back to a sandbox address that only delivers to the Resend account owner.)

## Phase 3 — App icon ✅ done

`Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png` is the FAA mark (white "FA" on brand orange `#F47324`), generated from `FA Tools Logo.png` at the repo root. It's a single 1024×1024 opaque RGB image — no alpha, which the App Store requires — and iOS derives every other size from it, plus the dark and tinted home-screen variants.

To regenerate after a logo change, replace `FA Tools Logo.png` and re-run the flatten-and-resize (the source has a 1px semi-transparent top row, so it must be composited onto the orange background rather than just resized):

```python
from PIL import Image
src = Image.open('FA Tools Logo.png').convert('RGBA')
flat = Image.new('RGB', src.size, (244, 115, 36))
flat.paste(src, (0, 0), src)
flat.resize((1024, 1024), Image.LANCZOS).save(
    'ios/FA Tools/FA Tools/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png',
    'PNG', optimize=True)
```

## Phase 4 — TestFlight

This is almost certainly the right distribution mechanism for this app, possibly the *only* one you need — see the App Store note at the end before investing time in a public listing.

1. **App Store Connect record.** At [appstoreconnect.apple.com](https://appstoreconnect.apple.com) → My Apps → **+** → New App. Platform iOS, name it, primary language, bundle ID `com.faainc.FA-Tools` (should appear in the dropdown automatically since it's already registered to your team via Xcode's automatic signing — if not, register it manually first at [developer.apple.com/account](https://developer.apple.com/account) → Certificates, Identifiers & Profiles → Identifiers), SKU can be anything (e.g. `fatools-ios`).

2. **Archive.** In Xcode: select "Any iOS Device" (not a simulator, not a specific device) as the run destination, then **Product → Archive**. This takes a few minutes. The Organizer window opens automatically when done.

3. **Upload.** In the Organizer, select the archive → **Distribute App** → **App Store Connect** → **Upload**. Xcode handles code signing for distribution automatically (with Automatic signing). A build shows up in App Store Connect under TestFlight a few minutes to ~30 minutes later, after Apple's automated processing (and a brief automated export-compliance/binary check).

4. **Export compliance.** You'll be asked whether the app uses encryption beyond what's exempt. Standard HTTPS/TLS (which is all this app uses — Supabase over HTTPS) is exempt; answer accordingly (Xcode/App Store Connect walks you through the exact question).

5. **Internal testing** (recommended starting point): TestFlight → your app → Internal Testing → add testers by Apple ID email — anyone on your App Store Connect team, up to 100 people. **No App Review needed**, testers get the build within minutes of it finishing processing. This is almost certainly all you need for a firm's own field employees.

### Doing it from the command line instead

`ios/scripts/testflight.sh` does steps 2–3 in one shot — archive, export, validate, upload — using the shared `FA Tools` scheme and `ios/ExportOptions.plist`. It stamps `CURRENT_PROJECT_VERSION` with the current Unix timestamp so every upload gets a build number higher than the last without tracking state in the repo.

```
./ios/scripts/testflight.sh --no-upload   # archive + export the .ipa, stop there
./ios/scripts/testflight.sh               # …and push it to TestFlight
BUILD=42 ./ios/scripts/testflight.sh      # pin an explicit build number
```

The upload step needs App Store Connect credentials in the environment. Preferred is an API key (App Store Connect → Users and Access → Integrations → App Store Connect API → **+**, role Developer or higher; save the `.p8` to `~/.appstoreconnect/private_keys/`, it can only be downloaded once):

```
export ASC_KEY_ID=XXXXXXXXXX
export ASC_ISSUER_ID=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx
```

Or an Apple ID plus an [app-specific password](https://appleid.apple.com) (Sign-In and Security → App-Specific Passwords):

```
export ASC_APPLE_ID=info@faainc.com
export ASC_APP_PASSWORD=xxxx-xxxx-xxxx-xxxx
```

Note that step 4 (export compliance) no longer prompts — `INFOPLIST_KEY_ITSAppUsesNonExemptEncryption = NO` is set in the project, which declares the exemption for every build automatically. This is the correct answer for this app: it only uses standard HTTPS/TLS (Supabase).

6. **External testing** (only if you need testers outside your Developer team, e.g. non-technical FAA staff who aren't on the account): TestFlight → External Testing → create a group, add testers by email (up to 10,000), submit for **Beta App Review** — much lighter than full App Review, typically approved within 24-48 hours. You'll need a short "What to Test" note and, if the app requires login (it does), test account credentials in the review notes so Apple's reviewer can actually get past sign-in.

## Phase 5 — Public App Store (read this before you start)

Worth pausing on whether you actually want this. This app only works for someone who's (a) able to create a Supabase account and (b) already added as a member of an FAA project by an existing user — it has no standalone value to a random person who downloads it off the store. Apple's App Review guidelines generally expect apps to be useful to whoever downloads them; account-gated internal business tools are a common rejection/clarification trigger unless you frame it clearly as such in the review notes (and provide a demo account). Two more realistic options than the public store:

- **Stick with TestFlight indefinitely.** Builds expire after 90 days, so it needs a re-upload periodically (can automate later with Fastlane/CI if this becomes annoying), but there's no ongoing review process and no public listing.
- **Apple Business Manager custom app distribution** — the actual enterprise-appropriate path for an internal-only tool: install directly to your organization's managed devices via MDM, no App Store listing, no App Review, works well if FAA already uses (or is willing to set up) device management. Worth a look if TestFlight's 90-day re-upload cadence becomes a real annoyance.

If you still want the public App Store (e.g. easier distribution without asking testers to install TestFlight), here's the checklist beyond what TestFlight already required:

1. **App Store listing content**: screenshots for at least one device size per idiom (iPhone 6.7" and iPad 12.9" are the current baseline Apple requires — Xcode/App Store Connect will tell you exactly which sizes are still needed), an app description, keywords, support URL, marketing URL (optional), and a **privacy policy URL** (mandatory — needs to be a real hosted page, even a simple one, describing what data the app collects: photos, location, account email, etc.).
2. **App Privacy "nutrition label"** in App Store Connect (App Privacy section): declare data types collected (this app collects: email/account info, precise location, photos, and — indirectly — audio during dictation, though transcription happens on-device and isn't uploaded) and whether each is linked to identity and used for tracking (it isn't used for tracking here).
3. **Full App Review** (not the lighter Beta Review) — submit the build from App Store Connect → App Store tab → Submit for Review. Include a demo account (email/password) in the review notes, since the reviewer needs to sign in to see anything beyond the auth screen. Turnaround is typically 24-48 hours but can run longer, and first submissions from a new account sometimes take extra scrutiny.
4. Once approved, you control the release timing (manual release vs. automatic on approval) from the same App Store Connect screen.

## Quick reference

| Thing | Value |
|---|---|
| Bundle ID | `com.faainc.FA-Tools` |
| Dev Team | `RK8R946HCK` |
| Supabase project ref | `gfopaidnirrtyvfmgqwi` |
| Supabase URL | `https://gfopaidnirrtyvfmgqwi.supabase.co` |
| Storage bucket | `field-report-assets` (private) |
| Edge Function | `send-field-report-email` (needs `RESEND_API_KEY` secret set) |
