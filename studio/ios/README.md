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
- Math in replies ($…$, \(…\), $$…$$, \[…\]) is drawn natively: Greek letters
  and operators as symbols, real superscripts and subscripts, fractions and
  roots on one line. Prices like $5 stay text
- Display math ($$…$$, \[…\]) is typeset natively, with no web view:
  stacked fractions, roots, limits above and below sums and products,
  integrals, brackets that grow, matrices, cases and aligned equations. A
  wide formula scrolls sideways; VoiceOver, Copy and Select text give the
  TeX source
- Inline math ($…$) that needs two dimensions (fractions, binomials, roots,
  sums and integrals with limits, matrices, growing brackets) is typeset in
  the line, in the text's colour and size, and wraps like a word. Other
  inline math stays styled, selectable text
- Pictures in replies: the web search pictures the model places in its
  answer (in text, lists, headings or tables) and the ones it looks up by
  name after answering, drawn where the answer first names them, as in the
  web app; also images from the chat's sandbox and embedded images. Tap one
  to view it full screen
- With "Search images" on in the web app's chat settings, a finished reply
  from a model on the server that used web search gets a picture for each
  thing it lists by name without one (up to five), looked up as the web app
  does and saved with the reply, so both apps show them
- Preview for HTML code blocks in a finished reply: the page runs in a
  sandboxed view with no network access and no access to the app's sign-in;
  a link opens in Safari only after you confirm the site
- SVG code blocks in a finished reply show their picture under the block,
  as in the web app, and get the same Preview (tapping the picture opens
  it). The picture is drawn off screen as an image, with no network access
  and no access to the app's sign-in, so scripts in it never run
- Replies and messages that start in Arabic, Hebrew, Persian or another
  right-to-left script read from the right, block by block, as in the web
  app; code, math and table columns stay left to right
- HTML in replies: <br> breaks the line (also in table cells), and <b>, <i>,
  <u>, <sup>, <sub>, <kbd> and <mark> style their text. Footnotes become
  small numbers with their notes listed at the end of the reply
- A footnote number in a reply can be tapped: a sheet shows that note with
  its formatting and working links
- While the app is open and signed in, the model status is read again every
  few seconds (not while a load started from the phone is running), so a
  model loaded, unloaded or swapped on another device shows without
  reopening the app
- Replies run on the server, as in the web app: a reply keeps going when you
  lock the phone, switch apps or open another chat, and is picked up again
  when you come back. Stop also stops a reply started on another device. The
  chat list marks chats that are replying. This also holds on a server a
  little older than the app: request options it does not know yet are left
  out instead of giving up the server-run reply
- Thread list grouped by date with a Pinned section (pins are stored on the
  server, so they match the web app), rename, archive, delete, fork,
  regenerate title, and an archived-chats screen (Settings) to restore them
- Sections made in the web app show in the chat list between Pinned and the
  date groups and fold away when their title is tapped. A chat's menu
  (Move to) moves it into a section or a project, or takes it out, and
  "New section…" there makes a section and moves the chat into it. A long
  press on a section's title renames it, moves it up or down, or removes it
  (its chats go back to the chat list). Empty sections show too, and
  filing a pinned chat in a section unpins it, as in the web app. Edits
  from the phone and the web app merge on the server
- Projects show in the chat list between the sections and the date groups:
  the five most recently used, then "Show more", each with its newest chats.
  The pencil beside a project starts a chat in it, so the project's
  instructions and documents apply from the first message. The + on the
  Projects header makes a project; a long press on a project renames it or
  deletes it with all of its chats, as in the web app, optionally with its
  workspace folder
- Project details, also on a project's long press: its instructions, edited
  and saved as in the web app's Edit project dialog, and its Sources, the
  files every chat in the project searches. Add sources opens the document
  picker (several files at once, the server's document types plus common
  image and video types, up to 200 MB each) and swiping a file removes it.
  A file shows a spinner while it is indexed, and one that fails to upload
  or index says why. A source folder linked in the web app is one row
- Temporary chat: long-press the New chat button in the top bar, or the
  drawer's New chat row, and pick Temporary chat. It is an ordinary chat
  that the phone deletes as soon as you leave it (open another chat, start
  a new one, sign out or change server). A banner above the composer says
  so, the chat is never listed on this phone, memory is off for it and it
  gets no title. If the app is killed first, or the delete does not reach
  the server, it is deleted the next time the app opens or comes back to
  the front. Only chats this device created as temporary are deleted. Its
  menu has Save chat to history, which keeps it as an ordinary chat, and
  Copy as Markdown
- A chat whose reply finished while another chat was open is marked with a
  dot until you open it; its menu also offers Mark as unread / Mark as
  read. Marks are kept on this device and cleared on sign-out
- Sleeping chats, as in the web app: a chat's menu has Sleep (in 1 hour, in
  3 hours, this evening, tomorrow, next week, a custom day and time, and
  "When this chat finishes" while it is replying). The chat leaves the list
  and waits in a folded "Sleeping" group at the bottom with the time it
  wakes; swipe or long-press it to wake it now. When its time passes, or
  its reply ends, it comes back to the top of the list marked unread
- Skill @mentions show a skill card (Loading a skill, Loaded a skill, or Skill
  not loaded); when approvals are set to Ask, the card first asks to allow or
  deny loading the skill
- Pictures from provider image models (Gemini image models, OpenAI hosted
  image generation) and Gemini code-execution plots show on the tool card and
  stay when the chat is reopened on the phone or the web
- Computer-use approvals say why the server is asking (its risks, and apps not
  yet used in the chat) and each computer call is answered on its own. When
  the only reason is one new app, the card also offers "Always allow
  <app>", which adds it to the account's allowed apps, the list the web app
  uses
- Spoken replies from audio models, saved in Full Studio, play on the phone
  with a play/pause control and elapsed time
- Regenerate any earlier reply from its "…" menu; the old reply and the turns
  after it stay as another version
- Edit a finished reply from its "…" menu, as the web app's "Edit response"
  does: the editor shows thinking in <THINK> tags and each tool card, picture
  or source as a <TOOL n: name> marker, so they stay where they were. The
  corrected reply is saved to the server and is what the next turn sends
- Select text: a reply's "…" menu and a message's long-press menu open the
  text in a view where any part of it can be selected and copied
- Tap a sent photo or an image in a reply to open it full screen, with zoom
  and share
- Thinking from each tool round shows where it happened, between the tool
  cards, with its own duration, while the reply streams and afterwards, in
  replies written on the phone and in Full Studio alike
- Jump to a message: in a long chat, the "…" menu lists your messages (first
  line each) and scrolls the chat to the one you pick, loading earlier
  messages if needed
- Rewind files to here: long-press one of your messages to put back the files
  the chat's code tools changed from that turn on, after a preview of what
  will be restored, removed or skipped
- Undo after "Rewind files to here": for 20 seconds the "Restored N files"
  notice offers Undo, which puts the files back as they were before the
  rewind. It applies only to the chat it came from and is unavailable while a
  reply is running there
- Edit a sent message's attachments as well as its text: its images and
  documents appear in the composer, where each can be removed and new ones
  added from the + menu, with the same checks as a new message. Cancelling
  brings back the draft and any attachments you had already picked
- Links in a reply to files the tools wrote open in Quick Look, downloaded
  with your session
- Messages with only a photo or a file have the same long-press menu (Edit,
  Fork, Rewind, Delete)
- Model list: a load in progress can be stopped with Cancel loading (only that
  load; a model already loaded stays). Under the bar, one line shows the phase
  and, when the server reports them, bytes done of total, speed and time left
- Favorite models, kept per account on the server as in the web app: swipe a
  row right or long-press it to star it. Starred models come first, in a
  Favorites section
- When a chat's cloud model is no longer offered or not enabled on its
  connection, a note above the chat says so, with Choose to pick another
