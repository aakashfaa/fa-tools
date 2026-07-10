# FA Tools iOS — Setup Notes

Everything in this project was written on Windows, with **no Xcode/Swift compiler available to verify it**. Treat this as a first draft that needs a build-and-fix pass on a Mac, not finished code. This file lists what you need to do by hand in Xcode, and where I'd look first if something doesn't compile.

## 1. Add Swift Package dependencies

Open the project in Xcode → select the "FA Tools" project → the "FA Tools" target → **Package Dependencies** tab → `+`, and add:

- **supabase-swift** — `https://github.com/supabase/supabase-swift` (up to next major from the latest release). When prompted for which library products to add to the target, add: `Supabase` (the umbrella product used everywhere as `import Supabase`).
- **ZIPFoundation** — `https://github.com/weichsel/ZIPFoundation` (up to next major from the latest release). Add the `ZIPFoundation` product.

Both are used directly in the source (`import Supabase`, `import ZIPFoundation`) — the project won't build until these are added.

## 2. Verify bundled resources got picked up

This project uses Xcode's newer **file-system-synchronized groups**, so files placed in the `FA Tools/FA Tools/` folder tree should be auto-included in the right build phases (Sources for `.swift`, Copy Bundle Resources for everything else) without manual pbxproj edits. Worth a quick sanity check in the target's **Build Phases → Copy Bundle Resources**:

- `Montserrat-Variable.ttf` (in `Resources/Fonts/`)
- `letterhead-page1.png`, `letterhead-page2plus.png` (in `Resources/DocxAssets/`)

If any are missing, drag them into the target manually (Xcode should still resolve them via the synchronized group, but if not, add them explicitly).

Fonts are registered **programmatically** at launch (`FontRegistrar.swift`, called from `FA_ToolsApp.init()`) rather than via the `UIAppFonts` Info.plist array — I did this deliberately since `UIAppFonts` is an array-typed key that doesn't map cleanly onto the auto-generated Info.plist's `INFOPLIST_KEY_*` build settings, and I had no way to verify a hand-edit of that would be right. If fonts don't render (text falls back to system font), check `FontRegistrar.registerBundledFonts()` is actually finding the file — add a breakpoint or print statement there first.

## 3. Signing

`DEVELOPMENT_TEAM = RK8R946HCK` and `CODE_SIGN_STYLE = Automatic` are already set in the project — should just work if that team is available in your Xcode account.

## 4. Known risk areas (things I couldn't compiler-check)

I verified the supabase-swift and ZIPFoundation API shapes I used against their current docs/source before writing this (not guessed from memory), but I still couldn't run the compiler, so if something fails to build, check these files first:

- **`Services/SupabaseManager.swift` / `AuthService.swift` / `SyncService.swift`** — `SupabaseClient` init, `auth.signIn/signUp/signOut`, `auth.currentSession`/`authStateChanges`, `KeychainLocalStorage`, and the `.from(...).select()/.insert()/.upsert()/.execute()/.value` Postgrest chain. These match the current supabase-swift reference docs as of writing, but the SDK moves fast — if the package version Xcode resolves is meaningfully newer/older, some method signatures may have shifted.
- **`Docx/DocxTemplateBuilder.swift`** — `Archive(accessMode: .create)` / `archive.addEntry(with:type:uncompressedSize:bufferSize:provider:)` / `archive.data` (ZIPFoundation).
- **`Services/SpeechRecognitionService.swift`** — `AVAudioApplication.requestRecordPermission` is the iOS 17+ replacement for the deprecated `AVAudioSession.requestRecordPermission`; should be fine at our iOS 17 deployment target.
- **`Docx/DocxXML.swift` / `XMLParts.swift`** — hand-written OOXML (WordprocessingML). I built this against the exact structure extracted from `FAA_Field_Report_Template.docx` (colors, fonts, table grid widths in twips, header mechanics), but it's realistically the single highest-risk part of this codebase for **rendering** bugs that won't show up as compiler errors — Word/Pages might open the file but render something subtly wrong (a missing namespace, a misplaced element). **Test this first and hardest**: generate a report with a couple of line items and photos, open the `.docx` in real Word (or Pages/Google Docs as a second opinion), and compare against `Template page 1.png` / `Template page 2.png`.

