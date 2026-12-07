# Calli - Technical Documentation for AI Agents

> **⚠️ IMPORTANT FOR AI AGENTS**: This file (`AGENTS.md`) and `CLAUDE.md` are clones and must be kept in sync.
>
> Update both files when changes are **substantial** and meaningfully affect future agent understanding (for example: architecture, data flow, storage/permissions, threading behavior, user-facing workflows, or major bug fixes).
>
> For minor tweaks (small UI polish, copy edits, tiny refactors), updates are optional. Do **not** churn these docs on every small code change.
>
> If one file is updated, mirror the same change in the other file immediately.

## Product Vision & User Experience

### What is Calli?

Calli is a **distraction-free writing environment** for macOS designed around the concept of stream-of-consciousness writing and video journaling. The core philosophy is to remove barriers between thought and writing by creating a minimalist, opinionated interface that prioritizes the act of writing over formatting, organization, or editing.

### User Experience Philosophy

**Core Principles:**
1. **No Backspace (Optional)**: Users can disable the backspace key to encourage forward-thinking writing without self-editing
2. **Timed Sessions**: Built-in timer (default 15 minutes) creates focused writing sprints
3. **Auto-Everything**: Auto-save, auto-new-entry, auto-timestamp - the app manages logistics so users can focus on writing
4. **Local-First**: All data stays on the user's machine in plain markdown files they can access directly
5. **Minimal UI**: Most UI elements hide during timed sessions, leaving only the text

### Use Cases

**Primary Use Case - Stream of Consciousness Writing:**
- Users open the app and start writing immediately (no "New Document" dialog)
- The app creates a new entry automatically at the start of each day
- Writing is saved continuously with no manual save action
- Timer creates urgency and prevents over-editing
- Backspace disable forces forward momentum in thinking

**Secondary Use Case - Video Journaling:**
- Quick video capture for visual thoughts/ideas
- Video entries stored alongside text entries in chronological history
- One-click recording with built-in timer
- Local storage ensures privacy for personal video journals

**Tertiary Use Case - AI-Assisted Reflection:**
- "Chat" button sends writing to ChatGPT or Claude
- Prompts designed to help users reflect on and understand their writing
- AI provides feedback, questions, or analysis of stream-of-consciousness text

**Hidden Power Feature - Long-Form Writing:**
- Despite minimalist interface, supports full markdown
- Entries can be exported as PDFs
- Font and size customization for comfort during long sessions
- Dark mode for night writing

## Overview

Calli is a native macOS writing application built with SwiftUI that allows users to write text entries and record video entries. All data is stored locally in `~/Documents/Calli/`.

### Identity

Calli is a fork of farzaa/freewrite, renamed on 2026-12-07. The app target,
scheme and product are `Calli`, the bundle id is `com.promethevslabs.calli`, and
the signing team is `MAK855QGSV`. The app is sandboxed, so `~/Documents/Calli`
in this file means `Documents/Calli` inside the app container:
`~/Library/Containers/com.promethevslabs.calli/Data/Documents/Calli`. Builds made
before the rename used bundle id `app.humansongs.freewrite` and kept their entries
in that container's `Documents/Freewrite`; Calli never reads that folder.

## Architecture

### Technology Stack
- **Framework**: SwiftUI (macOS)
- **Minimum macOS Version**: 14.0
- **Language**: Swift 5.0
- **Build System**: Xcode
- **Media**: AVFoundation for camera/video recording

### Project Structure

```
calli/
├── Calli.xcodeproj/          # Xcode project file
├── Calli/
│   ├── CalliApp.swift        # App entry point
│   ├── ContentView.swift         # Main view (1400+ lines)
│   ├── VideoRecordingView.swift  # Video recording interface
│   ├── VideoPlayerView.swift     # Video playback interface
│   └── Calli.entitlements    # App permissions
├── CLAUDE.md                     # This file
└── AGENTS.md                     # Duplicate of this file
```

## Phase 1 foundations

`Calli/Storage/StorageLocation.swift` owns the sandbox-aware entries root;
ContentView still creates directories and keeps existing filenames and video paths.
See `docs/STORAGE.md` for the verified signing and storage findings.
`Calli/Storage/EntryFrontmatter.swift` provides a standalone, lossless optional
metadata codec. It is deliberately not connected to the editor or autosave yet:
the existing loader strips newlines and saves the entire editor string. Do not
add metadata to live entries until body-only editing and metadata retention are wired.
`Calli/Security/KeychainStore.swift` wraps local generic passwords under
`com.calli.secrets`, with status-only errors and no logging. The only added entitlement is outgoing
network client access.
Unit tests compile the storage helpers directly without an app host, so they do
not launch ContentView or access personal entries. Run only the unit-test target;
the upstream UI-test templates launch the real app.

## Phase 2 Notion publishing (live verified once)

`Calli/Publishing/` contains the injected transport, Notion adapter, fallback
block chunker and file sync service. Nothing is wired to ContentView or autosave.
Tests use an in-memory mock and dummy authorization data, never URLSession or the
Keychain. No live Notion requests or secret writes are part of routine tests.
One opt-in live smoke run on 2026-12-06 (UTC) confirmed create and update against
the real Blog Posts database; see "Live smoke result" in `docs/NOTION.md`.
`NotionConfiguration.swift` owns both Blog Posts ids and API version 2026-03-11.
The production token provider reads `notion-token` from `com.calli.secrets`.

Create sends Status `writing`; update sends Status only for an explicit supported
`calli_status`. Without a remote read, an explicit local status can overwrite a
remote `kiv`, `not worth` or `give up`; an absent status preserves it. Optional
`published_date` is sent only when the effective outgoing status is `published`.
Unsupported known frontmatter fails before publishing. Unknown keys and body are
preserved on ID write-back. Paths under Videos (including symlinks) are refused.