- Compare chats made in the web app are marked in the chat list and in search,
  and an open one has a switch between its two sides, to read either. Sending
  goes to the side on screen
- Canvas (render_html) replies show as a card that opens the same sandboxed
  preview as HTML blocks in a reply
- Computer-use calls are described in words (Click, Type, Press, Look at the
  screen, Open an app) with the model's reason. The raw call stays behind Show
  all, and is shown outright whenever the words do not cover everything
- The memory tool card links to Settings > Memory, a read page's URL in its
  card is a tappable link, and a web search picture opened full screen offers
  Open source page
- Code blocks: a menu next to Copy has Wrap lines and Share as file
  (snippet.py and so on). A finished block over 30 lines shows its first 20
  with Show all N lines; Copy and Share always take the whole block
- Thinking is rendered as Markdown, and a finished thinking block can be
  copied
- An interrupted reply that cannot be continued says to use Regenerate, in the
  web app's words
- A draft a few lines long gets an expand button that opens it in a full-
  height editor
- Tap a photo waiting in the composer to see it full screen, or a document to
  see the text that will be sent
- The chat that was open comes back after iOS ends the app or after signing in
  again, per server and account
- Home-screen quick actions (long press on the app icon): New chat and
  Temporary chat
- The sign-in screen shows the web app's hints for a server with several
  accounts, and its warning when a server reachable on the network still has
  its default password and will shut itself down
- Deep research: View activity, on the running card and on the header over a
  finished reply, lists what the run searched and read in order, with tappable
  pages, then its document and MCP sources. A finished reply is headed "Deep
  research completed · N sources" (or failed or stopped), as in the web app
- Transcript marks from the web app: a caption where the answering model
  changed, and a "Forked from <chat>" divider in a fork that opens the source
  chat
- Continue response in a finished last reply's More menu; a question's long-
  press menu starts with when it was sent; a local reply shows its live speed
  while it streams
- Response details also show, when recorded: requested model, first token
  time, prompt speed, cache hits and writes, stop reason and the tools called
- Settings > Read aloud, kept on the device: a voice per language from the
  device's voices (choosing one plays a sample), a speed, and Read replies
  automatically (off by default; only the chat on screen with the app in
  front)
- Reply audio clips have a seek bar and a Share button
- Chat list and search mark forked chats and chats written by a scheduled
  task, as the web app does
- An archived chat opens read-only from Settings > Archived chats, with
  Restore in a banner
- Move to > New project… creates the project and moves the chat in one step.
  New section… is in the long-press menu of the drawer's New chat row, and a
  section's menu starts with New chat, filed there once its first message is
  sent
- The open chat's menu is headed by the chat's title and project, and has Mark
  as unread
- Find in chat, in the chat's menu: a bar searches the open chat's messages
  and replies, ignoring case and accents, with a count, previous and next.
  Each step scrolls to the message and marks it
- Settings > Preset picks one of the account's saved inference presets,
  applied as the web app applies it
- Cloud models get the sampling values the web app sends for their provider,
  and This chat hides the ones a provider does not take. Fast mode is a switch
  for the Anthropic models that have it
- Context usage shows for cloud chats when the server's catalog knows the
  model's context window, with the percentage at any level
- Tools menu: MCP servers lists the web app's presets and the account's
  servers with a switch each, Skills has the offer-skills switch and a switch
  per skill, and Images from web search sits under Web search
- All pictures of a reply open in one viewer: swipe between them, each with
  zoom, Share and Save
- Videos the tools write (.mp4, .m4v, .mov) play inside their card once Play
  video is tapped
- HTML previews have Copy HTML and Share as file, and an .html file the code
  tools write gets a Preview button that opens it in the same sandboxed
  preview
- Model list: a downloaded model's line also shows its parameter count from
  the name ("30B") and Audio, Reasoning or Tool use when the server or the
  name says so, as the web app's model details do
- Long-press a cloud model > Info: model ID, connection, endpoint, what it
  accepts and generates, context window, max output and reasoning levels, from
  the server's provider catalogs
- The model list's "Also in memory" section lists the image, video, dictation
  and embedding models the server holds, each with Unload. Unload first checks
  the server still holds that model and leaves one that took its place alone
- Two or more tool calls in a row fold under one "N tool calls" row, as on the
  web. A run that drew something (Python, a canvas, pictures, files) is never
  folded, and a group opens while a call in it runs, waits for approval or has
  failed
- Code tool cards show the code a Python, terminal or provider code-execution
  call ran as a highlighted block with Copy, Wrap lines and Share as file, and
  finished output has a Copy for the whole output
- Image-only web searches read "Finding images for…" / "Found images for…"
  with a strip of thumbnails; search and page-read cards list their results as
  tappable source chips
- Files for this chat (Tools menu, when Retrieval is set to this chat's
  documents): the chat's documents with their indexing state, add from Files,
  swipe to remove
- Files in this chat (chat menu): the files the chat's tools wrote, grouped
  under the message that asked for them, with search, Quick Look, Share and
  Show in chat. Upload to chat folder there puts a file where the tools work
  without adding it to the conversation
- In a project chat, a finished reply's More menu has Save to project sources,
  which stores the reply as a Markdown source like the web app's
- Links: unsloth://chat?thread=<id> opens that chat, ?project=<id> starts a
  chat in that project and ?q=<text> starts a new chat with the text in the
  composer, never sent. They mirror the web app's /chat links and suit
  Shortcuts; an id this account does not have is ignored
- Open in Unsloth: text, PDF, image, audio and office files can be opened in
  the app from the share sheet or Files (never as the default handler). The
  file is attached to the composer with the usual checks and never sent
  automatically
- The empty chat greets by time of day, with the account's name when the web
  profile has one, or with the custom greeting text set in the web app's
  profile; greeting images and icons stay in the web app
- Select in the chat list has Mark, to mark every chosen chat read or unread
- Settings > Archived chats has a search field and Restore all (asks first,
  with the count)
- A chat a scheduled task wrote to gets an unread dot when the chat list
  refreshes, from the web app's finished-runs record
- Drawer search also finds projects by name; tapping one starts a chat in it
- The model list's tokens-used line opens a Context sheet: how full the window
  is and, for a server model, what fills it (system, tools, messages, free,
  reserved for the reply), counted by the server as the web app's breakdown is
- Settings > This model (server models): Save for this model and Forget saved
  sampling, stored where the web app's sampling footer stores them.
  Recommended sampling for Qwen models follows thinking on or off
- Settings > Memory lists the memories saved from the open chat and how many
  the context limit leaves out
- Above 85% of the model's context, the Context sheet says the chat is close
  to the limit and offers Compact now (where the chat menu offers it, and not
  for archived chats). Afterwards it says the chat compacts with the next
  message
- Select in the chat list also has Move (when the server keeps sections): it
  files every chosen chat in a section in one step, makes a new section for
  them, or takes them out. Pinned chats it files lose their pin, as in the web
  app
- A sent document's sheet has Share original (Share text when the server kept
  only the extracted text) and Chat about this, which starts a new chat with
  the file attached. Nothing is downloaded until you tap one
- Load options warns, as the web app's Load Model panel does, when the chosen
  context needs more than the server's dedicated GPU memory; with Auto it
  warns only when even the shortest context does not fit, and says whether
  layers move to the CPU. No warning on Apple silicon, shared-memory GPUs or
  CPU-only servers
- A prompt that a scheduled task sent is marked "Sent by scheduled task" above
  the question
- Character-chat replies show the speaking character's name, and a leading
  "Name:" is hidden as in the web app. Copy and Share give the text as the
  model wrote it
- With the web app's "Response model" chat preference on (off by default), a
  finished reply's footer names the model that answered
- Studio's own image and video tools show as "Made an image" and "Made a
  video" cards with the prompt
- Settings > Custom instructions edits the account's AGENTS.md, the notes
  every chat reads, with a "Use in chats" switch, a size count against the
  server's limit and the file's path on the server. Nothing is sent until
  Save, and a newer copy saved in the web app or on another device is shown
  before it is replaced
