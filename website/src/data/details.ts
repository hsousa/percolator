// "The fine grind." (#1231): every detail here ships today. `refs` = the issues that shipped it, for review (not shown);
// Copy = shipped behaviour only (website/AGENTS.md).
export interface Detail {
  icon: string;
  title: string;
  text: string;
  refs: number[];
}

export interface DetailGroup {
  title: string;
  text: string;
  items: Detail[];
}

export const detailGroups: DetailGroup[] = [
  {
    title: 'Agents',
    text: 'Claude Code and Codex, run by Percolator, shown in its own transcript.',
    items: [
      { icon: 'sparkle', title: 'Your accounts, plural', text: 'Several Claude and ChatGPT accounts per Mac; pick one per session.', refs: [20, 225] },
      { icon: 'question', title: 'Questions, inline', text: "Answer Claude's questions or allow a command right in the transcript.", refs: [939, 941] },
      { icon: 'children', title: 'Child sessions', text: 'Agents start side quests in their own worktree, within a budget you set.', refs: [699, 940] },
      { icon: 'layers', title: 'Work, folded', text: 'Everything an agent runs and edits between two messages folds into one row; its live line says what it is doing.', refs: [1291, 1316] },
      { icon: 'handoff', title: 'Sessions that delegate', text: 'One session asks another for work, and that agent acts on it as if you had asked.', refs: [1290] },
      { icon: 'gauge', title: 'Limits in plain sight', text: '5-hour and weekly usage per account, and an optional resume when a limit resets.', refs: [364, 912] },
    ],
  },
  {
    title: 'Sessions and files',
    text: 'One project, many checkouts, each with its own tabs.',
    items: [
      { icon: 'pool', title: 'A pool of worktrees', text: 'Checkouts are reused with their build caches, so a new session builds warm.', refs: [748, 749] },
      { icon: 'terminal', title: 'Terminals that stay', text: 'Scrollback is kept and terminals come back after a restart.', refs: [43] },
      { icon: 'command', title: 'Slash commands', text: '/archive, /rename and /diff from the message box, ranked by how often you use them.', refs: [923, 824] },
      { icon: 'file', title: 'Edit in place', text: "Browse any session's files and edit them in a tab, with find, replace and autosave.", refs: [226, 385, 1170, 1171] },
      { icon: 'search', title: 'One palette', text: "⌘K for sessions, files, settings and every transcript, and to change the agent's model or effort.", refs: [863, 865, 871, 1318] },
      { icon: 'tree', title: 'Worktree setup', text: 'New worktrees start from the latest main, copy your .env, link node_modules and run a setup command.', refs: [1342, 1374, 1375] },
    ],
  },
  {
    title: 'Browser and simulator',
    text: 'What the agent sees is what you see, and either of you can drive.',
    items: [
      { icon: 'globe', title: 'Local pages too', text: 'Agents open localhost, LAN and tailnet pages as freely as public ones: no prompt per site.', refs: [1240] },
      { icon: 'plug', title: 'Dev servers found', text: "A session's local servers are listed in its browser tab, one click away, even on another Mac.", refs: [257, 259, 278] },
      { icon: 'inspector', title: 'Web Inspector, docked', text: 'DevTools below the page, in the same tab.', refs: [417] },
      { icon: 'phone', title: 'A simulator per checkout', text: "Tests run on the worktree's own simulator, slimmed: iCloud, Siri and HealthKit stay off unless a project needs them.", refs: [1016, 1018, 1322, 1323] },
      { icon: 'fold', title: 'Frames and folds', text: "Xcode's device frames with working buttons, rotation and foldable poses, animated.", refs: [351, 293, 349, 1371] },
      { icon: 'hourglass', title: 'Booted, within reason', text: 'A cap on booted simulators; idle ones shut down, and one an agent leaves for you stays up.', refs: [1305, 1306] },
    ],
  },
  {
    title: 'Builds and disk',
    text: 'Many agents, one Mac, no meltdown.',
    items: [
      { icon: 'route', title: 'Plain commands', text: 'xcodebuild and swift go through the queue as they are. No script changes.', refs: [1011, 274] },
      { icon: 'cpu', title: 'Fair shares', text: 'Each build gets its share of cores, up to a cap you set, and waits for free memory.', refs: [682, 685, 1299] },
      { icon: 'box', title: 'UI tests in a VM', text: 'With Tart installed, Mac UI tests run in a throwaway VM, so they never take your screen.', refs: [1041] },
      { icon: 'watch', title: 'Hang watchdog', text: 'A hung test is stopped, with a report of where it hung.', refs: [370] },
      { icon: 'hammer', title: 'An Xcode per project', text: 'Pick one per project or session; .xcode-version is honoured.', refs: [1066, 1063] },
      { icon: 'disk', title: 'Reclaim disk', text: 'See what each checkout uses, and sweep old DerivedData and simulators.', refs: [805, 802] },
    ],
  },
  {
    title: 'Remote, iPhone and trust',
    text: 'Your Macs, your keys, your data.',
    items: [
      { icon: 'lock-net', title: 'Noise-encrypted links', text: 'Devices pair by code or invite link; every frame is encrypted end to end.', refs: [154, 176] },
      { icon: 'macs', title: 'Finds its way home', text: 'Tailscale and .local routes, redialled on wake or a network change.', refs: [966, 968, 842] },
      { icon: 'bell', title: 'Push only when away', text: "Pushes are encrypted on your Mac and only sent when you're not at one.", refs: [1126, 1127] },
      { icon: 'menubar', title: 'Menu bar helper', text: 'Counts the sessions waiting on you and warns when disk runs low.', refs: [1133, 806] },
      { icon: 'eyeoff', title: 'No telemetry', text: 'No analytics in the apps. The privacy page lists what leaves your Mac.', refs: [] },
      { icon: 'update', title: 'Small updates', text: 'Sparkle delta updates from the last three releases.', refs: [1145] },
    ],
  },
];