Reuse one `NotionSyncService` per publishing session. It rejects concurrent pushes
of the same file, persists the returned id atomically, and retains a pending result
if persistence fails so the next call retries disk before networking. There are no
automatic network retries. A lost create response or process exit before durable
ID write-back still needs manual reconciliation in Notion to avoid a duplicate.
The fallback chunker is standalone, not an automatic append retry after a partial
markdown operation. See `docs/NOTION.md` before any separately authorized live test.
`scripts/notion-live-test.sh --compile-only` builds the opt-in smoke harness without
Keychain or network access. Live execution requires `CALLI_LIVE_TEST=1` and passes
the token only through `CALLI_NOTION_TOKEN`. Its transport restricts requests to
one create and the two update PATCHes for that returned page, blocking recreation
and redirects. Never run it as part of routine tests.

## In-app chat (`Calli/AI/`)

Chat about an entry inside the app, with Claude or OpenAI, using the person's own
API key. This is the first feature where the app itself sends journal text off the
Mac, and only after the person picks "Chat here".

- **Keys**: `AIKeyStore` keeps keys in the Keychain (`com.calli.secrets`, accounts
  `anthropic-api-key` and `openai-api-key`). A saved key wins; `ANTHROPIC_API_KEY`
  or `OPENAI_API_KEY` from the environment is used only when nothing is saved, and
  Settings says so. A Keychain read that fails is `AIKeySource.unreadable`, never
  "nothing saved": chat stops with an error instead of falling back to an
  environment key that may belong to another account. Key state is re-read
  before every reply, so "Try again" works once the Keychain is unlocked. Views only ever get an `AIKeySource`, never a key. Keys must
  not appear in logs, request bodies or error text: authentication failures use a
  fixed message and other provider messages pass through `AIError.scrub`.
- **Testing a key**: `AIController.testAndSave` makes one model-list call, saves
  the key only if it works, and fills the model picker from the reply. A rejected
  replacement leaves the working key in place.
- **Clients**: `AnthropicClient` (Messages API, `anthropic-version: 2026-10-21`)
  and `OpenAIClient` (Responses API, `store: false`) over an injected
  `AITransport`. Swift has no official SDK for either, so both use raw HTTP with
  streaming. The URLSession transport refuses redirects because requests carry the
  key in a header. Claude's default model is `claude-opus-5-5`; models that accept
  it get the `fallbacks: "default"` parameter so a declined request can be re-run
  on another Claude model.
- **Failures**: no automatic switch between providers. A failure before any text
  offers "Try again" and, when the other provider has a key, "Try with ..." (its
  model list is fetched then if it was never listed). A
  failure after text has arrived keeps the partial reply marked "Cut off" and only
  offers "Try again", which starts a fresh reply on the same model
  (`ChatViewModel.modelInUse`). A follow-up typed after a cut-off reply keeps that
  reply as context. Reopening a chat that ended cut off or unanswered restores
  "Try again".
- **Sessions**: `ChatSessionStore` writes one JSON file per chat under
  `Calli/Chats/<entry name>/`. The entry loader only reads `.md` files in the
  Calli folder itself, so chats never show up as entries. Opening chat on an
  entry resumes its latest chat; "New chat" starts another and keeps the old file.
  Deleting an entry deletes its chats first and keeps the entry if that fails, so
  it can be retried. Entries with a chat get a mark in History. A failed write
  sets `hasUnsavedChanges`: the panel says so, the chat stays in memory, and the
  next change retries the save.
- **What is sent**: the existing reflection prompt for that provider, the entry
  text (or video transcript), then the conversation. The text comes from
  `chatSourceText(for:)`, which is tied to the chat's own entry: live text while
  that entry is on screen, its saved file otherwise. Never hand a chat a reader
  that follows the window's current selection. The opening request is a
  hidden "kickoff" turn. Starting a chat keeps the browser chat's rules: not the
  welcome guide, and a text entry needs 350 characters.
- **UI**: `ChatPanelView` sits to the right of the editor (History and chat are not
  shown together). Its buttons, including Close, Send and Stop, follow the Bar
  setting like the bottom bar does.
  Chat menu rows use `NavStyle.menuStyle`: labels only in Text style, icon plus
  label otherwise, because an icon-only menu is hard to read. `AIEnvironment.shared` holds the one `AIController` used by
  every window and the Settings page, and the `ChatRegistry`. The registry hands
  out exactly one live `ChatViewModel` per entry: two windows on different
  entries get different chats, and two windows on the same entry share one, so
  neither can overwrite the other's copy of the file. Always get a chat from the
  registry and delete chats through it; `deleteChats` invalidates the live chat
  so a reply still in flight cannot write the files back. Closing the panel does
  not stop a reply; it finishes and is saved.
- **Tests** use an in-memory transport and secret store with dummy keys. Never add
  a test that calls URLSession or the Keychain, and never run a live provider call
  as part of routine tests.
- **Debug builds only**: `-aiBaseURLAnthropic` and `-aiBaseURLOpenAI` launch
  arguments point both clients at a server on `127.0.0.1`, and with both set
  `-aiDebugFakeKeys YES` swaps the Keychain for a fixed made-up key. Use these for
  screenshots; they are compiled out of Release.

## Brand assets

`.brand/` holds the Calli mark, lockups, banners, palette and rules (`.brand/brand.md`).
The app icon set `Calli/Assets.xcassets/AppIcon.appiconset` is a straight copy of
`.brand/png/app-icon-macos-{16..1024}.png`; when the brand icon changes, copy the
sizes again rather than editing the asset catalog by hand.

## Data Model

### Entry Types