- The Tools menu has a "Computer use" switch when the server reports computer
  use available and switched on. It starts off, is kept on this device, and
  goes off again on sign-out or a change of server; computer actions are still
  approved one by one on their cards. Where Studio has it switched off, a row
  opens Full Studio instead
- Tools menu > MCP servers offers the "Unsloth Decisions" preset while the
  server has Decisions switched on
- Video, for a model that reads video: Attach > Choose video picks one from
  the photo library, and Choose files also takes video files. One video per
  message, up to 100 MB. It is stored as the web app stores it, and a sent
  video shows as a named chip with its size
- Edit an image made by OpenAI's hosted image generation by describing the
  change: "Edit image" under the picture, or Edit in the full-screen viewer,
  puts an "Editing image" row above the message field, and the next message is
  sent with a reference to that picture, as the web app sends it
- Lock Screen widget "Chat with a model" (round, rectangular and inline, on
  iPhone and iPad): when you add it you pick a model from the ones the model
  list offers, on your server or from a connection. Tapping it opens a new
  chat with that model, loading it on the server if it is not loaded, as
  tapping it in the model list does. Before a model is chosen it opens a plain
  new chat
- unsloth://chat?model=<id> opens a new chat with a model (the id a chat
  stores for its model, percent-encoded), and a plain unsloth://chat opens a
  new chat
- "Chat settings" is one tap from the chat: in the Chat actions menu of a
  saved chat, and under the model in use in the model list, which also works
  in a new chat. Settings in the chat list and Cmd-, still open the same sheet
- Settings starts with what applies to the chat on screen: This chat, This
  model, Preset, Fast mode and Response length. In a new chat, this device's
  System prompt, Temperature and Advanced sampling come first, with footers
  saying they are for new chats and chats that don't set their own
- Fixed seed shows only when the model in use reads a seed (a loaded GGUF, MLX
  or vLLM-engine model), as in the web app
- Thinking is one control: a lightbulb chip in the composer shows Off or the
  current level, named as the web app names it ("Extra High"). Its menu lists
  Off, when the model can turn thinking off, then the model's levels, and
  "Chat settings"; picking a level turns thinking on at that level. Models
  with only on and off keep the Think chip. Settings > This chat has the same
  picker
- Thinking controls for cloud models from every connection, worked out with
  the web app's rules: Anthropic, OpenAI and Codex, Gemini and Vertex,
  Mistral, Kimi, MiniMax and OpenRouter models by name, the server's model
  catalog for other providers, and a Custom connection by its reasoning
  setting. The request carries the field that provider reads
- Local gpt-oss-style models whose server names no levels get Low, Medium and
  High, as in the web app
- Settings has a collapsed Tools group with the web app's tool-loop settings:
  Auto-healing tool calls, Nudge tool calls, Deduplicate tool calls, Max tool
  calls per message (Off, 1 to 50, Max) and Max tool call duration (1 to 30
  minutes, Max). They are saved with the account as the web app saves them, so
  both show and send the same values. With a cloud model the group shows only
  when its provider takes Unsloth's tools, and Auto-healing and Nudge are
  hidden
- Retrieval settings, from the Tools menu under the Retrieval picker: search
  mode (Hybrid, Semantic only, BM25 only), passages per search (1 to 20),
  auto-retrieve (Auto, On, Off) and its threshold, with the web app's labels
  and ranges. It shows when the chat has a retrieval source or its project has
  documents. Changes are saved with the open chat, or with the account when no
  chat is open, as the web app saves them
- Small Qwen3.5 and Qwen3.6 models (9B or smaller, by the size in the name)
  start with thinking off, as in the web app; a choice made on this phone
  still wins
- A model that always thinks and has no levels shows a "Thinking" chip that
  cannot be changed, and Settings > This chat says "Always on"
- Kimi models other than kimi-k3: web search and thinking turn each other off,
  as in the web app, and a notice says why
- Preserve thinking: a switch in Settings > This chat under the thinking row,
  saved to the account as the web app saves it. It shows for a loaded model
  whose template supports it and for llama.cpp, vLLM and Unsloth Studio
  connections
- Load options has a Reasoning budget field (blank for unlimited, 0 turns
  reasoning off), sent only when changed
- Settings for a new chat has a Thinking section with the composer chip's
  choice (the levels, "Think before answering", or "Always on"), plus Preserve
  thinking where the model can keep it. It writes the same device setting as
  the chip, so the two agree
- The composer's thinking menu has a Preserve thinking switch under the
  levels, shown where Settings shows it, in a new chat too
- Swiping down in Settings puts the keyboard away, so the seed number pad can
  be closed without closing Settings
