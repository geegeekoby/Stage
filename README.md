# Stage

Dynamic Stage for iPhones without a jailbreak. Stage is one sideloaded app that
runs imported (decrypted) apps inside itself, each in its own floating stage,
using Dynamic Stage's layout and keyboard rules.

- Bundle ID: com.geegeekoby.stage, URL scheme stage://
- Built unsigned by GitHub Actions (macOS). Every push to main makes a new
  release, version 0.1.<run number>. Sign and install the IPA with Assign.

## How it works

1. Import a decrypted .ipa. Stage unzips it into its private storage.
2. Prepare: the app's executable is patched into a loadable library
   (Stage/Loader/STMachO.m) and the whole app is re-signed with your
   certificate and Stage's own provisioning profile (zsign). iOS only lets
   Stage load code signed by the same team, so this must be the certificate
   Assign used to install Stage.
3. Open: Stage dlopens the app, redirects its bundle, defaults and folders to
   its own container, runs its main() up to UIApplicationMain, then starts its
   app and scene delegates against Stage's scene (Stage/Loader/STGuestRuntime.m).
   The windows it makes become the stage's content.
4. StageManager arranges stages with the ported Dynamic Stage geometry
   (Stage/Stages/StageLayout.swift): two stacked halves, typed-in stage above the
   keyboard, the rest slide off the side, minimised stages become corner chips.

## Certificate hand-over from Assign

Stage declares the .p12 document type, so a .p12 exported from Assign can be
opened in Stage from the share sheet (or picked in Files). Stage asks for the
password, checks it, and keeps it in memory only. The .p12 is stored in Stage's
private Application Support folder. A later Assign build could add a
"Send to Stage" button that shares the same file.

## Limits of this first version

- Apps built on SwiftUI's App lifecycle can't start yet (detected at import).
- Extensions, widgets, push and background modes don't run inside a stage.
- Every guest shares Stage's process: a guest crash closes Stage, and a guest
  stays loaded until Stage quits.
- Keychain, app groups and URL schemes aren't separated per guest yet.

See ACKNOWLEDGEMENTS.md for credits.