```swift
enum EntryType {
    case text
    case video
}

struct HumanEntry: Identifiable {
    let id: UUID
    let date: String              // Display format: "MMM d" (e.g., "Feb 20")
    let filename: String          // Format: [UUID]-[YYYY-MM-DD-HH-mm-ss].md
    var previewText: String       // First 30 chars or "Video Entry"
    var entryType: EntryType      // .text or .video
    var videoFilename: String?    // Format: [UUID]-[YYYY-MM-DD-HH-mm-ss].mov
}
```

### File Storage

**Location**: `~/Documents/Calli/`

**Text Entries**:
- Format: Markdown (.md)
- Naming: `[UUID]-[YYYY-MM-DD-HH-mm-ss].md`
- Content: Plain UTF-8 text
- Example: `[6910BBDE-75FC-415C-ABB9-C76644B037B2]-[2026-02-20-08-01-04].md`

**Video Entries**:
- Format: QuickTime Movie (.mov)
- Naming: `[UUID]-[YYYY-MM-DD-HH-mm-ss].mov`
- Metadata: Corresponding `.md` file with "Video Entry" text in `~/Documents/Calli/`
- Storage layout: `~/Documents/Calli/Videos/[UUID]-[YYYY-MM-DD-HH-mm-ss]/`
- Directory contents:
  - `[UUID]-[YYYY-MM-DD-HH-mm-ss].mov`
  - `thumbnail.jpg`
  - `transcript.md` (optional; speech transcript for that recording)
- Example directory: `~/Documents/Calli/Videos/[6910BBDE-75FC-415C-ABB9-C76644B037B2]-[2026-02-20-08-01-04]/`

## Key Components

### ContentView.swift

The main view containing all UI and business logic.

#### State Variables (Selection)

```swift
@State private var entries: [HumanEntry] = []           // All loaded entries
@State private var text: String = ""                    // Current text editor content
@State private var selectedEntryId: UUID? = nil         // Currently selected entry
@State private var showingVideoRecording = false        // Video recording overlay visibility
@State private var currentVideoURL: URL? = nil          // Video playback URL
@State private var showingSidebar = false               // History sidebar visibility
@State private var colorScheme: ColorScheme = .light    // Light/dark theme
@State private var fontSize: CGFloat = 18               // Text size (16-26px)
@State private var selectedFont: String = "Lato-Regular"// Current font
@State private var timerIsRunning = false               // Timer state
@State private var timeRemaining: Int = 900             // Timer (seconds)
@State private var backspaceDisabled = false            // Backspace lock
```

#### Core Functions

**Entry Management**:
- `loadExistingEntries()` - Loads all .md and .mov files from documents directory
- `createNewEntry()` - Creates new text entry
- `saveEntry(entry:)` - Saves text to .md file
- `loadEntry(entry:)` - Loads text or video for display
- `deleteEntry(entry:)` - Deletes entry and associated files
- `saveVideoEntry(from:)` - Saves recorded video and creates metadata

**Important**: When modifying the `entries` array from async contexts, wrap in `DispatchQueue.main.async` to prevent collection mutation crashes.

### VideoRecordingView.swift

Handles camera access and video recording.

#### CameraManager Class

```swift
class CameraManager: NSObject, ObservableObject {
    @Published var isRecording = false
    @Published var recordingTime: Int = 0
    @Published var permissionGranted = false

    private var captureSession: AVCaptureSession?
    private var videoOutput: AVCaptureMovieFileOutput?
    private var previewLayer: AVCaptureVideoPreviewLayer?
}
```

**Key Methods**:
- `setupCamera()` - Configures AVCaptureSession with video/audio inputs
- `startRecording(to:)` - Begins recording to temporary file
- `stopRecording()` - Stops recording and triggers completion handler
- `cleanup()` - Releases camera resources

**Critical**: Always use `beginConfiguration()` and `commitConfiguration()` when modifying AVCaptureSession to prevent crashes.
**UI Pattern**: The recorder is rendered as an immersive edge-to-edge overlay with a transparent bottom nav and a floating circular record control.

### VideoPlayerView.swift

Simple AVKit-based video player for playback.

```swift
struct VideoPlayerView: View {
    let videoURL: URL
    @State private var player: AVPlayer?
}
```

## UI Layout

### Main Interface

```
┌─────────────────────────────────────────────────────────┐
│                                                         │
│                    Text Editor Area                     │
│              (or Video Player if video)                 │
│                                                         │
├─────────────────────────────────────────────────────────┤
│  Bottom Nav Bar:                                        │
│  [16px] • [Lato] • [Arial] • [System] • [Serif] • ...  │
│  ... [15:00] • [🎥] • [Chat] • [Backspace] • [...]     │
└─────────────────────────────────────────────────────────┘
```

### Sidebar (History)

```
┌──────────────┐
│   History    │
├──────────────┤
│ 📹 Video...  │ ← Video entry with thumbnail
│ Feb 20       │
├──────────────┤
│ This is a... │ ← Text entry with preview
│ Feb 19       │
├──────────────┤
│ Another ...  │
│ Feb 18       │
└──────────────┘
```

## Navigation Bar Items

The bar draws each item as an icon, a title, or both, following the Bar setting
(`NavStyle`, default text). Icon-only bars drop the dot separators and show each
title as a tooltip. `NavBarButton` in `Calli/Settings/SettingsMenuView.swift`
owns the hover and cursor handling for these items.

### Left Side
- **Settings**: Opens the settings menu (see below)
- **Copy Transcript**: Shown next to Settings when viewing a video entry that has a transcript

### Right Side (Utilities)
- **Timer**: Shows time remaining, click to start/stop, double-click to reset. The countdown stays visible in every bar style
- **Video**: Opens immersive video recording overlay
- **Chat**: Opens the chat menu: "Chat here" (in-app chat, see below), then the ChatGPT, Claude and Copy Prompt browser options
- **New Entry**: Creates new text entry
- **History**: Shows/hides sidebar

### Quick Settings and the Settings Page

Settings live in two places:

- **Quick settings** (`SettingsMenuView`): a panel drawn inside the window above
  the Settings button, for what a writer changes mid-session. Rows: Font, Size,
  Theme, Backspace (hidden while viewing a video entry), Fullscreen, and "All
  settings", which opens the Settings page. It is not an `NSPopover`: a popover
  centres on its anchor and hung outside the window's left edge. Clicking outside
  the panel, clicking Settings again or pressing Escape closes it.
- **Settings page** (`SettingsPageView`): the app's `Settings` scene (app menu,
  Settings, or Command-comma) with vertical tabs. Appearance holds Theme, Bar
  (Icons, Text, Both), Font and Size. AI holds the API keys and the model. It
  shares values with the main window through `@AppStorage`, so changes apply at
  once. New settings go here; add to quick settings only what is changed while
  writing.

Fonts: Source Serif (bundled, the default), Lato, Arial, System, Times, Random.
A "Bureau" option leads the list, and becomes the default, only when STK Bureau
Serif is installed on the Mac. That font is paid, so never bundle it.

Models live in `Calli/Settings/AppearanceSettings.swift`: `AppTheme`,
`ResolvedTheme`, `ThemePalette`, `NavStyle`, `SettingsTab` and `FontCatalog`.
ContentView reads them through small computed wrappers over `@AppStorage`, and its
`colorScheme` property is now derived from the theme (cream counts as light).
`SettingsRow`, `SettingsChip` and the pickers in `SettingsMenuView.swift` are
shared by both places.

## Video Recording Flow

1. User clicks video camera icon (🎥)
2. Camera icon switches to a small spinner while preflight runs
3. App requests/validates **all required permissions**: camera + microphone + speech recognition
4. If any permission is missing, recorder is **not** presented; a compact popover above the camera icon explains what is missing and links to System Settings
5. Once camera session is fully ready (plus a short presentation delay), `VideoRecordingView` is rendered via `.overlay` on top of `ContentView` with animations disabled for open/close (plain swap, no transition)
6. Camera preview fills the entire window content area edge-to-edge
7. Transparent bottom nav appears over video with: `Close`, recording status, recording control text (`Start Recording` / `Stop Recording`), and timer
8. User clicks "Start Recording"
   - Recording begins to temp file
   - Timer starts counting up
   - Button changes to "Stop Recording"
9. User clicks "Stop Recording"
   - Recording stops
   - Speech transcript is finalized (spacing + sentence endings/capitalization)
   - `onRecordingComplete` closure called with temp URL + finalized transcript
10. `saveVideoEntry(from:transcript:)` called
   - Creates per-entry video directory in `~/Documents/Calli/Videos/[UUID]-[date]/`
   - Video copied from temp to `~/Documents/Calli/Videos/[UUID]-[date]/[UUID]-[date].mov`
   - Thumbnail generated once and saved to `~/Documents/Calli/Videos/[UUID]-[date]/thumbnail.jpg`
   - Transcript saved to `~/Documents/Calli/Videos/[UUID]-[date]/transcript.md` when available
   - Metadata file created: `[UUID]-[date].md` with "Video Entry"
   - Entry added to `entries` array (on main thread), selected immediately, and loaded into the main view
   - Playback starts automatically with audio enabled
   - Overlay dismissed
11. If user clicks `Close` while recording, the temp recording is discarded and no entry is created; recorder dismisses first, then camera cleanup runs on disappear

## Video Playback Flow

1. User clicks video entry in sidebar
2. `loadEntry(entry:)` checks `entry.entryType`
3. If `.video`:
   - Sets `currentVideoURL` to video file path
   - Clears `text`
4. Main view checks `if let videoURL = currentVideoURL`
5. Shows `VideoPlayerView(videoURL:)` instead of TextEditor
6. Video auto-plays muted with standard AVKit controls

## Entry Loading Logic

On app launch (`onAppear`):

1. `loadExistingEntries()` called
2. Reads all files from `~/Documents/Calli/`
3. Filters for canonical `.md` entries and derives expected `.mov` name from each `.md`
4. For each `.md` file:
   - Extracts UUID and date from filename via regex
   - Checks for corresponding `.mov` in this order:
     - `~/Documents/Calli/Videos/[entry-base]/[entry].mov` (current layout)
     - `~/Documents/Calli/Videos/[entry].mov` (legacy flat layout)
     - `~/Documents/Calli/[entry].mov` (oldest legacy layout)
   - Creates `HumanEntry` with appropriate type
