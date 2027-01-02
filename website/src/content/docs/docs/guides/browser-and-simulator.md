---
title: Browser and simulator
description: Use the built-in browser, iOS simulators and the other tabs of a session, alone or together with your agents.
sidebar:
  order: 8
covers:
  - packages/PercolatorProtocol/Sources/PercolatorProtocol/Layout.swift
  - packages/PercolatorProtocol/Sources/PercolatorProtocol/OpeningRegion.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Browser/BrowserHostTransport.swift
  - packages/PercolatorUI/Sources/PercolatorUI/Simulator/SimulatorPointerInput.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Browser/BrowserStillSender.swift
  - apps/mac/Sources/Browser/BrowserFindBar.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Browser/BrowserSleepPolicy.swift
  - packages/PercolatorClient/Sources/PercolatorClient/BrowserSleepSetting.swift
  - packages/PercolatorClient/Sources/PercolatorClient/WorkItemOffer.swift
  - packages/PercolatorProtocol/Sources/PercolatorProtocol/KeyedIssueAddress.swift
  - apps/mac/Sources/Browser/WorkItemActions.swift
  - helpers/issue-section/section.js
  - helpers/chromium-extension/content.js
  - helpers/safari-extension/manifest.json
  - packages/PercolatorClient/Sources/PercolatorClient/IssueLink/ChromiumBrowser.swift
  - apps/mac/Sources/Settings/IssueExtensionSection.swift
  - packages/PercolatorCore/Sources/PercolatorCore/Browser/BrowserIssueSection.swift
  - packages/PercolatorClient/Sources/PercolatorClient/BrowserIssueSectionSetting.swift
  - apps/ios/Sources/Palette/IssueSessions.swift
  - packages/PercolatorUI/Sources/PercolatorUI/Browser/BrowserDriverBadge.swift
  - apps/ios/Sources/Browser/BrowserAgentOverlay.swift
  - packages/PercolatorUI/Sources/PercolatorUI/Browser/Notes/PageNotesOverlay.swift
  - packages/PercolatorUI/Sources/PercolatorUI/Browser/Notes/PageNotesOverlay+iOS.swift
  - packages/PercolatorUI/Sources/PercolatorUI/Browser/Notes/PageNotesParts.swift
  - packages/PercolatorUI/Sources/PercolatorUI/Browser/Notes/PageNotesPresentation.swift
  - packages/PercolatorUI/Sources/PercolatorUI/Simulator/SimulatorNotes.swift
---

Every session has tabs. Besides the conversation, a session can show a browser, an iOS simulator, files, a diff and terminals. You and your agents share the browser and the simulator. What the agent sees is what you see, and either of you can drive.

## Browser tabs

Percolator has its own browser, a Chromium-based one, built into the app. Open a browser tab in a session and use it like any browser: type an address, go back and forward, reload. Right-click a link to open it in a new tab or copy it. Command-click or middle-click opens a background tab.

On the Mac, swipe left or right with two fingers on the trackpad to go forward or back. An arrow comes in from the edge of the page as you swipe. Once it fills with color, let go to navigate, or swipe back the other way to stay.

On the Mac, the usual shortcuts work: ⌘R reloads the page, ⇧⌘R reloads it without the cache, and ⌘F finds text in it. Press Return or ⌘G for the next match, ⇧⌘G for the previous one, and Esc to close the find bar. You can drag images, links and other things around inside a page, but not out of it or into it from other apps.

Web Inspector docks below the page in the same tab, so you can debug without leaving the session.

### Video and sound

The built-in browser plays AV1, VP9 and VP8 video, and Opus, FLAC, MP3 and WAV sound. It can't play H.264 or HEVC video, AAC sound or HLS streams, so many MP4 files and some streaming sites don't work in a browser tab. A video with AAC sound can also play silently, without an error. That is a limit of the browser, not a bug in the page.

To check such a page, open it in Safari or in a simulator. For your own pages, AV1 or VP9 video with Opus sound plays in a browser tab. Agents know about the limit, and see which video or sound on a page failed and why.

