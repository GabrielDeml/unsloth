# Unsloth Studio for iOS

A native SwiftUI client for an Unsloth Studio server you already run. Chat with
the models on that server from an iPhone or iPad, with the same threads you see
in the web app.

The app talks to the regular Studio backend (`unsloth studio`); the server needs
no changes. Chats are stored on the server, so a conversation started on the
phone shows up in the web UI and the other way round.

## What it does

Native:

- Streaming chat with markdown (tables, lists, task lists, quotes), highlighted
  code blocks with copy, and a collapsible reasoning section
- Thread list grouped by date, with search, rename, archive, delete, and an
  archived-chats screen (Settings) to restore them
- Model picker: load and unload the models on the server, choose a GGUF
  variant, watch load progress
- Cloud models: chat through the connections saved on the server (OpenAI,
  Anthropic, OpenRouter, another OpenAI-compatible server, and so on) without
  loading anything locally
- Web search with tool activity shown inline, when the model supports tools.
  When the model wants to open a page it chose itself, the app asks first
- Thinking on/off and reasoning effort, when the model supports them
- Image attachments for vision models
- Stop, regenerate, edit and resend a message, copy and share replies,
  tokens per second
- Automatic chat titles, system prompt, temperature and max tokens
- Light and dark mode, iPhone and iPad

Full Studio (sidebar › Full Studio) opens the complete web app inside the app,
already signed in, for everything that has no native screen yet: training,
image, audio and video pages, the model hub and downloads, projects and
documents, code and terminal tools, MCP servers, compare mode, adding or
editing connections, and server settings. Files the web app downloads are
offered through the share sheet, and it asks for the camera or microphone the
first time a page uses them.

## Requirements

- Xcode 16 or later, iOS 17 or later
- A reachable Unsloth Studio server and its password

## Build and run

Open `UnslothStudio.xcodeproj`, pick a simulator, and run. There are no package
dependencies.

To run on a device, create `Config/Local.xcconfig` (it is gitignored) with your
own signing details:

```
DEVELOPMENT_TEAM = ABCDE12345
UNSLOTH_BUNDLE_ID = com.example.unsloth
// Optional: prefill the server address on first launch.
// Write "//" as "/$()/" so xcconfig does not read it as a comment.
UNSLOTH_DEFAULT_SERVER_URL = https:/$()/studio.example.com
```

Then build for the device from Xcode, or from the command line:

```bash
xcodebuild -project UnslothStudio.xcodeproj -scheme UnslothStudio -configuration Release -destination 'generic/platform=iOS' -allowProvisioningUpdates build
```

## Connecting

Enter the server address on first launch. A bare host (`box`, `box:8000`,
`192.168.1.20:8000`) or a full URL both work; a pasted page URL such as
`http://box:8000/chat` is reduced to the server's origin. Plain HTTP is allowed
so that LAN and Tailscale servers work; use HTTPS for anything that crosses the
internet.

Then sign in with the Studio password. The password is sent to the server and
never stored; the app keeps only the session tokens, in the Keychain.

### Cloudflare Access

If the server sits behind Cloudflare Access, the app notices the Access
redirect and opens the Access sign-in page (for example the one-time email
code). The resulting session is kept in the Keychain and reused until it
expires, when the sign-in page opens again.

For a setup with no interactive step, create an Access service token, add a
Service Auth policy for it, and enter its client ID and secret under
"Cloudflare Access service token" on the connect screen.

### Cloud models

The model picker lists every enabled connection on the server with its
enabled models. Connections are added in the web app (Settings › Connections).
The phone never holds a provider key: the server uses the one saved with the
connection. A connection whose key is kept only in a browser, not on the
server, is listed with a note and will not answer from the phone.

## Limits

- A reply is generated while the app is open. If iOS suspends the app in the
  background mid-reply, the part received so far is kept.
- Chats made in the web app with compare mode, projects, or code tools open
  read-write, but new chats from the phone are plain ones.
- Sampling settings and the system prompt are per device, not per chat.

## Layout

```
Config/                 Build settings, Info.plist, optional Local.xcconfig
UnslothStudio/App/      App entry point and the connect / sign-in state
UnslothStudio/Networking/  API client, SSE parsing, Cloudflare Access
UnslothStudio/Models/   Threads, messages, model and status types
UnslothStudio/Stores/   Chat state: threads, streaming, model loading
UnslothStudio/Views/    Screens and the markdown renderer
UnslothStudio/Support/  Keychain, theme, markdown parser, highlighter
```
