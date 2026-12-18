# Server pane implementation plan

Implement the approved [3A Profile Card](design.md) on `feature/server-pane-ux`. Keep the server profile, editor, and shared header in the existing SwiftUI structure. Use the current `Floodlight` Xcode scheme for verification.

## Parallel work

| Work | Owner and files | Dependency |
| --- | --- | --- |
| Profile storage and editing | Model builder owns `Floodlight/ConnectionStore.swift` and focused `FloodlightTests/` coverage. | Use the editor contract below. |
| Profile Card and app header | UI builder owns `Floodlight/ServerView.swift`, `AppShell.swift`, `BrandStyle.swift`, and the existing `FloodlightUITests/` entry flow. | Use the same contract. Render previews independently while the model is being implemented. |
| Integrated verification | Test worker runs the complete scheme from the integrated commit and exercises the Server flow against the dedicated Deluge fixture. | Requires both builder branches. |

Use separate feature worktrees from this plan commit. Review and integrate the builder commits into `feature/server-pane-ux`, then verify that it contains both changes before opening the PR to `develop`.

## Editor and storage contract

- Add `draftName` and `savedServerName` to `ConnectionStore`. The display name resolves to the saved name or the saved endpoint host. `prepareServerDraft()` fills URL and name from the committed profile and blanks the password. It clears `serverDraftResult` and pending confirmation while leaving the live connection state available to the card. Use it when opening or canceling an editor. Keep the editor's mode in `ServerView`.
- Add `canReuseSavedPassword` and `canSaveNameOnly` from the same normalized draft endpoint used by `saveAndTest()`. The latter requires a matching saved endpoint, empty password, and a different normalized optional name. `saveName() -> Bool` guards a busy or confirming store, writes the new name, then publishes success. Preserve `profileRevision`, client, status, endpoint, pin, and password. On failure keep the draft and put an error in form feedback. Separate form feedback from live read failures so an offline or Keychain status remains meaningful after cancel and save.
- Return success from `saveAndTest()`, `acceptConfirmation()`, and `forget()` so the UI can return to the read-only or empty view after a committed operation. Pending approval, a decline, or a failed operation leaves the editor open. Preserve the existing HTTP and TLS approval, credential reuse, and test error paths. Keep Cancel and save mutations unavailable during a connection test, and continue to offer the existing confirmation-specific Cancel. `retrySavedConnection()` re-reads the Keychain item, preserving the distinction between missing, readable, and failed reads.
- Add optional `name` to the existing `SavedConnection` Codable payload. Use a write-first update and normalize surrounding whitespace. Compare endpoint, credential and fingerprint for revision changes so name metadata cannot invalidate queue or inspector state. Use the default Keychain query for production and a small injectable read/write/delete adapter around it for deterministic storage tests. Keep the service and access settings the same for existing installations.

## Presentation

- Have the Server tab render its own screen title and inline state inside the existing app frame and scroll behavior. In the configured card, show name and labeled state, full-width wrapping URL, and a full-width Edit button. Empty shows Add Server. Keychain failure shows its error and Retry. In Edit, keep URL, secure password, name, and the existing confirmation content, with Save Name or Save & Test, Cancel, and a red trash **Forget Server** action. Preserve existing accessibility identifiers and add identifiers for the card, Edit, Add Server, Retry, and name field.
- Update `BrandHeader` across tabs with `savedServerName`. Give its indicator an accessible status, including No server and saved-connection unavailable. Keep the visible brand and resolved name, omit the visible Connected label, and reflow long names and larger text. Use a shared adaptive destructive color for the approved red Forget Server treatment.

## Verification and release

- Use isolated profile storage in unit tests for legacy decoding, empty vs failed reads, retry, offline rename, blank fallback, write failure, and revision stability. Update the existing UI setup test to enter through Add Server and retain its HTTP cancellation coverage. Cover Cancel and read-only to Edit navigation with a synthetic or dedicated fixture.
- Run the complete shared scheme on a clean iPhone 17e simulator with iOS 27.2 via SSH on `macbook`, using the installed Xcode and ad hoc simulator signing. Verify configured, edit, empty, and error layouts in light/dark and normal/accessibility sizes. Use the existing dedicated Deluge Docker fixture for authenticated save, endpoint or password test failure, name persistence, and forget. Use isolated test data and keep access details out of Git and logs. Record the tested Deluge version and any checks blocked by fixture or device availability.
- Verify the simulator check on the exact feature PR head before merging into `develop`. Follow [branch and release conventions](../../../CONTRIBUTING.md) for the next semantic version. Verify the release branch with the test fixture, merge its PR into `main`, publish the annotated tag and GitHub release, then reconcile `main` into `develop`. Attempt an install of the verified tagged build on the paired iPhone when available and confirm the version and build without launching the app.
