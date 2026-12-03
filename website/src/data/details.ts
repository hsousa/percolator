// "The fine grind." (#1231): every detail here ships today. `refs` = the issues that shipped it, for review (not shown);
// a detail that only ships with the iPhone app carries `soon`. Copy = shipped behaviour only (website/AGENTS.md).
export interface Detail {
  icon: string;
  title: string;
  text: string;
  refs: number[];
  soon?: string;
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
      { icon: 'split', title: 'Fork from a reply', text: 'Branch a Claude Code conversation at any finished turn and try the other idea.', refs: [147] },
      { icon: 'queue', title: 'Queue while it works', text: 'Messages sent mid-turn wait their turn. Send now, edit or cancel.', refs: [148] },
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
      { icon: 'search', title: 'One palette', text: '⌘K for sessions, projects, files, settings and every transcript.', refs: [863, 865, 871] },
      { icon: 'palette', title: 'Tints and icons', text: 'A colour per project and an icon found in its repo.', refs: [101, 133] },
    ],
  },
  {
    title: 'Browser and simulator',
    text: 'What the agent sees is what you see, and either of you can drive.',
    items: [
      { icon: 'shield', title: 'Asks before LAN', text: 'Agents browse public sites freely; private-network pages ask you first.', refs: [958, 962] },
      { icon: 'plug', title: 'Dev servers found', text: "A session's local servers are listed in its browser tab, one click away, even on another Mac.", refs: [257, 259, 278] },
      { icon: 'inspector', title: 'Web Inspector, docked', text: 'DevTools below the page, in the same tab.', refs: [417] },
      { icon: 'phone', title: 'A simulator per checkout', text: "Tests run on the worktree's own simulator; idle ones shut down.", refs: [1016, 1018] },
      { icon: 'fold', title: 'Frames and folds', text: "Xcode's device frames, rotation and foldable poses, animated.", refs: [351, 293, 349] },
      { icon: 'image', title: 'Zoom and screenshot', text: 'Pan in on a pixel and save it at full resolution.', refs: [292, 312] },
    ],
  },
  {
    title: 'Builds and disk',
    text: 'Many agents, one Mac, no meltdown.',
    items: [
      { icon: 'route', title: 'Plain commands', text: 'xcodebuild and swift go through the queue as they are. No script changes.', refs: [1011, 274] },
      { icon: 'cpu', title: 'Fair shares', text: 'Each build gets its share of cores and waits for free memory.', refs: [682, 685] },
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
      { icon: 'bell', title: 'Push only when away', text: "Pushes are encrypted on your Mac and only sent when you're not at one.", refs: [1126, 1127], soon: 'iPhone' },
      { icon: 'menubar', title: 'Menu bar helper', text: 'Counts the sessions waiting on you and warns when disk runs low.', refs: [1133, 806] },
      { icon: 'eyeoff', title: 'No telemetry', text: 'No analytics in the apps. The privacy page lists what leaves your Mac.', refs: [] },
      { icon: 'update', title: 'Small updates', text: 'Sparkle delta updates from the last three releases.', refs: [1145] },
    ],
  },
];