5. Sorts entries by date (newest first)
6. Applies launch selection rules in order:
   - If newest entry is a video entry: create a new text entry and select it (never open directly into video on app launch)
   - Else if no entries: create welcome entry
   - Else if no empty entry exists for today (and app is not in the single-welcome-entry state): create a new empty entry
   - Else select the most recent empty entry from today (or the welcome entry if it's the only entry)

## Auto-Save Behavior

Text is auto-saved on every change:

```swift
.onChange(of: text) { _ in
    if let currentId = selectedEntryId,
       let currentEntry = entries.first(where: { $0.id == currentId }) {
        saveEntry(entry: currentEntry)
    }
}
```

## Permissions

Required entitlements in `Calli.entitlements`:

```xml
<key>com.apple.security.app-sandbox</key>
<true/>
<key>com.apple.security.files.user-selected.read-write</key>
<true/>
<key>com.apple.security.device.camera</key>
<true/>
<key>com.apple.security.device.audio-input</key>
<true/>
<key>com.apple.security.personal-information.speech-recognition</key>
<true/>
```

Privacy usage descriptions (in Xcode project build settings):

```
INFOPLIST_KEY_NSCameraUsageDescription = "Calli needs camera access to record video entries."
INFOPLIST_KEY_NSMicrophoneUsageDescription = "Calli needs microphone access to record audio with your video entries."
INFOPLIST_KEY_NSSpeechRecognitionUsageDescription = "Calli uses speech recognition to transcribe your video entries."
```

## Technical Nuances & Implementation Details

### Threading Model

The app uses a **hybrid threading approach**:

1. **Main Thread**: All UI updates and `@State` mutations
2. **Global Queue**: File I/O operations (reading/writing markdown files)
3. **AVFoundation Queue**: Camera setup and video capture

**Critical Threading Issue**:
SwiftUI's `ForEach` creates an enumerator over the `entries` array. If you modify this array (insert, remove, replace) while the enumerator is active, you get `NSGenericException: Collection was mutated while being enumerated`.

**Solution Pattern**:
```swift
// When in async context (camera completion handler, DispatchQueue callback):
DispatchQueue.main.async {
    self.entries.insert(newEntry, at: 0)  // Safe
}

// When in loadExistingEntries:
let loadedEntries = mdFiles.compactMap { ... }  // Work on local copy
entries = loadedEntries  // Assign once to @State
// Now safe to check entries.contains, entries.first, etc.
```

### File System Architecture

**Why UUID + Timestamp Naming?**

The filename format `[UUID]-[YYYY-MM-DD-HH-mm-ss].md` serves multiple purposes:

1. **UUID**: Ensures global uniqueness even if multiple devices sync to same folder
2. **Timestamp**: Human-readable sorting in Finder without opening files
3. **Brackets**: Makes regex extraction reliable: `\\[(.*?)\\]` and `\\[(\\d{4}-\\d{2}-\\d{2}-\\d{2}-\\d{2}-\\d{2})\\]`

**File Loading Algorithm**:

```swift
// 1. Get all files
let fileURLs = try fileManager.contentsOfDirectory(at: documentsDirectory, ...)
let mdFiles = fileURLs.filter { $0.pathExtension == "md" }

// 2. Parse each .md file
let entriesWithDates = mdFiles.compactMap { fileURL -> (entry, date, content)? in
    // Extract UUID from filename using regex
    let uuidMatch = filename.range(of: "\\[(.*?)\\]", options: .regularExpression)
    let uuid = UUID(uuidString: String(filename[uuidMatch].dropFirst().dropLast()))

    // Extract timestamp
    let dateMatch = filename.range(of: "\\[(\\d{4}-\\d{2}-\\d{2}-\\d{2}-\\d{2}-\\d{2})\\]", ...)
    let dateString = String(filename[dateMatch].dropFirst().dropLast())

    // Parse date for sorting
    dateFormatter.dateFormat = "yyyy-MM-dd-HH-mm-ss"
    let fileDate = dateFormatter.date(from: dateString)

    // Check for corresponding video
    let videoFilename = filename.replacingOccurrences(of: ".md", with: ".mov")
    let hasVideo = hasVideoAsset(for: videoFilename) // checks current + legacy locations

    // Read content for preview
    let content = try String(contentsOf: fileURL, encoding: .utf8)
    let preview = content.replacingOccurrences(of: "\n", with: " ")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
    let truncated = preview.isEmpty ? "" : String(preview.prefix(30)) + "..."

    return (entry: HumanEntry(...), date: fileDate, content: content)
}

// 3. Sort by actual date (not display date)
entries = entriesWithDates
    .sorted { $0.date > $1.date }  // Newest first
    .map { $0.entry }
```

**Why separate .md and .mov files instead of embedding?**

- User can open .md files in any text editor
- Video files can be played in QuickTime independently
- Easier to backup/sync text separately from large video files
- Transparent file format for user ownership
- Per-entry video directories keep each recording's media + thumbnail together

### Auto-Save State Machine

The app implements **continuous auto-save** with debouncing:

```swift
.onChange(of: text) { _ in
    if let currentId = selectedEntryId,
       let currentEntry = entries.first(where: { $0.id == currentId }) {
        saveEntry(entry: currentEntry)
    }
}
```

**State Transitions**:
1. User types character → `text` state updates
2. `.onChange` fires immediately
3. `saveEntry()` writes to disk synchronously (fast on SSD)
4. No loading spinner needed (happens in <10ms)

**Edge Case**: What if user switches entries before save completes?

```swift
Button(action: {
    if selectedEntryId != entry.id {
        // Save current entry BEFORE switching
        if let currentId = selectedEntryId,
           let currentEntry = entries.first(where: { $0.id == currentId }) {
            saveEntry(entry: currentEntry)
        }

        selectedEntryId = entry.id
        loadEntry(entry: entry)
    }
})
```

This ensures no data loss on rapid entry switching.

### Timer Implementation Details

The timer is **not a countdown** - it's a visual focus tool:

```swift
@State private var timeRemaining: Int = 900  // 15 minutes default
@State private var timerIsRunning = false

let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

.onReceive(timer) { _ in
    if timerIsRunning && timeRemaining > 0 {
        timeRemaining -= 1
    } else if timeRemaining == 0 {
        timerIsRunning = false
        // Show bottom nav again when timer expires
        bottomNavOpacity = 1.0
    }
}
```

**UI Behavior During Timer**:
- When timer starts: Bottom nav fades out after 1 second
- While running: Nav only appears on hover
- When timer ends: Nav fades back in

This creates **immersion** - the UI disappears, leaving only text and timer.

**Timer Adjustment**:
- Scroll wheel over timer: Adjust in 5-minute increments
- Click: Start/pause
- Double-click: Reset to 15 minutes

```swift
NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
    if isHoveringTimer {
        let scrollBuffer = event.deltaY * 0.25
        if abs(scrollBuffer) >= 0.1 {
            let currentMinutes = timeRemaining / 60
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, ...)
            let direction = -scrollBuffer > 0 ? 5 : -5
            let newMinutes = currentMinutes + direction
            let roundedMinutes = (newMinutes / 5) * 5
            timeRemaining = roundedMinutes * 60
        }
    }
    return event
}
```

### Backspace Disable Mechanism

**Implementation**:
```swift
@State private var backspaceDisabled = false

NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
    if backspaceDisabled && (event.keyCode == 51 || event.keyCode == 117) {
        return nil  // Swallow the event
    }
    return event
}
```

**macOS Key Codes**:
- 51: Delete/Backspace key
- 117: Forward delete (fn+delete)

**Why this matters**: Forces users to write without editing, embracing imperfection and maintaining flow state.

### Video Recording Architecture

**AVFoundation Setup Sequence**:

```swift
// 1. Create session
captureSession = AVCaptureSession()

// 2. Get devices
let videoDevice = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
let audioDevice = AVCaptureDevice.default(for: .audio)

// 3. Create inputs
let videoInput = try AVCaptureDeviceInput(device: videoDevice)
let audioInput = try AVCaptureDeviceInput(device: audioDevice)

// 4. CRITICAL: Begin configuration
captureSession?.beginConfiguration()

// 5. Configure session
captureSession?.sessionPreset = .high
captureSession?.addInput(videoInput)
captureSession?.addInput(audioInput)

// 6. Add output
videoOutput = AVCaptureMovieFileOutput()
captureSession?.addOutput(videoOutput!)
audioDataOutput = AVCaptureAudioDataOutput()
audioDataOutput?.setSampleBufferDelegate(self, queue: speechQueue)
captureSession?.addOutput(audioDataOutput!)

// 7. CRITICAL: Commit configuration
captureSession?.commitConfiguration()

// 8. Start running on background thread
DispatchQueue.global(qos: .userInitiated).async {
    self.captureSession?.startRunning()
}
```

**Startup/Teardown Safety Rule**:
- Trigger camera setup from a single lifecycle path (avoid duplicate `checkPermissions()` calls for the same view presentation).
- Call `startRunning()` only once per configured session startup path.
- Guard setup with a dedicated in-flight flag (e.g. `isSettingUpSession`) so repeated permission callbacks/onAppear events cannot run parallel setup work.
- Attach/bind `AVCaptureVideoPreviewLayer` only after `startRunning()` completes to avoid concurrent session mutations during startup.
- During teardown, prefer `stopRunning()` + releasing references over removing inputs/outputs while the session may still be transitioning states.

**Why `beginConfiguration()` / `commitConfiguration()`?**

AVCaptureSession maintains internal arrays of inputs/outputs. When you call `addInput()` or `addOutput()`, it mutates these arrays. If the session is actively running or if another thread is enumerating these arrays (for validation, etc.), you get collection mutation crash.

`beginConfiguration()` tells the session: "I'm about to make multiple changes, don't validate or enumerate until I'm done."

`commitConfiguration()` tells the session: "I'm done, now validate everything and update internal state."

**Recording Flow**:

```swift
// Start recording
videoOutput.startRecording(to: tempURL, recordingDelegate: self)

// Delegate callback when done
func fileOutput(_ output: AVCaptureFileOutput,
                didFinishRecordingTo outputFileURL: URL,
                from connections: [AVCaptureConnection],
                error: Error?) {
    DispatchQueue.main.async {
        self.onRecordingComplete?(outputFileURL)
    }
}
```

**Temporary File Strategy**:
- Record to temp directory: `FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("mov")`
- On completion: Copy to permanent location
- Why? If recording fails, temp file is auto-cleaned by OS

### Speech Transcription (Speech Framework)

Speech transcription in `VideoRecordingView` is implemented with Apple's `Speech` framework and runs in the background during recording:

1. Request speech auth with `SFSpeechRecognizer.requestAuthorization`.
2. Keep camera/video recording on `AVCaptureMovieFileOutput`.
3. Add `AVCaptureAudioDataOutput` to the same capture session and stream sample buffers to speech recognition.
4. Feed sample buffers into `SFSpeechAudioBufferRecognitionRequest` (`appendAudioSampleBuffer`).
5. Build partial + committed transcript text while recording (no live caption overlay rendered).
6. Finalize transcript on stop and persist it as `transcript.md` in that entry's video directory.

Key details:
- Camera, microphone, and speech recognition permissions are all required before opening the recorder.
- If any permission is denied, the app keeps the user in the writing view and shows a compact camera-icon popover with the missing permission(s).
- Transcription is started on recording start and stopped on recording stop.
- Final transcript formatting is applied at stop to improve readability before saving/copying.
- Video playback nav exposes `Copy Transcript` for saved video entries with a transcript file.
- App sandbox requires `com.apple.security.personal-information.speech-recognition` entitlement plus `NSSpeechRecognitionUsageDescription`.

### Video Thumbnail Generation Nuances

```swift
func generateVideoThumbnail(from url: URL) -> NSImage? {
    let asset = AVAsset(url: url)
    let imageGenerator = AVAssetImageGenerator(asset: asset)
    imageGenerator.appliesPreferredTrackTransform = true  // CRITICAL

    let cgImage = try imageGenerator.copyCGImage(at: CMTime(seconds: 0, preferredTimescale: 1), ...)
    return NSImage(cgImage: cgImage, size: NSSize(...))
}
```

**`appliesPreferredTrackTransform = true`**:

Videos recorded on front-facing camera are often rotated 90°. The video file contains a transform matrix that says "rotate this video when playing." Without `appliesPreferredTrackTransform`, the thumbnail would be sideways.

**Performance Note**: Thumbnails are generated once when a recording is saved and persisted as `thumbnail.jpg` in each entry's video directory. Sidebar rows load precomputed image files instead of extracting frames from `.mov` during render. For older entries without thumbnails, the app lazily generates once and saves for subsequent loads.

### Text Editor Header Behavior

Every entry starts with `\n\n` (two newlines):

```swift
TextEditor(text: Binding(
    get: { text },
    set: { newValue in
        if !newValue.hasPrefix("\n\n") {
            text = "\n\n" + newValue.trimmingCharacters(in: .newlines)
        } else {
            text = newValue
        }
    }
))
```

**Why?** Creates visual breathing room at top of page. All entries look like they start mid-page, not cramped at the top edge.

### Entry Creation Logic

**Complex Decision Tree**:

```swift
if entries.isEmpty {
    // First time user → create welcome entry
    createNewEntry()
} else if !hasEmptyEntryToday && !hasOnlyWelcomeEntry {
    // No empty entry for today → create new entry
    createNewEntry()
} else {
    // Select most recent empty entry from today
    if let todayEntry = entries.first(where: { isFromTodayAndEmpty }) {
        selectedEntryId = todayEntry.id
        loadEntry(entry: todayEntry)
    } else if hasOnlyWelcomeEntry {
        // Only have welcome entry → select it
        selectedEntryId = entries[0].id
        loadEntry(entry: entries[0])
    }
}
```

**Date Comparison Complexity**:

Display dates are "MMM d" (e.g., "Feb 20") without year. To check "is this from today?":

```swift
let dateFormatter = DateFormatter()
dateFormatter.dateFormat = "MMM d"
if let entryDate = dateFormatter.date(from: entry.date) {
    // entryDate is now "Feb 20" in year 1 (default year)
    // Need to add current year to compare
    var components = calendar.dateComponents([.year, .month, .day], from: entryDate)
    components.year = calendar.component(.year, from: Date())

    if let entryDateWithYear = calendar.date(from: components) {
        let entryDayStart = calendar.startOfDay(for: entryDateWithYear)
        let todayStart = calendar.startOfDay(for: Date())
        return calendar.isDate(entryDayStart, inSameDayAs: todayStart)
    }
}
```

This handles edge cases like February 29th on non-leap years.

### Font System

**Available Fonts**: `FontCatalog.choices(bureau:)` lists the named fonts.
`FontCatalog.registerBundledFonts()` registers the bundled Lato and Source Serif 4
files at launch (regular for writing, bold so chat replies can show bold text and
headings); both are under the SIL Open Font License (`Calli/fonts/OFL.txt`
and `Calli/fonts/SourceSerif4-OFL.md`). `availableFonts` (every installed family)
feeds the Random option.

**Random Font Option**:
- Picks a random family from `availableFonts` and selects its upright regular member
- The settings menu shows the family name under the font list
- Clicking again picks a new random font

**Font Rendering**:
```swift
.font(.custom(selectedFont, size: fontSize))
```

`.custom()` falls back to system font if font not found, so app is resilient to missing fonts.

### Line Spacing Calculation

```swift
var lineHeight: CGFloat {
    let font = NSFont(name: selectedFont, size: fontSize) ?? .systemFont(ofSize: fontSize)
    let defaultLineHeight = getLineHeight(font: font)
    return (fontSize * 1.5) - defaultLineHeight
}

func getLineHeight(font: NSFont) -> CGFloat {
    let layoutManager = NSLayoutManager()
    return layoutManager.defaultLineHeight(for: font)
}
```

**Formula**: Target line height is 1.5× font size. Subtract natural line height to get spacing to add.

Example: 18px font → target 27px line height → natural 21px → add 6px spacing

This creates **generous vertical rhythm** for readability during long writing sessions.

### Chat Integration

**Prompts**:
```swift
let aiChatPrompt = "You are a writing coach. Help me understand what I wrote below and ask me questions about it:\n\n"
let claudePrompt = "You are a thoughtful writing partner. Read what I wrote and help me explore the ideas further:\n\n"
```

**URL Encoding**:
```swift
let fullText = aiChatPrompt + "\n\n" + trimmedText
if let encodedText = fullText.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
   let url = URL(string: "https://chat.openai.com/?prompt=" + encodedText) {
    NSWorkspace.shared.open(url)
}
```

**Length Handling**:
- URLs >6000 chars fail in some browsers
- If too long, shows "Copy Prompt" button instead
- Copies to clipboard for manual paste

### PDF Export Implementation

```swift
func exportEntryAsPDF(entry: HumanEntry) {
    let savePanel = NSSavePanel()
    savePanel.title = extractTitleFromContent(content, date: entry.date)
    savePanel.allowedContentTypes = [.pdf]

    if savePanel.runModal() == .OK {
        let pdfData = createPDF(from: content)
        try pdfData.write(to: savePanel.url!)
    }
}
```

**Title Extraction**:
- Takes first 4 words of content
- Removes punctuation
- Falls back to "Entry [date]" if content empty

### Theme System

The theme is an `AppTheme` saved under the `colorScheme` key. `AppTheme.applyToApp()`
sets `NSApplication.shared.appearance` (nil for System, aqua for Light and Cream,
dark aqua for Dark), once in `applicationWillFinishLaunching` and again whenever
the saved value changes. Do not add `.preferredColorScheme`: switching it back to
`nil` does not reliably return a macOS window to the system appearance.

ContentView resolves the theme against `@Environment(\.colorScheme)` (only System
depends on it) into a `ResolvedTheme`, and draws the page, bar, sidebar and settings
menu from its `ThemePalette`.

**Colors**:
- Light: white page, text `Color(red: 0.20, green: 0.20, blue: 0.20)` (dark gray, not black, easier on eyes)
- Dark: black page, text `Color(red: 0.9, green: 0.9, blue: 0.9)` (off-white, not pure white)
- Cream: page `#F6F1E5`, text `#3A352D`

## Common Pitfalls

### Collection Mutation Crashes

**Problem**: Modifying `entries` array while SwiftUI is enumerating it.

**Solution**:
```swift
// BAD
entries.insert(newEntry, at: 0)

// GOOD (from async context)
DispatchQueue.main.async {
    self.entries.insert(newEntry, at: 0)
}
```

### AVCaptureSession Crashes

**Problem**: Session internals can crash with `Collection ... was mutated while being enumerated` when session startup/teardown overlaps (for example duplicate setup/start calls or mutating inputs/outputs during active transitions).

**Solution**:
```swift
captureSession?.beginConfiguration()
// Add/remove inputs and outputs here
captureSession?.sessionPreset = .high
captureSession?.addInput(videoInput)
captureSession?.commitConfiguration()
```

Also:
```swift
// Avoid duplicate startup paths for the same presentation
// and avoid repeated startRunning() calls on the same setup cycle.

if session.isRunning {
    session.stopRunning()
}
// Release session/output references without input/output removal churn.
```

### File Path Issues

Always use absolute paths:
```swift
let documentsDirectory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("Calli")
let fileURL = documentsDirectory.appendingPathComponent(filename)
```

## Build Configuration

**Scheme**: Calli
**Configuration**: Debug or Release
**Build Command**:
```bash
xcodebuild -project Calli.xcodeproj -scheme Calli -configuration Debug build
```

**Clean Build**:
```bash
xcodebuild -project Calli.xcodeproj -scheme Calli -configuration Debug clean build
```

Local Debug builds and tests use ad-hoc signing overrides (see `docs/STORAGE.md`),
because this Mac has no Apple Development certificate for team `MAK855QGSV`.

**Release build**: `scripts/build-release.sh` builds a Release `Calli.app` signed
with the Developer ID Application identity and hardened runtime into
`.build-release/`. `--notarize` submits it to Apple, waits, and staples the
ticket; `--install` then copies it to `/Applications/Calli.app`. Notarization uses
the team's App Store Connect API key (key ID `P3VHYCSWKN`, shared with
lagom-studio/off-the-phone) from `~/.appstoreconnect/private_keys/` (or
`$API_PRIVATE_KEYS_DIR`); the script passes only its path and IDs, never its
contents. passkey (formerly credmap) indexes that key: `passkey show asc` lists
keys by ID and `passkey doctor` flags loose permissions. passkey never stores or
moves it.

