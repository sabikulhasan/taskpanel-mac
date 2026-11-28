<img src="Branding/TaskPanel.png" width="112" alt="TaskPanel logo">

# TaskPanel

**Keep your Google Tasks in view.**

A native Swift menu-bar app for Google Tasks. Choose any Google task list in the panel. Tasks appear with their children indented. Use + beside a top-level task to add a child. The circle completes or reopens an item. Read task notes by hovering over the title. Grab the six-dot handle at the left of a task and drag it onto another task to reorder them in Google Tasks. Subtasks can be reordered under the same parent.

Drag the panel by its background. The paper title bar always shows TaskPanel. Click the paper or its ellipsis to reveal Hide, the Day/Night appearance switch, and the labeled opacity slider. Click outside to tuck away these controls. Hide puts the notebook away until you reopen it from the menu bar. The TaskPanel menu-bar icon provides show/hide, click-through, disconnect and quit. It stays available when the panel ignores clicks. Google is the source of truth. Refresh manually or wait for the one-minute poll. Changes require an internet connection.

## Windows preview

TaskPanel is also available for Windows. The [Windows setup guide](windows/README.md) covers downloads, Google sign-in, and building from source. Find the Apple Silicon and Windows previews under [Releases](https://github.com/sabikulhasan/taskpanel-mac/releases).

## Download the preview

Download the ZIP from [Releases](https://github.com/sabikulhasan/taskpanel-mac/releases). This preview targets Apple Silicon with macOS 14 or later and is ad hoc signed. Apple notarization is pending, so Gatekeeper may interrupt the first launch.

For this preview, enable Google Tasks API in your own Google Cloud project and download an OAuth client JSON for **Desktop app**. Open TaskPanel, click **Sign in with Google**, choose that JSON, then approve access in your browser. TaskPanel saves the selected client locally and stores the refresh token in Keychain.

## Build on Mac
Install Xcode command line tools. Run ./build.sh and open dist/TaskPanel.app. For sign-in, set GOOGLE_DESKTOP_CLIENT_FILE to the path of a Google OAuth Desktop client JSON when building. Enable Google Tasks API in its project. A maintainer supplies this configuration once for a release. Users of a configured release only sign in. Each user’s refresh token stays in macOS Keychain. Desktop OAuth clients are public clients; never bundle user tokens or service-account credentials.

## Distribute
Build on the target CPU architecture. Use a dedicated Google project configured for the public audience and complete applicable OAuth verification. For a normal Gatekeeper experience, set SIGN_IDENTITY to your Developer ID Application identity, notarize and staple the app, then zip it with ditto and attach it to a GitHub Release. The default build is locally signed. This preview supports selecting existing lists, viewing task notes, creating tasks/subtasks and toggling completion. Date editing, moving tasks between parents, and Windows builds are outside this preview.

## License
MIT