A video file you open in a [preview tab](#file-preview-and-files) is not affected.

### Start a session from an issue

Open a GitHub, GitLab or Forejo issue in a browser tab, or an issue in the side panel of a GitHub project, and the toolbar shows a **Start Session** icon next to the address. It opens New Session on the project whose git remote is the issue's repository, with the message filled in. If none of your projects match, or several do, you pick one first. If the project the tab belongs to matches, Percolator uses that one. Nothing starts until you send the message.

None of this needs an account connected to Percolator:

- **GitLab**: an issue's page, on gitlab.com or your own server. Epics and a group's own work items are not recognized.
- **Forejo and Gitea**: an issue's page on Codeberg, or on any server that one of your projects has as a git remote.

It works on Linear and Jira issues too:

- **Linear**: an issue's page.
- **Jira Cloud**: an issue's page, or an issue selected on a board or in its backlog.
- **Your own Jira server**: an issue's page, or an issue selected on a board.

Linear and Jira issues belong to no repository, so New Session opens on the project the tab belongs to. Percolator recognizes a Jira server by its addresses, which end in `/browse/ENG-123`. Another site that uses the same form shows the icon too.

Once a session was started on the issue, the icon becomes **Show Session** on all your devices and takes you there. After you archive that session, it is **Start Session** again. In the issue's own session there is no icon.

You can also right-click a link to an issue and choose **Start Session on #42…**. In a project's table, the rows' titles are such links. The link menu works on the Mac you are using, not in the tabs of another Mac.

**Insert Reference to #42**, in the link menu and in the toolbar's **⋯** menu, adds the issue's number or key, its link and, except on Linear and Jira, its repository to the end of the session's message without sending it.

Both are in the Session menu and in the command palette too. On iPhone and iPad, find them in the browser's **⋯** menu.

You can change [what the message says](/percolator/docs/guides/sessions-and-worktrees/#sessions-from-an-issue).

### Dev servers

A session's local servers, such as a dev server an agent or one of your terminals started, are listed in an empty browser tab and in the toolbar's **Dev Servers** popover. On the Mac, its icon shows only while a server is running. Click a server to open it. This also works when you look at a session on another Mac.

### Notes on a page

Point at what should change on a page and tell an agent. On the Mac, click the **Add Notes to Page** button in the browser toolbar. It is also in the **⋯** menu, the Session menu and the command palette.

- **Pick an element**: move the pointer over the page and the element under it is highlighted. Click it to add a note, then write what should change. Press ↑ to pick the element around it, ↓ to go back inside, and Return to add the note.
- **Move around**: scrolling still moves the page, and the numbered pins follow their elements. Clicks and typing don't reach the page until you close notes.
- **Change your mind**: click a pin, or a note at the bottom of the page, to edit it. The ✕ next to a note removes it.
- **Send**: add a message for all the notes if you like, then click the send button. The agent gets your notes with a picture of the page and what it needs to find each element. While the agent works, Option-Return in the message field sends the notes when its turn ends.

If the session has several agents, choose which one gets the notes. Percolator suggests the agent that opened the tab, or else the one you looked at last.

After you send, the page stays open and a message offers **Show** to go to the agent. Esc closes a note, then notes mode. Notes you haven't sent stay with the tab, on every page you noted, and the toolbar button shows how many there are. Closing the tab deletes them, so Percolator asks first.

Notes work in the tabs of another Mac too, if its Percolator is recent enough. A note you add on one device shows on the others.

#### Notes on iPhone and iPad

Choose **Add Notes to Page** in the browser's **⋯** menu. Where there is room, and while a tab has unsent notes, the button is also next to the address. It is in the command palette too.

- **Pick an element**: tap it to outline it, then tap **Add Note**, or tap the element again. The two arrow buttons pick a larger or a smaller element instead.
- **Move around**: drag to scroll the page, and pinch to zoom in on small elements.
- **Send**: the message and the send button are where the address bar was. The ✕ brings the address back, and your notes and message stay.

With a pointer or a hardware keyboard on iPad, notes work as on the Mac: a click adds a note at once, and ↑, ↓, Return and Esc do the same.

Notes don't show in full screen. They are back when you leave it.

#### Fix a UI bug with notes

1. Ask the agent to start the dev server and open the page, or open it yourself from **Dev Servers**.
2. Click **Add Notes to Page** and click the element that looks wrong.
3. Write what you expected, such as "This button should line up with the title", and press Return. Add a note for anything else on the page.
4. Click the send button, then **Show** to follow the agent as it works.
5. Go back to the browser tab and check the result. If something is still off, add another note.

### The session in a GitHub issue's page

A GitHub issue open in a browser tab also shows its session in the page itself. A **Percolator** section at the top of the sidebar has the session's name, what it is doing, its branch and its outcome, with a **Show Session** button. If the issue has no session, the button is **Start Session**. With several sessions on the issue, you see the one used last and how many more there are. It works in the side panel of a GitHub project too.

In a narrow tab GitHub moves the sidebar below the comments, so Percolator's logo next to GitHub's **Copy link** does the same. A dot on it means the issue has a session.

The buttons work on the device you click them on, and only for you: a click by an agent or by the page itself does nothing. In the issue's own session you see its status, without a button. If Percolator can't find the place in GitHub's page, it leaves the page alone, and the icon next to the address still works.

GitHub's page can read what the section shows. To turn it off, use **Show sessions in issue pages** in Settings > Agents, or in the host's settings on iPhone and iPad. Pages that are already open follow.

### The session in other browsers

On the Mac, an extension shows the same section in GitHub's issue pages in Safari, Helium, Google Chrome, Brave, Microsoft Edge, Vivaldi and Arc. Of the Chromium browsers it has been tried by hand in Helium only so far. It shows the sessions of every host you added to Percolator. **Show Session** brings Percolator forward on the session. **Start Session** opens New Session filled in, and nothing starts until you send the message.

In Safari, the extension comes with Percolator:

1. In Percolator, open Settings > General and click **Open Safari Settings…** under **Issues in other browsers**.
2. Turn on **Percolator** in Safari's list of extensions.
3. Allow it on github.com: Safari asks the first time you open a page there, or set it under **Edit Websites…**.
4. Reload the issue's page.

Percolator's settings show whether Safari has it turned on. It is updated with Percolator. If Safari doesn't list it, quit Safari and open it again.

To install it in the other browsers:

1. In Percolator, open Settings > General and turn on your browser under **Issues in other browsers**. Google Chrome and Brave share one switch.
2. Click **Show in Finder** next to **Extension**.
3. In the browser, open the Extensions page and turn on **Developer mode**.
4. Drag the folder from Finder onto that page.

The status under the switch changes to **Connected** while an issue is open in the browser. The browser may ask whether Percolator can be opened the first time you click a button.

After an update of Percolator, the section in these browsers may ask you to update the extension. Click the reload button on its card in the Extensions page, then reload the issue's page.

While Percolator isn't running, the section only has an **Open in Percolator** button. A session on a host that isn't connected says **Not connected**.

The extension runs on github.com only, and can only ask Percolator which session an issue has. It can't change anything. To remove it, turn off the switch in Settings and remove the extension in the browser. In Safari, turn it off in Safari's settings.

### Sleeping tabs

A page uses memory even when nobody looks at it, so Percolator puts hidden browser tabs to sleep. The tab stays where it was, with its title, icon and notes. When you or an agent use it again, the page loads again, and you see its last picture meanwhile. Back and Forward still work.

The tab you looked at longest ago goes first. Tabs sleep when:

- more than 8 are loaded,
- pages use more memory together than the limit,
- the Mac runs low on memory, or
- a tab was hidden for 24 hours.

The memory limit is automatic: one eighth of the Mac's memory, from 2 to 8 GB. To choose another, or none, use **Memory limit** below **Sleep hidden tabs** in Settings > Agents, or in the host's settings on iPhone and iPad.

A tab stays awake while you see it on any device, for 30 minutes after an agent used it, while it plays sound, with Web Inspector or a prompt open, and when it holds text you typed or the result of a form. Pages on `localhost` sleep only when the Mac runs low on memory.

A page that wakes up starts from the top. To keep one loaded, such as a call or a page that works in the background, turn on **Keep Awake** in the tab's **⋯** menu. To turn sleeping off for all tabs, use **Sleep hidden tabs** in Settings > Agents, or in the host's settings on iPhone and iPad.

A hidden tab that is still awake uses less of the processor: after a minute its page stops drawing, but keeps loading data. Some pages pause while hidden and catch up when you show them. This doesn't happen to a tab with **Keep Awake** on, one that plays sound, or one an agent used in the last 30 minutes, and turning sleeping off doesn't change it.

### Tabs on another Mac

A browser tab of a session on another Mac, or on your iPhone, is a video of the page. It stays light while the page moves. On a good connection the moving video is also in full color, so colored text stays sharp while you scroll or while something on the page is animated. As soon as the page rests, the video is replaced by an exact picture of it, so text and colors look the way they do on that Mac. On a slow connection the picture is skipped and the video sharpens instead.

### Agents and the browser

Agents drive the same browser tabs you see. They can open a page, click, type, scroll, press keys, take screenshots and read the page, and wait for it to load. You watch it happen in the tab, and you can take over at any time: click, type or scroll in the page. Moving the pointer over the page doesn't interrupt the agent.

The page glows around its edge while an agent drives it, and a badge names the agent. The badge is at the top of the page, or at the bottom in full screen on iPhone and iPad. Click or tap the badge to go to that agent. Both stay between the agent's actions, and go away when its turn ends or you take over. They also show for a session on another Mac.

A cursor shows where the agent acts, on the Mac and on iPhone and iPad. It moves to the place the agent clicks before the click happens, ripples on the click, and fades shortly after the last action. When the agent scrolls, the cursor shows in the middle of the page. The cursor isn't part of the page, so it never gets in the way of your clicks and isn't in the agent's screenshots. With **Reduce Motion** on, it goes to each place without gliding.

After a click, a tap or a key press of yours, the agent reads the page again and carries on. To keep it off the page, choose **Take Over** in the badge. The badge then says that you have the page, and stays until you choose **Hand Back** or close the tab, also after the agent's turn ends or Percolator restarts. Meanwhile agents can still read the page and take screenshots, but they can't click, type, scroll, navigate or close the tab. An agent that tries is told that you have the page, and to ask you for it.

Agents open any site, including `localhost`, local network and tailnet pages, without asking you to approve it.

See [Agent tools](/percolator/docs/reference/agent-tools/) for what agents can do.

### Sign-ins

Sign in to a site in a browser tab as you would anywhere else. Percolator keeps the browser's data on your Mac, in `~/.percolator/browser-profile`, so sign-ins and cookies last between launches.

:::note
Percolator keeps one browser profile per Mac, and agents use the same browser. A site you are signed in to is signed in for your agents too.
:::

## iOS simulator tabs

A simulator tab shows an iOS simulator inside the session. Percolator draws the device in Xcode's own frame. The buttons on the frame work: click the home, power and volume buttons to press them on the device. You can rotate the device, and foldable devices show their folded poses.

On an iPad simulator you can use your mouse as the iPad's pointer. Turn on **Pointer** below the device: while your mouse is over the screen, it moves the iPad's own pointer, with hover, click, right-click and scroll. Turn it off to use your mouse as a finger again. This works on the Mac app only.

Each checkout gets its own simulators, so two sessions never boot, install on or erase each other's. Test runs that name a simulator use the checkout's private copy. A session can use several simulators at once.

Private simulators run slimmed down. Background services such as iCloud, Siri and HealthKit stay off to save memory. A service your app declares an entitlement for, such as iCloud, HealthKit or Siri, turns on by itself for that project; push notifications are the exception. To turn on another one, or to turn one off, use Settings > Simulators > **Simulator services** for every project, or a single project's settings. Your own setting always wins over an entitlement. Agents can also ask whether a project's simulators support a feature, such as push notifications or HealthKit, and which service to keep on.

### Notes on an app

Point at what should change in an app and tell an agent, as with [notes on a page](#notes-on-a-page). On the Mac, click the **Add Notes to Simulator** button in the simulator toolbar. It is also in the Session menu and the command palette, and only there while the tab is too narrow for the button. On iPhone and iPad, it is in the tab's **⋯** menu and the command palette, and in the bar when there is room or the tab has unsent notes.

- **Pick a control**: click it on the Mac, or tap it and then **Add Note** on iPhone and iPad. On the Mac, ↑ and ↓ pick a larger or a smaller control. Where the app names no control, the note is about that spot.
- **Move around**: scrolling still moves the app. Clicks, taps and typing don't reach it until you close notes, and an iPad simulator's pointer pauses.
- **Follow the pins**: a pin stays with its control when you scroll, rotate or fold the device. It hides while the control isn't on the screen. A pin on a spot, or on one of several controls with the same name, shows only while the screen is as it was.
- **Send**: the agent gets your notes, a picture of each screen and each control's app, type, label, accessibility identifier and position. Percolator never adds what is typed in a text field, but the pictures show the screen as it is.

Notes stay with the tab when it shows another simulator, and when the simulator shuts down. Closing the tab deletes them, so Percolator asks first. Notes don't show in full screen.

### Sound during test runs

While a test run uses a checkout's private simulator, the simulator makes no sound on the Mac it runs on. The copies Xcode makes of it for parallel testing are silent too. Simulators you open yourself, and simulators outside a test run, keep their sound.

To hear a run, click the speaker button in the simulator tab. The sound stays on until that run ends. On iPhone and iPad, it is in the tab's **⋯** menu. The copies for parallel testing have no tab, so they always follow the setting. When a run starts or ends, the sound can take a few seconds to change.

To keep the sound on, turn off **Mute simulators during test runs** in Settings > Simulators, or in a project's settings for that project only.

### Agents and the simulator

Agents can open a simulator of a specific device, like an iPhone Duo or an iPad, tap, type, swipe, press the hardware buttons, rotate it, take screenshots and read the screen's elements. They can run a whole flow in one step and find elements by label or accessibility identifier. They can also erase the session's own simulators.

When an agent switches to another device, it reuses the session's simulator tab. When an agent shuts a simulator down, its tab closes too, unless it has notes you haven't sent.

### Memory and shutdown

Booted simulators use a lot of memory, so Percolator keeps them in check:

- Idle simulators shut down after a while, 20 minutes by default.
- A cap limits how many stay booted. Over it, the least recently used idle ones shut down first.
- A simulator an agent leaves for you stays up for 30 minutes after it reports or notifies you. Agents can keep one longer.
- Archiving a session or removing its project shuts its simulators down.

Set these in Settings > Simulators. See the [build queue guide](/percolator/docs/guides/build-queue/) for details.

## Other tabs

### File preview and files

The Files tab browses the session's files. Open one in a tab to read it or edit it in place, with find, replace and autosave. A preview tab shows a single file, such as a document, a picture, a video or a sound. Videos and sounds play in place, also from a remote host, and wait for you to press play. A format the system can't play says so. When an agent opens a file for you, it appears in a preview tab. An HTML file is opened in a browser tab, rendered, rather than shown as source.

### Diff

The Diff tab shows what changed in the session's checkout. In a worktree session, Session scope shows every change since it branched, committed or not, and lists its commits.

### Terminals

Terminals are tabs too. They open in the bottom region.

## Regions

A session's tabs sit in three regions: main, bottom and side.

| Region | What opens there |
| --- | --- |
| Main | The conversation, agents you add and the session's own pages. |
| Bottom | Terminals. |
| Side | Everything that goes along with the conversation: diff, files, browser, simulator and preview tabs, and agents that another agent adds. |

Opening a tab that is already open leaves it where it is. A new browser, simulator or preview tab joins the others of its kind. Agents follow the same rules when they open a tab for you.