## Testing Video Feature

1. Build and run app
2. Grant camera/microphone permissions when prompted
3. Click video camera icon in bottom nav
4. Click "Start Recording" (turns red)
5. Record for a few seconds
6. Click "Stop Recording"
7. Recorder overlay closes, new video entry is selected, and video opens immediately playing muted
8. Click video entry to play it

## Video Thumbnail Generation

```swift
func generateVideoThumbnail(from url: URL) -> NSImage? {
    let asset = AVAsset(url: url)
    let imageGenerator = AVAssetImageGenerator(asset: asset)
    imageGenerator.appliesPreferredTrackTransform = true

    let cgImage = try imageGenerator.copyCGImage(at: CMTime(seconds: 0, preferredTimescale: 1), actualTime: nil)
    return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
}
```

Generated at save time and stored in the per-entry video directory; sidebar loads this cached image file.

## Feature Flags / Settings

Stored in `UserDefaults` (keys in `SettingsKey`):
- `colorScheme`: "system", "light", "dark" or "cream" (default "light")
- `selectedFont`: font name, empty until the person picks one
- `fontSize`: one of 16 to 26 (default 18)
- `navStyle`: "icon", "text" or "both" (default "text")
- `settingsTab`: the Settings page tab shown last
- `aiSelectedModel`, `aiModels`: the chosen chat model and the cached model lists