## 5. Phase 2/3 additions (built by parallel agents, then wired together by hand)

No new SPM packages needed for these — MapKit and PDFKit are system frameworks.

### Floor plans (`Features/FloorPlan/`, `Services/FloorPlanGeoreferencingService.swift`, `Services/FloorPlanStorageService.swift`, `Models/ProjectFloorPlan.swift`)

Reachable from a project's report list via the new map-icon toolbar button (`ReportsListView` → `FloorPlanManagementView`), and per-photo via the new pin-icon button on each photo thumbnail in `LineItemCaptureView` (→ `FloorPlanPinPlacementView`). Calibration (`FloorPlanCalibrationView`) is the highest-risk untested piece here — it's a from-scratch gesture-based MapKit overlay (pinch/rotate/pan a semi-transparent floor plan image over live satellite imagery, deliberately replacing the old slider UI). Needs a real device and an actual building to test meaningfully; the agent's own notes flag `baseDisplayFraction`/PDF rasterization size as untuned defaults. `MagnifyGesture`/`RotateGesture` (iOS 17 gesture APIs, not the deprecated `MagnificationGesture`/`RotationGesture`) are used — double-check their `.Value` property names (`magnification`, `rotation`) compile as expected.

### Automated email send (`supabase/functions/send-field-report-email/`, `Services/EmailService.swift`, `Features/Export/SendEmailSheet.swift`)

Deployed and live (confirmed via `list_edge_functions`). Reachable from the report preview screen's new "Send to Recipients" button, alongside the original "Export & Email to Myself." **Won't actually deliver anywhere until you run:**
```
supabase secrets set RESEND_API_KEY=<your Resend API key>
```
Until then, `SendEmailSheet` will show "Email sending isn't set up yet — ask your admin to configure it" — that's the expected, handled state, not a bug. Once you have a Resend account with a verified sending domain, also set:
```
supabase secrets set RESEND_FROM_EMAIL="FA Tools <reports@yourdomain.com>"
```
Without that second one, it defaults to Resend's sandbox sender, which **only delivers to the Resend account owner's own address** — fine for a first smoke test, not for real use.

### AI auto-title generation — explicitly not built

Was in scope for Phase 3 per the plan, but I stopped that specific piece of work mid-flight on direct instruction not to implement it. Nothing was written for this (no `TitleGenerationService`, no title-generation button) — flagging here in case that instruction doesn't match what you intended, since it came through a side channel I can't fully audit. Say the word if you want it built after all.

## 6. Suggested first test pass

1. Build and run on a physical iPhone (camera/mic/GPS need real hardware — the simulator can't test capture, on-device dictation, or floor plan calibration).
2. Sign up a test account, create a project with 1-2 floors.
3. Create a field report, add a line item with 2+ photos in one slot (tests the multi-photo grid), dictate into the description field.
4. Flag one item as an open follow-up item, create a second report for the same project, and confirm it shows up under "Import Open Items."
5. From the report list, set up a floor plan for one level (upload → gesture-calibrate against a real building), then from a photo on an item at that level, place/adjust its pin.
6. Tap **Preview & Export** → confirm the generated `.docx` opens correctly and looks right against the template screenshots. Try **Send to Recipients** too (after setting the Resend secret).
7. Turn on Airplane Mode and repeat steps 2-6 where possible — capture/dictation/preview/export should all still work; floor plan calibration and "Send to Recipients" inherently need connectivity (live map imagery, backend call) and should fail gracefully, not crash. Turn connectivity back on and confirm `SyncService` pushes everything up (check the Supabase dashboard) and provisional "DRAFT" report/item numbers get replaced with real ones.

## 7. Deliberately deferred (not in this pass)

- **Background sync** (`BGTaskScheduler`) isn't wired up — sync currently runs on connectivity changes and after every local mutation, which covers normal foreground use. Background refresh would need a `BGTaskSchedulerPermittedIdentifiers` array in Info.plist (another array-typed key I didn't want to hand-edit blind) plus registration code.
- **AI auto-title generation** — see above; skipped on explicit instruction, not forgotten.