- On-device model: on iOS 26 and later, on an iPhone or iPad that can run
  Apple Intelligence, the model list has an "On this iPhone" section ("On this
  iPad" on iPad) with Apple Intelligence, the model built into the system. Its
  replies are written on the device, with no request to the server for them
- A chat with Apple Intelligence is still saved on the server (the questions,
  replies, title and the chat's model), so the web app and other devices see
  it. Opening such a chat selects Apple Intelligence again when it can answer
- With Apple Intelligence these are written on the device: Send, Stop,
  Regenerate, edit and resend, versions, Continue, queued follow-ups, Improve
  writing, the automatic title and Regenerate title. When it cannot answer,
  the model loaded on the server writes the title
- The chat's system prompt, project instructions, AGENTS.md and the account
  prompt apply to Apple Intelligence. Attached documents go in as text. Of the
  sampling settings, Temperature (0 to 1), Top P and Max tokens apply
- Tools, web search, Deep Research, memory, photos, audio, video and thinking
  are not offered with Apple Intelligence
- While Apple Intelligence is turned off in Settings or still downloading, its
  row says so and cannot be chosen, and sending with it selected shows why and
  keeps the draft. On older systems and on devices that cannot run it, it is
  not listed
- A long chat with Apple Intelligence leaves its oldest turns out, with the
  "Context compacted" divider, when Auto-compact is on (the default). With
  Auto-compact off the reply stops with a message instead. Compact now is not
  offered, and one asked for with another model waits until that model is
  chosen again
- Token counts, the context meter and speed show for Apple Intelligence from
  iOS 26.4; speed only for a reply long enough to time. Its replies are
  labelled "On iPhone" or "On iPad" in Response details
- Downloaded models: in a build made with llama.cpp (see Build and run),
  the "On this iPhone" section also lists three Unsloth GGUF models,
  Qwen3.5 0.8B, 2B and 4B (Q4_K_M), on any iPhone or iPad with iOS 17 or
  later. They run on the device with llama.cpp, using the GPU on a real
  device and the CPU in the simulator
- Tapping a model that is not downloaded asks first, with its size, then
  downloads it. The row shows the progress and a button to cancel. The
  file's size and SHA-256 are checked before it can be chosen, and it is
  kept out of backups. Only one model downloads at a time
- A downloaded model is deleted from its row's swipe action or context
  menu, after a confirmation. A chat that still has it selected says so
  when you send, and keeps the draft
- A model that needs more memory than the device has is shown muted and
  cannot be downloaded or chosen
- With a downloaded model, chats work as with Apple Intelligence: written
  on the device, saved on the server, and the same features on and off.
  Unlike Apple Intelligence it can think: the Think chip starts off, as in
  the web app for small Qwen models, and the thinking shows in its own
  block. Every sampling setting and a fixed seed apply, and Settings shows
  Qwen's recommended values where none is set. Temperature goes up to 2
- Continue with a downloaded model picks up at the exact point the reply
  stopped, with no instruction to continue
- "Loading the model…" shows while a model is read into memory, then
  "Reading the conversation…" with a percentage for a long chat, and the
  live speed while it writes. The pill and title read the model's name
- Model files come from huggingface.co and the download servers it hands
  the request to. Those servers see the device's IP address and which file
  is asked for. No account, token or cookie is sent
- Deleting a chat offers the web app's "Delete files and sandbox folder"
  switch, which starts from the account's "always delete chat files"
  setting
- Search that looks inside chats: titles match at once, messages of the
  newest 200 chats follow with a one-line snippet
- Share a chat as Markdown (row menu, or the "…" menu of the open chat)
- The open chat's "…" menu also has Pin, Rename, Move to, Sleep, Archive and
  Delete, the same as its row in the drawer
- Select several chats: "Select" in the drawer puts a circle on every row; a
  bar then archives or deletes all the chosen chats at once, asking once.
  Select all takes every chat in the list (or every search hit), including
  those in folded sections, date groups and projects.
  Settings > Archived chats has the same Select, to restore or delete
  several archived chats together
- Unsent text stays with its chat and survives a relaunch
- Changes made on other devices (new chats, renames, new messages in the open
  chat) show up within a few seconds while the app is open
- Model picker: load and unload the models on the server, choose a GGUF
  variant, watch load progress. Opening a chat picks the model it last used
  when that needs no loading, and offers a one-tap Load otherwise. The slider
  button on a GGUF model loads it with a chosen context length and KV cache
  type, showing the server's memory estimate
- Models fine-tuned or exported in Studio (its outputs and exports folders)
  are listed in the picker in their own "Fine-tuned in Studio" section, with
  LoRA adapters marked "LoRA". They load, unload and show as loaded like the
  other models on the server
- When Full Studio keeps several models loaded at once, the model list
  shows each loaded model as its own row. Tap one to choose which model
  answers, or unload any of them on its own. Each chat remembers the loaded
  model it last used and switches back to it with no reload. The model name
  at the top and the context ring follow the chosen model
- "Keep multiple models loaded" is a switch at the top of the model list,
  the same server-wide setting as in Full Studio (only the server's owner
  can change it). While it is on, a model loaded from the phone is added
  beside the loaded ones instead of replacing the active one. Hidden on a
  server that does not report the setting
- Cloud models: chat through the connections saved on the server (OpenAI,
  Anthropic, OpenRouter, another OpenAI-compatible server, and so on) without
  loading anything locally
- Tools menu in the composer, when the model supports tools: web search,
  code (Python, terminal and file edits in the chat's sandbox on the server)
  and the account's MCP servers. Each call shows as a card with its
  arguments, live output, result, images and sources. Earlier calls and
  their results go back to the model with the history, so follow-up
  questions can use them. Files the code tools create (CSV, PDF, documents
  and so on) are listed under the card and open in Quick Look, to share or
  save
- Images in the Tools menu: shown when the selected cloud model makes
  pictures itself (OpenAI on the Responses API, Gemini image models on
  Google's own API), or when the chat model uses Studio's tools and an image
  or video model is ready in Studio. Off by default; when on, the model can
  answer with a picture, shown on a "Made an image" card
- MCP App interactive views (ui:// results): the tool card's "Open
  interactive view" button shows the view in a sheet. It runs in a sandboxed
  web view that shares no cookies, storage or sign-in with the app, cannot
  navigate away, and reaches only the network hosts the view declares (none
  when it declares none). The view gets its tool's input and result, can
  read its own server's ui:// resources, and can ask to run its own server's
  tools; where the chat's approval mode asks, a card in the sheet shows the
  tool's name and the arguments it would send, with Allow, Always allow
  (for the rest of the chat, shared with the model's own calls of that tool)
  and Deny. Several calls wait in line, and closing the sheet declines them.
  The view gets no camera or microphone. A link it opens goes to the browser
  after you agree. "Open in Full Studio" in the sheet opens the chat there
  instead
- Deep research in the Tools menu (with a model that runs Studio's tools):
  when the model hands your question to Deep Research, the reply becomes a
  research card. Review the plan, edit it (its title and each step's title
  and search query; add, remove or reorder steps; an edit not yet approved
  is kept on the device across launches) and start or cancel it,
  watch what it
  searches and reads, stop it at any time, and retry a stopped or failed
  run. The run continues on the server with the app closed and is picked up
  again when you reopen the chat. The finished report and its sources are
  the reply, exactly as in the web app. Turning Deep research on turns
  web search, code, images, fetch pages and MCP off, and turning web
  search, code, images or MCP on turns Deep research off, as in the web app
- Attached documents reach the code sandbox: the original file of a PDF or
  Office document (and of any document while Code runs python in Studio)
  is stored on the server, the same record the web app keeps, so with Code
  on python can open the real spreadsheet, CSV or PDF, not just its text.
  The file uploads in the background and never holds up sending
- Cloud connections use the provider's own tools: on Anthropic, OpenAI and
  Gemini models that run code themselves, the Code toggle runs code in the
  provider's sandbox, never on the computer Studio runs on. Anthropic
  connections also have a "Fetch pages" toggle so the model can read web
  pages you give it
- Document search cards show what the search found, as in the web app:
  "5 passages from 2 documents", each document with the pages it was cited
  at, and the passages behind "Show passages". Tapping a document
  name, or "Open at p.N" on a passage, downloads the original file and
  opens it in Quick Look, with the cited page in its title
- A Python or terminal call that runs long and moves to the background on
  the server shows whether it is still running, for how long, and its
  latest output, with a Stop button that asks first. The card checks every
  few seconds, only while it is on screen and the app is open
- The Deep Research approval shows the question as plain text
- Table actions in replies: a small "…" button under every table, and a
  long press on any cell, offer Copy as Markdown, Copy as CSV, Share as CSV
  and View full screen (scrolls both ways, selectable text). Long-pressing
  a cell also offers Copy cell. The text matches the web app's table copy
- Compact a long chat on demand: "Compact now" in the open chat's "…" menu
  marks the chat, and your next message asks the server to compact it, as
  "Compact conversation" does in the web app. A local model starts a fresh
  context with the older turns archived; a cloud connection summarizes
  them. A dashed "Compacts on the next message" line with Cancel shows
  until you send
- Retrieval in the Tools menu: search the chat's documents or one of the
  server's knowledge bases. A chat keeps the choice, shared with the web app
- Skills installed on the server are offered to the model when Code is on, or
  when a message mentions one with @. Typing @ lists the skills that match, with a short description; tapping
  one completes the mention (at the cursor on iOS 18 and later)
- Tool approvals: "Approve for me" asks only about risky calls and pages the
  model chose itself; "Ask for approval" asks about every call. A call is
  allowed or denied by tapping its card, and "Always allow" lasts for that
  tool in that chat until the app quits. The card says which files a
  sandboxed call could read or change. A chat waiting for an answer shows a
  hand in the chat list, and with notifications on, a call that starts
  waiting just after you leave the app sends a notification
- Attach menu: photos from the library, the camera, Files or the clipboard for
  vision models; documents for any model (PDF, Word, Excel, PowerPoint,
  OpenDocument, RTF, HTML, text and source files). Documents are saved in the
  format the web app uses, so they open in either app. Images and files
  dragged from another app onto the composer are attached the same way
- Audio clips, for a loaded model that takes audio: Attach > Record audio
  (record, check with Play, then Attach), or choose an audio file. A clip
  is a 16 kHz mono WAV, sent and stored as the web app's, so the chat opens
  and re-sends the same there. A sent clip shows as an Audio chip that
  plays when tapped
- A YouTube link in a message offers to attach the video's transcript, also
  when it is typed while editing a sent message
- Saved prompts from Studio can be added to a message. The message being
  written can be saved as a new prompt, and a prompt can be edited, deleted
  or read in full before it is inserted
- The Tools menu's switches (web search, code, images, fetch pages, MCP,
  deep research) are saved with the open chat and shared with the web app; a
  chat that has none of its own uses this device's switches, which new chats
  start with
- Tool approvals follow the open chat's own mode when it has one, as the web
  app does, and the Approvals row shows the mode that is sent. Picking a mode
  with a chat open saves it with that chat, so the web app shows it too. A
  chat without its own mode follows the mode picked on this device, else the
  one saved with the account ("Ask for approval", or "Approve for me" when
  the web app approves or runs automatically); until the account has been
  read, every call asks
- A reply on the live stream (tools, photos) is saved every 8 seconds while
  it is written and when you leave the app, as in the web app; one cut off
  by quitting the app reopens
  as interrupted, with Continue, on the phone and in the web app
- A failed reply shows its error inside the reply; the banner repeats it only
  when that reply is not on screen
- Replies use the sampling values the web app remembers for the model in use
  ("Remember settings per model"), and the account's tool-call limit, tool
  timeout and tool-call recovery settings
- A question or reply whose save to chat history failed stays on screen
  through reloads and is saved again by itself: when the chat is read again,
  on return to the app, every few seconds while the app is open, and on Try
  again or the next send
- When a reply fails because no model is loaded on the server (for example
  it was unloaded from another device), the app says so in plain words, reads
  the model status again and offers to load the chat's last model
- Memory: when learned memory is on for the account, the open chat's "…"
  menu has a Memory switch that keeps this chat in or out of memory, and
  memory saves and forgets in a reply show as a short card in the web app's
  words instead of raw JSON
- Settings > Memory, on a server with learned memory: the account's "Use
  memory" switch and the memories in the web app's order. "Add memory" and
  tapping a memory open a small sheet to write or edit one; swipe a memory
  and tap Delete to forget it, or use "Delete all memories", which asks
  first. When the account has projects, a "Memories for" picker (Personal,
  then each project) shows and edits that project's memories. A change the
  server refuses (memory changed meanwhile, or memory is full) keeps what
  you typed, shows why and reads the list again. Turning the switch on or
  off updates the open chat's Memory switch right away, and a change made
  in Full Studio shows when the app comes back to the foreground
- Opening the app when the saved server can't be reached (offline, server
  asleep or down) shows "Can't reach" with Try again and Use a different
  server, keeps the saved server and sign-in, and tries again by itself when
  the app returns to the foreground or the network comes back
- Improve writing: the + menu can have the selected model fix, rephrase or
  shorten the draft (or a sent message being edited), with the web app's
  built-in Improve, Rephrase and Shorten, or "Describe your change" for an
  instruction typed once. It is one request outside the chat,
  so nothing is saved and no tools run; it can be cancelled, and the notice
  offers Undo
- Stop, regenerate, edit and resend a message, copy and share replies
- While a reply is being written, the button next to Stop (or Return on a
  hardware keyboard) queues the next message, with its photos and
  documents once they have finished reading. It goes out when the reply
  ends, and comes back into the field if the reply fails, is stopped or has
  a tool call denied. Tap the queued message to edit it again, or Steer to
  stop the reply and send it next. With Steer chosen as the follow-up
  behavior in the web app, the button and Return steer straight away
- A note in the composer when the server has paused tool calls (Global
  HTTPS without "Allow tool calls") while web search or code is on
- Read a reply aloud from its "…" menu, in the reply's language; code, math
  and tool output are skipped. Tap the speaker to stop. Reading, and audio in
  replies, keep playing with the phone locked or the app in the
  background, and stop for a call or another app's audio. Both
  show on the lock screen and in Control Center with play, pause and stop
- Fork from here: start a new chat that ends at any earlier question or reply
- Every version of an edited question or a regenerated reply is kept, with a
  "2/3" picker to move between them, as in the web app
- Continue a reply that stopped early, answer a question again when its
  reply never arrived; delete a single message
- Reply details: the model that answered, when, tokens and speed
- Each chat keeps its own system prompt (with the web app's date and custom
  variables), temperature and thinking setting, shared with the web app.
  Settings also holds this device's defaults, the response length and the
  advanced sampling values (top-p, top-k, min-p, penalties, seed)
- Account settings shared with the web app, in Settings: the "Global system
  prompt" (edit and Save; it applies from the next message in every chat),
  Permissions (the approval mode new chats start with: Ask for approval or
  Approve for me) and Deep research (time per model request, and the
  "Allow only" and "Always block" website lists)
- Settings > This chat has "Sampling for this chat": the open chat's own
  Top P, Top K, Min P, Repetition penalty and Presence penalty, and a fixed
  seed. "Use default" on a value hands it back to this device's or the
  model's value. They are saved with the chat and shared with the web app
- Every reply also carries what the web app sends ahead of the chat's own
  prompt: Studio's AGENTS.md, a project's instructions for project chats, and
  the account's global system prompt
- Long chats drop their oldest turns instead of failing when the model's
  context fills up, with a marker where that happened; a ring on the model
  button shows a nearly full context. The account's "Auto-compact" setting
  turns this off
- Loading or unloading a model while a chat is still writing a reply asks
  before stopping it
- While waiting for the first words, the reply says what the server is doing
  (waiting for a slot, reading the conversation, compacting)
- Chat titles follow the server's "Auto-title new chats" setting
- Optional notification when a reply finishes shortly after you leave the
  app, or when a reply had to be paused because the app was in the background
- Chats made with the web app's characters are marked in the list and open
  read-only, with a button that opens the chat in Full Studio
- Light and dark mode, following the system or set in Settings
- iPad: the chat list is a docked sidebar at full width and a drawer in Slide
  Over and narrow split view. Works in landscape on a phone
- Hardware keyboard: Return sends and Shift-Return starts a new line,
  following the account's "send with" setting. Hold Command to see the
  shortcuts (new chat, settings, sidebar, stop, search, choose model)
- Follows the system text size, VoiceOver and Reduce Motion
- Change the account password (Settings › Server)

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

What it has been run on: iPhone simulators with iOS 18, in light and dark
mode. The iPad layout (docked sidebar, window controls on iPadOS 26, drag and
drop), iOS 17 and iOS 26 or later were checked by reading the code and, for
the iOS 17 scrolling path, by forcing it on iOS 18; they have not been run.
The camera cannot be tried in a simulator, and chats through real cloud
providers were not run: the test server had only stand-ins for them.

## Build and run

Open `UnslothStudio.xcodeproj`, pick a simulator, and run. There are no package
dependencies to fetch: LlamaKit is a local package in this folder.

Downloadable models need llama.cpp, built once from source. This step is
optional and needs CMake (`brew install cmake`):

```bash
LlamaKit/build-llama.sh
```

It clones llama.cpp at a pinned release, builds `LlamaKit/llama.xcframework`
for devices and the simulator (about 10 to 20 minutes) and deletes the
source again. It also writes `LlamaKit/Package@swift-6.0.swift`, the
manifest that links the framework. Both are gitignored. Without them the
app builds and runs as before, with no downloadable models, so run the
script before a build you mean to ship. To go back, delete both.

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

## How it compares with the web app

The app was checked against the web app's chat features one by one, from
the web app's source:

- 652 chat features were listed. 335 of them were missing on the phone or
  only partly there.
- 203 of those were first judged not worth having on a phone. A second
  reviewer went through them again: 190 stayed that way, 10 turned out to
  be on the phone already, and 3 were worth building and have been built.
  The 190 are left to Full Studio. They fall into a few groups: expert
  load options (GPU layers, speculative decoding, batch sizes, LoRA
  adapters, chat template overrides); setting up connections and their
  models; themes, fonts, wallpapers and profile pictures; import and the
  training export formats; manual ordering and the Library; account-wide
  switches that are set once; and desktop workflows such as live editor
  previews and security scan reviews.
- The other 132 were judged worth building or worth a closer look. After
  they were built, all 132 were checked again against the code: 93 were
  fully there, and 39 were still missing or partly there. Of those 39, 13
  have since been built, 10 are left to Full Studio and 16 were left out
  as not worth their weight on a phone.
- The larger things left out are listed under Limits below.

The check read code. What was then run in the app, and what was not, is
under "Not yet tested".

## Limits

### Left to Full Studio

The app's Full Studio tab is the web app itself, so these are one tap away
rather than rebuilt natively.

- Compare mode: the phone reads a compare chat one side at a time. It
  cannot start one or send to both sides together; use Full Studio for
  that.
- The app is in English only.
- Character chats can be read but not continued: their replies are written
  from character cards, persona and lorebook, which only the web app builds.
- A tool call waiting for approval is denied by the server a few minutes
  after no device is following the reply. "Run automatically" and Full
  access are left to the web app (Full Studio).
- "Always allow <app>" on a computer-use approval appears only while the
  chat's mode is "Approve for me"; a web mode the phone does not know
  counts as Ask for approval there.
- Spoken replies are made in Full Studio; the phone plays the ones saved
  there but cannot ask a model to speak.
- A model that can answer in speech answers a clip from the phone in text.
  Voice settings and the web's dictation engines are in Full Studio; for
  speech-to-text use the iOS keyboard's dictation. A recording stops,
  keeping what was recorded, when the app leaves the foreground. Clips in
  formats iOS can't play still go to the model.
- Knowledge bases, skills, a project's AGENTS.md and the global system
  prompt's custom variables are created and edited in the web app (Full
  Studio); the phone uses them.
- A section's sort, Mark all as read, New chat in a section and hiding a
  section are set in the web app. Removing a section on the phone asks
  first; there is no Undo as in the web app. A chat filed in a manual-sort
  section is placed by the server's usual rule, not at an exact spot.
- Deep Research's MCP search sources are chosen in Full Studio; the phone
  uses what is saved there.
- Project details on the phone covers a project's instructions and
  sources. Its MCP servers, working folder, folder sandbox and linked
  source folders are set in the web app (Full Studio), the workspace Files
  tab is not on the phone, and uploads use the server's default scan and
  figure reading. The phone lists projects by recent use; the web app's
  manual order, and projects pinned or filed in a section there, are not
  followed. Unread marks are per device.
- "Keep multiple models loaded" is on or off on the phone: choosing
  between "When they fit" and "Always" is done in Full Studio, and turning
  it on from the phone does not also turn on "Switch model by request" as
  Full Studio does.
- A chat is shared as Markdown. The web app's other export formats (HTML,
  PDF, CSV and the training formats) and importing chats are in Full
  Studio.
- Presets are chosen on the phone. They are saved, changed and deleted in
  Full Studio.
- Files from the web app's Library cannot be attached; attach from Photos
  or Files.
- Load options set a GGUF model's context from a list. Other formats'
  sequence length and exact values are set in Full Studio.

### What iOS allows

iOS suspends an app shortly after you leave it, and the app has no push
service.

- There is no push service. The reply-finished notification only works during
  the short time iOS lets the app run after you leave it; a reply that takes
  longer keeps running on the server and is waiting when you come back.
- Turns with photos, audio clips or a video, and servers or connections that refuse server-owned
  replies, use a live stream instead. Those stop if iOS suspends the app; the
  part received so far is kept.
- Replies that use tools also run on a live stream, as the server requires,
  so they stop if iOS suspends the app.
- A sleeping chat wakes on its own only while the app is open (the server
  keeps it hidden until a device shows it as woken, as with the web app).
  Sleep is not offered on a server that cannot put chats to sleep.
- Messages whose save failed are kept in memory only: quitting the app,
  signing out or switching servers before they are saved loses them.
  A crash during a live-stream reply (tools, photos) loses up to its last
  8 seconds; leaving the app saves what has been written so far.
- One queued message per chat. Its photos and documents are kept in memory
  only: after a relaunch only its text is back in the field, unsent.
- Pictures for listed names are looked up only while the chat stays open
  and the app is in front: leaving the chat, starting another turn or a
  queued follow-up skips the lookup and the reply is saved without them. As
  in the web app there is none for cloud models, chats with documents,
  retrieval or pictures, Ask for approval, or a stopped or failed reply.
- Reading aloud uses the device's voices and pauses other apps' audio
  while it reads. A clip cannot be scrubbed from the lock screen.
- On iOS 17, skill suggestions follow the end of the message, not the
  cursor: an @ typed in the middle of the text gets none. Text or links
  dragged onto the composer are not attached, only images and files.
- An Apple Intelligence reply is written while the app runs, like a live
  stream. It stops when iOS suspends the app, and iOS may stop it sooner as
  busy while the app is in the background. The part written so far is kept and
  can be continued.
- A reply from a downloaded model stops when you leave the app: iOS does not
  let an app use the GPU in the background. The part written so far is kept
  with "Paused when you left the app", and Continue finishes it. The model
  is let go then, so the next reply loads it again.
- iOS limits how much memory an app may use. A downloaded model needs about
  its file size plus 1 GB, so on some devices the larger models are muted.
  On a low-memory warning the model is let go; a reply that was being
  written stops and can be continued.
- A model download carries on while the app is in the background or
  suspended, but quitting the app from the app switcher cancels it. A
  download that fails starts again from the beginning.
- With the server unreachable, a chat that is already open still gets Apple
  Intelligence replies. Their saves are kept in memory and retried, as for any
  failed save. Until each save gives up, which can take a minute or more, a
  queued follow-up waits and "Couldn't save to chat history" can show more
  than once. The app still needs the server to launch and to open a chat.

### Smaller differences from the web app

- Favorites use the server copy the web app keeps. A browser that already has
  its own list keeps it, and its next change replaces stars made on the phone.
  Favorites cannot be reordered, and a star is for the whole model, not one
  quantization.
- Cancel loading is only in the model list. For a model the engine downloads
  itself, the download may still finish in the background, as in the web app.
- Saving a temporary chat asks no confirmation: the temporary banner goes
  away.
- Canvas previews block the network, as HTML previews do, and do not open on
  their own when a new canvas arrives.
- A code block's wrap and fold choices are not remembered once its row is
  rebuilt (after scrolling far away), and there is no wrap-by-default setting.
- The follow-up behavior (Queue or Steer) is set in the web app only; the
  phone reads it when the chat screen opens.
- A home-screen quick action changes the open chat but does not close a sheet,
  Full Studio or the drawer.
- The research activity list is built from the run's saved steps and sources:
  it leaves out the web app's thinking, plan and phase entries, and attempts a
  retry cleared.
- The fork divider links to its source chat only while that chat is in the
  chat list. Replies written on the phone record no first-token time.
- Read-aloud voices and speed are the device's own; the web app's browser
  voices, pitch, volume and model-based engines are not used.
- An archived chat being read stays read-only even while a reply still runs in
  it: Stop and tool approvals need Restore first.
- Find in chat marks the whole message holding a match rather than the words,
  and searches replies as Markdown source. Thinking, tool calls and attachment
  names are not searched.
- A preset's load settings are not applied from the phone. Self-hosted
  connections show no context usage.
- MCP servers and skills are added, edited and deleted in Full Studio; the
  phone only switches them. The offer-skills switch is kept per device, as the
  web app keeps it per browser.
- Saved prompts: prompt lists, import and export and pins stay in Full Studio.
  A prompt saved from a message keeps its text only, and when the phone and
  the web app edit one prompt at once the last save wins.
- A video in a reply downloads whole when Play is tapped (no streaming, up to
  200 MB). WebM and videos linked in a reply's text open in Quick Look.
- The model list shows no memory-fit verdict (the web app shows it only for
  Hub downloads), and load options cannot be saved for a model: those named
  settings live in the browser. Models that need custom code
  (trust_remote_code) are loaded from Full Studio, which runs the security
  review first.
- A cloud model's Info shows max output and reasoning levels only when the
  provider's catalog publishes them. "Also in memory" is read when the model
  list opens or is pulled to refresh.
- Source chips show the site's initial, not its favicon: the web app loads
  favicons from a third-party service the app does not contact. The web app's
  tool visibility setting (Collapsed, Auto, Expanded) is not offered; groups
  behave like Auto.
- Files for this chat shows once the chat is saved and has no retry for a
  document that failed to index. Files in this chat leaves out the web app's
  code snippets, pictures, edit history, sort and type filters. Uploads are
  read into memory and limited to 200 MB a file.
- Links to compare chats and archived chats are not handled, and a link to a
  chat the phone has not listed yet does nothing. There is no share extension:
  text selected in another app cannot be shared into a chat, only files
  opened.
- No message when a scheduled task finishes or fails, only the unread dot at
  the next refresh. Search finds chats and projects, not the web app's Files
  and Models tabs.
- The Context sheet leaves out the web app's separate memory, skill and MCP
  rows and Show prompt. There is no automatic continue when a reply stops at
  the response length (the web app continues up to three times); use Continue
  response.
- The Context sheet's near-limit advice is one general line; the web app's
  model-specific advice is left out.
- If a sent document's original is no longer on the server, its sheet closes
  and the chat says so.
- The GPU warning in Load options compares against the GPUs' full size, not
  the web app's VRAM budget, and leaves out its free-memory and system-RAM
  warnings. On servers from before October 2026 it appears only for a fixed
  context.
- Character replies are named as recorded on the reply, not by the character's
  current name, and show no portrait.
- A reply edited on the phone is saved without marks the phone does not track,
  so a scheduled task's reply can lose its mark; the question keeps its own.
- Computer use is set up in Full Studio (switching it on, system permissions,
  allowed and blocked apps). The server offers it only when Studio runs on the
  computer it serves, so many phone setups show no Computer use row. Its
  status is read at launch and on return to the app.
- A video attached from the phone is limited to 100 MB (the server takes 256
  MB), because it is held in memory while it is sent. A sent video does not
  play in the app, and the composer cannot record one. Whether a connection
  takes video follows its provider type, as on the server.
- Image editing works only for pictures from OpenAI's hosted image generation
  that kept OpenAI's ids, with an OpenAI image model selected. The edit
  request is saved as the visible message, as in the web app; regenerating it
  sends the text without the picture reference, and an edit cannot be queued
  while a reply is running.
- Turns cannot be bookmarked: the web app keeps bookmarks in each browser,
  so they would not sync. Jump to a message and Find in chat cover moving
  around a long chat.
- The web app's https links to a chat do not open the app, because a
  self-hosted server cannot register them with iOS. unsloth:// links do.
- Archived chats are one searchable list, not grouped by project.
- The widget's list of models is the one the app last read from the server it
  is signed in to (when it connects, when the model list is opened, when
  favorites change; up to 50). Signing out or switching servers empties it. A
  widget whose model is gone keeps its name and opens the app with a message
  saying the model was not found.
- Opening a model from the widget behaves like choosing it in the model list:
  it replaces the model in memory on the server and asks before stopping
  replies in progress. With several downloaded quantizations, or while another
  model is loading, it opens the model list instead.
- The widget and the app share the model list through an App Group
  (group.<bundle id>), which the signing team must be able to register;
  Xcode's automatic signing does this.
- With no model loaded, or a cloud model in use, the Fixed seed rows are
  hidden, so the device's seed can be set only while a GGUF, MLX or vLLM model
  is in use.
- Ollama's per-model thinking flag and a vLLM connection's "reasoning model"
  switch are kept in the web app's browser, so the phone decides those models'
  thinking from the server's model catalog only. A model that only the catalog
  bundled with the web app lists gets no thinking control.
- Thinking and its level are saved per chat, then per device, then for the
  account, not per model: the web app keeps its per-model choices in the
  browser. A saved level a model does not offer is moved to the nearest one
  it does. Because new chats share one thinking choice on the device, a Kimi
  web search change made in a new chat also changes thinking for new chats
  with other models.
- Right after a cloud model is chosen, its thinking control appears once the
  server has answered what the model supports.
- The tool-loop settings are read with the account's chat settings, not each
  time Settings opens, so a change made in the web app shows on the phone at
  the next refresh. While MCP is on in the open chat, Max tool calls per
  message shows Max and cannot be changed, because the phone then sends no
  cap; the web app's memory of the cap from before MCP is kept in its browser.
- The web app's OCR scanned pages and Describe figures & charts switches,
  which apply when a document is uploaded, are not on the phone.
- Preserve thinking is not sent with Deep Research. With a model that has only
  the on/off Think chip, it is changed from Settings, not from the composer.
  Load options has no reasoning
  budget message field, and a budget saved as a --reasoning-budget extra
  argument is not shown and wins over the field.
- Apple Intelligence has a small context window (4,096 tokens on iOS 26.0 to
  26.3; the app reads the size from the system). A long system prompt or a big
  document can fill it alone. Before iOS 26.4 the app estimates tokens, so a
  reply can still stop partway because the chat is too long, and whether a
  reply reached its token limit is estimated too.
- Continue with Apple Intelligence needs the reply and its question to fit in
  the window together. A reply that already fills most of it can't be
  continued there; choose another model to continue it.
- When a chat switches to Apple Intelligence partway, the earlier turns from a
  server model are sent without their tool results, pictures and thinking.
- The web app labels Apple Intelligence replies "Local model", shows no last-
  used-model notice for such a chat, and answers there with its own model.
- Apple Intelligence is not offered in widgets, Shortcuts, unsloth://chat
  links or Favorites.
- Downloaded models are a fixed list of three Qwen3.5 models. Other models
  and quantizations, searching Hugging Face, and pausing a download are not
  offered. Like Apple Intelligence, they are not offered in widgets,
  Shortcuts, unsloth://chat links or Favorites.
- A downloaded model reads at most 8,192 tokens, the reply included. Each
  reply reads the whole chat again (Qwen3.5 keeps nothing between replies),
  so a reply in a long chat takes longer to start.
- Downloaded models take no photos, audio, video, tools, web search or
  memory, Compact now is not offered, and earlier replies' thinking is not
  sent back to the model.
- A build made without running LlamaKit/build-llama.sh has no downloadable
  models.
- Response length is per device, not per chat. A chat's seed cannot be
  handed back to this device's seed: turning Fixed seed off in This chat
  means a new seed for each reply, as a cleared seed does in the web app. A
  chat started on the phone keeps no tool switches of its own until one is
  flipped in it.
- Drafts are kept on the device only and cleared on sign-out.
- Documents are limited like the web app: 20 MB for text files, 200 MB for
  other documents.
- A display formula that uses \begin{array}, \tag, \color, \overbrace,
  \substack or an unknown command is drawn as styled text, as is the last
  formula of a reply while it is still streaming. Inline math in a table
  cell, or wider than the line, is styled text too. A line holding a
  typeset inline formula is a little taller than its neighbours, a typeset
  formula inside a link is not tappable, and long-pressing a paragraph to
  copy it leaves such formulas out (the reply's Copy gives the TeX).
- Markdown images that point at other websites are not loaded, as in the web
  app. HTML previews cannot load anything from the network, and React or JSX
  blocks and Mermaid diagrams have no preview.
- An attached file reaches python only if it finished uploading before you
  sent the message and was attached within the last half hour; otherwise
  the model gets its text, as before. Files over 50 MB (200 MB for formats
  only python opens) are attached as text only, and a chat passes at most
  its 64 newest files to the sandbox. Switch Code on before attaching a
  CSV or text file if python should open it.
- The provider's code sandbox starts fresh for each message sent from the
  phone.
- A document opened from a search card starts at its first page: Quick
  Look cannot jump to the cited page, which is shown in the title. The file
  is held in memory while it downloads and its size is not checked first.
- Table actions are offered once the reply has finished, and copied or
  shared tables are plain text (links, bold and code marks are dropped),
  both as in the web app.
- Compact now is offered for a chat with messages, on a cloud connection
  that can compact on demand or a local model that supports tools, and not
  while a reply is running. The request is kept for the current session
  only.
- An MCP App interactive view opens in a sheet, not inline in the chat as
  on the web.
- A reply with a single block of thinking shows it above the reply even when
  that thinking came after some answer text (for example during Continue).
- While editing a sent message, attachments the phone can't show (files
  with no readable text) appear as fixed chips: they can be kept or
  removed but not opened.
- Rewind on the phone restores files only; to also move the conversation back,
  edit the message.
- Rewind needs a server that has it; on an older server the item is hidden
  after the first try. File changes made in turns sent from an older version
  of the app were not recorded and cannot be rewound.
- Unlike the web app's temporary chat, which is never written to the
  server, the phone's is stored on the server while it is open and shows in
  the web app's chat list until the phone deletes it. On a server without a
  per-chat Memory switch, memory cannot be turned off for it. A message's
  own Fork still makes an ordinary chat from it.
- Images: whether an image or video model is ready in Studio is read at
  launch, on return to the app and after a model is loaded from the phone,
  so a model loaded elsewhere shows up at the next of these.
- A chat the web app saved as "Run automatically" runs as "Approve for me"
  on the phone, which does not offer running without approval. A chat started
  on the phone has no mode of its own until one is picked in it. Picking
  the default in Settings > Permissions replaces a mode picked earlier in
  the Tools menu with no chat open; one picked there afterwards applies to
  this phone only. While MCP is on,
  the phone lifts the tool-call limit to its maximum.
- The picture under an SVG code block sits in a card of fixed height rather
  than at its own size. As in the web app, an SVG with scripts, event
  handlers, foreignObject, iframe, embed or object gets no picture there,
  only the Preview button; so does one over 100 KB. A picture that fails to
  draw is not tried again until the app restarts.
- A footnote number inside a link's text, or in the full-screen table
  view, cannot be tapped, and a tapped number shows its note in a sheet
  rather than scrolling to the list at the end of the reply. In a list that
  mixes directions every item follows the list's direction. HTML tags with
  attributes are shown as written. Copy as Markdown puts a space where a
  cell had a line break.
- Improve writing does not keep the custom choices saved in a browser, and
  the new text appears when it is finished instead of streaming into the
  field.

### Not yet tested

Testing was done on iPhone simulators with iOS 18 against a local Studio
server. These have not been run:

- iPad and other regular-width layouts, iOS 17 (the oldest supported
  version) and iOS 26.
- A real cloud provider. Connections were checked against a mock provider
  only, so a provider's own code sandbox, computer use and compaction have
  not been seen working.
- The lock-screen and Control Center card for read-aloud and reply audio:
  the simulator does not show one, so only the in-app side was checked.
- The sign-in screen's warning that a server still on its default password
  will shut down: the server gives one only when it listens on the
  network, and the test servers listened on this Mac alone. (Signing in
  with a setup code, the forced password change and the username field of
  a multi-user server were checked.) Also the notice for a chat whose
  cloud model is no longer offered.
- Fast mode and per-provider sampling against a real provider, and a
  preset that carries load settings.
- Opening a document from the sources listed in a Deep Research run's
  activity sheet.
- The camera (the simulator has none), drag and drop from another app, and
  recording from a microphone. An attached audio file was sent and stored
  correctly, but the test model's runtime refused audio, so no answer to a
  clip was seen.
- The thinking-dependent sampling defaults of Qwen models (no Qwen model
  was loaded). The cards for a picture-only web search and for a
  provider's own code execution were checked with stored replies, not a
  live provider. "Also in memory" was checked with an embedding model
  only.
- Features that need something the test server did not have. A reply that
  uses the computer after Computer use is switched on from the phone (the
  switch and what it tells the server were checked, against a server set
  to a virtual screen). The GPU memory warning in Load options (the test
  server is Apple silicon, where it rightly stays quiet). Attaching a
  video (the test model does not read video, so only the absence of
  Choose video was seen). Sending an image edit to OpenAI (the Edit image
  button and the message for a model that cannot edit were checked on a
  stored picture). The Unsloth Decisions preset (Decisions was off).
- Thinking levels against a real provider. Levels, Off and the on/off
  switch were sent through mock connections and the request fields read
  there (reasoning_effort with the level or "none", thinking enabled or
  disabled), and Kimi's two kinds of control were seen. The Anthropic,
  OpenAI, Gemini, Mistral, MiniMax and OpenRouter tables were compared
  with the web app's code and run through a small harness, not used in a
  chat. No local model with effort levels (gpt-oss, GLM, DeepSeek) was
  loaded; a local model's Think switch was checked on and off.
- The Lock Screen widget on a real iPhone and on iPad. On the simulator
  the round, rectangular and inline sizes were added, a model chosen, and
  a tap opened a new chat with that model; links for a cloud model, a
  missing model and no model were opened, also with the app not running
  and while signed out (the link ran after the sign-in).
- Of the newer settings: the small-Qwen thinking default and the "Always
  on" chip (no such model was loaded), Preserve thinking with a local
  model (the test model's template does not support it; a llama.cpp-style
  mock connection received preserve_thinking), the Max tool calls row
  while MCP is on, Preserve thinking from the composer's thinking menu (no
  test model had both levels and Preserve thinking), and a tool-loop or retrieval value in a live tool
  request. Saving each setting was checked on the server: tool call
  duration and Preserve thinking with the account, retrieval settings
  with the chat and, from a new project chat, with the account, and a
  reasoning budget in the loaded model's status.
- VoiceOver itself. Labels, values and traits were read from the
  accessibility tree, which is what VoiceOver speaks, but no one listened
  to it.
- Apple Intelligence inside the app on a real iPhone or iPad, or on an iOS 26
  or 27 simulator. The app side (the model list, sending, Stop, Continue,
  Improve writing, titles, saving, the "Context compacted" divider, the not-
  ready states and replies while the server is down) was checked on an iOS 18
  simulator with the debug-only launch argument -debug.onDeviceAvailability
  echo, which offers the model and streams each question back word by word.
  The engine code was also run on a Mac against Apple's model there:
  streaming, earlier turns, the token limit, stopping, token counts, leaving
  old turns out, the too-long messages and Continue. Not run: the estimate
  used before iOS 26.4; Apple Intelligence being turned off or downloading
  while the app is open; a reply stopped in the background; the safety filter,
  refusal and language messages; and the "On this iPad" header.
- Downloaded models on a device. They were run only in an iOS 18.1 simulator,
  on the CPU, with Qwen3.5 0.8B: the download, cancelling it, a download that
  finished in the background, the checksum, replies with thinking on and off,
  Stop, Continue (also after a line break), a reply paused by leaving the app,
  loading the model again after that, a chat longer than the context, deleting
  a model (also while it answers), and a model too big for the device, with a
  pretend limit. Not run: a real device and its GPU, and so real speed and
  memory use; the 2B and 4B models; memory warnings; a download that ends
  after iOS has closed the app; and an iPad.

## Layout

```
Config/                 Build settings, Info.plists, entitlements, optional Local.xcconfig
Shared/                 The model list the app shares with its widget
UnslothWidgets/         The Lock Screen widget
UnslothStudio/App/      App entry point and the connect / sign-in state
UnslothStudio/Networking/  API client, SSE parsing, Cloudflare Access
UnslothStudio/Models/   Threads, messages, model and status types
UnslothStudio/Stores/   Chat state: threads, streaming, model loading
UnslothStudio/Views/    Screens and the markdown renderer
UnslothStudio/Support/  Keychain, theme, markdown parser, highlighter
LlamaKit/               Local package that runs GGUF models with llama.cpp
```

## Acknowledgements

Downloaded models run with llama.cpp and its ggml library
(https://github.com/ggml-org/llama.cpp), under the MIT License. The built
framework also contains xxHash (https://github.com/Cyan4973/xxHash), under
the BSD 2-Clause License. It is built from source by
`LlamaKit/build-llama.sh` and is not checked in.
