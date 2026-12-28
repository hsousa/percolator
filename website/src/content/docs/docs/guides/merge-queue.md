---
title: Merge queue
description: Choose how agents land finished work, and how Percolator checks it and lands it on your main branch.
sidebar:
  order: 7
covers:
  - packages/PercolatorCore/Sources/PercolatorCore/MergeQueue/*
  - packages/PercolatorProtocol/Sources/PercolatorProtocol/MergeQueue.swift
  - packages/PercolatorUI/Sources/PercolatorUI/MergeQueue/*
  - packages/PercolatorCore/Sources/PercolatorCore/Config/LandingSettings.swift
  - apps/mac/Sources/Shell/LandingSettingsSection.swift
  - apps/mac/Sources/Shell/MergeQueueSettingsSection.swift
  - apps/mac/Sources/Shell/MergeQueuePresentations.swift
  - apps/ios/Sources/Shell/MergeQueueScreens.swift
---

When several sessions finish at once, each has to rebase, run the checks and push before the others move the branch again. The merge queue does this for them. An agent submits its finished branch, and Percolator lands the submissions one at a time.

The queue works in git projects with a remote. It lands on the remote's default branch, such as `main`.

## Choose how work lands

The first time an agent wants to land its work in a project, the session's transcript asks **How should work land in** the project. Choose one:

- **Merge Queue**: Percolator checks the work, then pushes it. The card also shows what you [approve](#approve-it-first).
- **Pull Request**: the agent pushes its branch, opens a pull request with its own tools and gives you the link. Percolator doesn't follow or merge it.
- **Leave It to Me**: the agent stops at a finished branch, and you land it.

**Applies to** says for whom. **Just Me** keeps the choice in your `.percolator.local.json`, so nothing has to be committed. With **Everyone**, the agent also commits it to the project's `.percolator.json` with its work.

Agents in the project follow the choice from then on, whatever the project's own instructions say. What you ask an agent for directly goes before it. The one exception: while work lands another way, the merge queue takes nothing.

To change it, open the project's settings on the Mac and pick another way under **Landing**. If you leave the merge queue, work that was waiting or being checked goes back to its sessions, and their agents are told the new way. A push that has started finishes. If you choose the merge queue again later, you approve it again. A running agent follows a change from its next start.

A project whose queue you approved already uses the merge queue, and isn't asked.

### Land without asking

Agents land their work when you ask. To have them land it once it's finished and checked, set **When** to **When It's Finished** under **Landing**. If the project's shared settings suggest that, it still takes your choice here: a shared file never turns it on for you.

## How the queue lands work

An agent submits its work with a [Percolator tool](/percolator/docs/reference/agent-tools/). You can ask for it in your own words, such as "land this through the merge queue". The work must be committed on a branch of its own.

For each submission, Percolator:

1. Fetches the target branch and rebases the work onto it, in a worktree of its own.
2. Prepares that worktree with the project's worktree setup.
3. Runs the verify command.
4. Pushes to the target branch. It never force-pushes.

If the rebase or a check fails, nothing is pushed. The work goes back to its session with the output, and the agent can fix it and submit again. The next submission carries on.

While the work waits or is being landed, the session's row in the sidebar shows the merge queue's icon, and the session isn't marked unread. You are notified when the work has landed.

Once the work has landed, a card in the session's conversation says so, and the session shows as Done, or as Your turn when something is left for you.

## Approve it first

The queue runs nothing until you allow it. You do that on the card that asks how work lands. If the project's settings say already that it lands through the queue, the card asks **Let Percolator land work in** the project instead. Until you answer, the session has an orange mark in the sidebar. The card shows:

- **Pushes to**: the branch, the remote and its address.
- **Checks with**: the verify command the agent proposes. You can change it. It runs outside the agent's sandbox, so read it.
- **After landing**: the command that runs after each landing, if the branch has one in its `.percolator.json`.

Choose one:

- **Allow** checks every submission with that command. Later ones land without asking again.
- **Land Without Checks** pushes without running anything.
- **Not Now** sends the work back to its session. Percolator asks again the next time.

Percolator asks again when an agent proposes another command, or when the remote or its default branch changes. It also asks when the commands in the branch's `.percolator.json` are new or changed, and submissions wait until you answer. The card then shows what you approved **Before** under each value that changes. If the project's settings name the verify command, the card shows it and you can't change it there.

You can answer on the Mac, or on an iPhone or iPad paired with it.

To withdraw the approval, open the project's settings on the Mac and choose **Turn Off** under **Merge Queue**. Nothing lands until you allow it again.

## Follow the queue

A session in the queue shows a merge symbol in the sidebar. It is gray while the session waits and green while its work is being landed. An orange mark means the work needs your approval. On the Mac, point at the row to see its place or how long it has been running. If an agent asks you something else or is working, that shows instead.

If you turn on **Differentiate without color** in the device's accessibility settings, the green symbol also has a ring around it.

Above the message box, one line says where the work is going and how far it is:

| The line | What it means |
| --- | --- |
| Choose above how this lands<br>Approve above to land this on main | Nothing happens until you answer the card in the conversation. |
| Will land on main · 2nd in line | Its turn comes by itself. |
| Landing on main · Checking, 6m | It is being rebased, checked or pushed now. |
| Won't land yet · Queue paused | You paused the queue, or something is wrong and the line says what. |

You can keep using the session meanwhile. New commits aren't included until the agent submits again.

**Details** opens [what the landing is doing](#see-what-a-landing-does). While the queue is paused, **Show Queue** opens the project's Overview instead, where you resume it. The **…** menu removes the work from the queue, or takes back Archive When Landed.

To see a project's whole queue, select the project in the sidebar, or tap it on iPhone and iPad, and open its [Overview](/percolator/docs/guides/sessions-and-worktrees/#overview) tab. The queue is under **Merge Queue**. **Recent** lists the work that landed, and the work that came back with the reason.

- **Pause** stops the current check and starts nothing new. A push that has started finishes.
- **Resume** carries on.
- A row's menu opens the session, shows its details or removes it from the queue. Work under Recent keeps its details too. Work can't be removed once its push has started.

Percolator pauses the queue itself when it can't go on, for example when the remote can't be reached or the target branch fails its own checks. The page says why. Fix it, then choose **Resume**.

### See what a landing does

**Details** lists the steps of a landing with their state and time: Rebase, Setup, Checks, Push, and After landing when the project has a command for it. Select a step to see its output. On iPhone the output opens on its own screen.

- Under a step are the builds it runs through the [build queue](/percolator/docs/guides/build-queue/), including those that wait in line. Select one to see its progress and output. The build queue keeps only its newest runs, so an old one may be gone.
- When the build queue [runs failed tests again](/percolator/docs/guides/build-queue/#run-failed-tests-again), the second run has its own row, marked **Second run**. The first build says **Failed, running again** meanwhile, and **Passed on second run** if every failed test then passed. Otherwise it stays failed.
- While a step runs, **Last output** says how long ago its command printed something. A command that prints little can still be working.
- When the checks were [skipped](#when-a-check-is-skipped), the step says why.
- The commits being landed are at the top. If the target branch moved since the work was last checked, its new commits are there too.

When the work has landed or come back, a card in the session's conversation keeps the summary: the commits, how long it waited and was checked, or why it came back. If the command that runs after landing fails, a second card says so. **Details** on a card opens the same steps again. **Archive Session** on the latest landed card archives the session when you're done with it.

Percolator keeps the output of the project's newest 100 finished landings, up to the last 1 MB of each step. After that, Details still shows the steps and their times.

## Keep the project folder up to date

After a landing, Percolator also brings your project folder up to date with the target branch. It only moves the folder forward, and only when nothing there can get lost or disturbed. It leaves the folder exactly as it is when:

- It's on another branch, or has commits of its own.
- It has uncommitted changes, or a merge, rebase or other git operation is under way.
- A file git doesn't track is where the update would put one.
- An agent, a background task, a terminal command or a queued build is running there.

The project's Overview then says how many commits the folder is behind, and why. Percolator looks again regularly and updates the folder once nothing is in the way. Percolator doesn't notice builds and editors you started outside it.

What runs in the [project's workspace](/percolator/docs/guides/sessions-and-worktrees/#the-projects-workspace) counts too. A dev server you leave running in a terminal there holds back every update until you stop it, and so does an agent's turn until it ends. An open terminal at its prompt doesn't.

**Update** on Overview fetches the branch and updates the folder now. If something is running there, it asks first. It never overrides the other reasons.

The repository's `post-merge` hook runs after an update, as it does after `git pull`. If it fails, Overview says so.

To turn this off, open the project's settings on the Mac and turn off **Update Project Folder** under **Merge Queue**. Overview still says how far behind the folder is, and **Update** still works.

## Archive a queued session

Archiving a session with work in the queue asks first. **Archive When Landed** keeps the session until its work has landed, then archives it. The session stays if the work fails, if it has new changes, or if something is still running in it.

## Write a verify command

The verify command runs in your login shell, in the queue's worktree, with the rebased work checked out. Builds and tests it puts in the [build queue](/percolator/docs/guides/build-queue/) show there under the name of the session being landed, marked **Merge queue**. How it exits decides what happens:

| Exit code | What happens |
| --- | --- |
| `0` | The work is pushed. |
| `75` | The command couldn't run, for example because a device was busy. Percolator tries again after 1, 5 and 15 minutes, then pauses the queue. |
| Anything else | The work goes back to its session with the end of the output. |

A command that prints nothing for 30 minutes is stopped, unless it has a job in the [build queue](/percolator/docs/guides/build-queue/). The work then goes back to its session.

These environment variables tell it what is being landed:

| Variable | Value |
| --- | --- |
| `PERCOLATOR_QUEUE_BASE` | The target branch's commit the work was rebased onto. |
| `PERCOLATOR_QUEUE_HEAD` | The commit that would be pushed. |
| `PERCOLATOR_QUEUE_VERIFIED_BASE` | The commit the work was based on when the agent already ran this command on it. Empty when that isn't known. |
| `PERCOLATOR_QUEUE_CACHE` | A folder where your command can keep results between runs. Empty when there is none. |

You can use them to test only what changed between the base and the head.

When `PERCOLATOR_QUEUE_BASE` equals `PERCOLATOR_QUEUE_HEAD`, Percolator is checking the target branch alone, to find out whether the branch itself is broken. **Your command must then run everything.** If it tests only what changed, it finds nothing to test and passes a broken branch.

```sh
if [ "$PERCOLATOR_QUEUE_BASE" = "$PERCOLATOR_QUEUE_HEAD" ]; then
  make test
else
  scripts/test-changed.sh "$PERCOLATOR_QUEUE_BASE" "$PERCOLATOR_QUEUE_HEAD"
fi
```

### When a check is skipped

Percolator doesn't run the command again for work it has just checked, for example when a push failed or Percolator restarted. It skips the command only if its own run passed within the last day and all of this is unchanged:

- The command.
- The target branch's commit, and the commits on top of it with their files, messages and authors.
- macOS, Xcode and the command's environment variables.
- The project's worktree setup, the files it copies in, and the build output it wipes.
- The simulator services set in the global config and in the project root's `.percolator.local.json`.

The landing's details then say that the checks were skipped, and why. The command also doesn't run if the agent says it ran it on exactly this commit and the target branch hasn't moved. A check of the target branch alone always runs. If that check fails, Percolator forgets every earlier pass and deletes the results your command kept.

Percolator can't notice every change on your Mac, such as an update of another tool. That is why a pass counts for one day only.

### Keep partial results

A command with several steps can keep what each one found in `PERCOLATOR_QUEUE_CACHE`, so a later run carries on where the last one stopped. The folder belongs to the project and stays when Percolator resets or replaces the queue's worktree.

- Name each result after everything it depends on, such as `git rev-parse 'HEAD^{tree}'` and the version of your tools.
- The variable is empty when the target branch is checked alone, so that check can't use an old result.
- Delete what you no longer need. Percolator only deletes the whole folder: after a week without a run, when the disk runs low, when the target branch fails its own check, or when you remove the project. It never does so while your command runs.

## Set it for the project

Set the commands in the project's settings on the Mac under **Merge Queue**, or in `.percolator.json`:

```json
{
  "mergeQueue": {
    "verify": "scripts/verify.sh",
    "landed": "scripts/deploy.sh"
  }
}
```

- `verify` replaces the command you approved.
- `landed` runs after each landing, at the landed commit. It can run twice for one landing, for example when Percolator restarts, so make that safe. If it fails, the work stays landed, and the project's Overview and the session's transcript say so.

Percolator reads `.percolator.json` from the branch work lands on, as it is on the remote. It never reads these commands from the submitted branch or your project folder. A command you change there applies once the change has landed and you have allowed it. Until then, the project's settings say so. If a landing itself changes `landed`, neither command runs after that landing, and the project's Overview says so.

`updateProjectFolder` set to `false` stops Percolator from [updating the project folder](#keep-the-project-folder-up-to-date). It needs no approval.

A value in your own `.percolator.local.json` replaces the shared one. See [Settings](/percolator/docs/reference/settings/#merge-queue).