Missing or invalid values fall back to the defaults, and a saved font that is no
longer installed falls back to the default font.

Other settings are session-only (not persisted):
- Timer duration, backspace state

## Future Development Notes

### Adding New Entry Types

1. Add case to `EntryType` enum
2. Update `HumanEntry` with relevant properties
3. Modify `loadExistingEntries()` to detect new file type
4. Update `loadEntry()` to handle new type
5. Add UI in main view for new entry type
6. Update `deleteEntry()` to clean up new file types

### Adding New Navigation Items

Add to bottom nav in ContentView.swift around line 500-950:

```swift
Text("•")
    .foregroundColor(.gray)

Button(action: {
    // Your action
}) {
    Image(systemName: "icon.name") // or Text("Label")
        .foregroundColor(isHovering ? textHoverColor : textColor)
}
.buttonStyle(.plain)
.onHover { hovering in
    isHovering = hovering
    isHoveringBottomNav = hovering
    if hovering {
        NSCursor.pointingHand.push()
    } else {
        NSCursor.pop()
    }
}
```

## Debugging

Enable console output in Xcode to see:
- File loading: "Processing: [filename]"
- Entry creation: "Successfully created video entry"
- Errors: "Error saving video entry: ..."

Check `~/Documents/Calli/` in Finder to verify files are being created.

## Code Organization

- **Lines 1-130**: Imports, models, state variables
- **Lines 130-430**: Computed properties and helpers
- **Lines 430-1200**: Main view body and UI
- **Lines 1200-1400**: Helper functions (save, load, delete, etc.)

## Key SwiftUI Patterns Used

- `@State` for local view state
- `@StateObject` for CameraManager
- `.overlay { if showingVideoRecording { ... } }` for immersive video recording
- `.onChange(of:)` for auto-save
- `.onAppear` for initialization
- `ForEach(entries)` with `Identifiable` for list rendering
- Conditional views: `if currentVideoURL != nil { VideoPlayerView } else { TextEditor }`

## Summary

Calli is a straightforward macOS writing app with video recording capabilities. All data is local, no backend required. The main complexity is in:

1. Proper file management and UUID-based naming
2. Thread-safe array mutations for entries
3. AVFoundation camera setup with proper configuration blocks
4. Conditional rendering between text and video content

When making changes, always:
- Test with actual video recording
- Check for collection mutation crashes
- Verify files are created in correct location
- Ensure privacy permissions are properly configured
