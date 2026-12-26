# Maintaining Hex Lab

`upstream/dev` is stock Hex. `origin/dev` is upstream plus one merge per topic
branch, rebuilt on every sync, and is the only branch to ship. The fork doesn't
use pull requests. Upstream's rule that `dev` only takes PRs doesn't apply here.
Keep one focused commit per topic, including its relevant checks and notes.
Amend fixes into the owning commit, then rebuild `dev`. Earlier history is in
the tag `archive/dev-2026-12-26`. Never replay it on top of these.

| Topic | Base | What to keep and when to drop it |
| --- | --- | --- |
| `feature/ios-identity` | `upstream/dev` | Keep the signing team, bundle IDs, App Group, URL scheme, disabled upstream feedback and blue iOS icon separate from the store install. Check new targets, entitlements and links: a new `hex-dictation://` link merges cleanly but opens the store app. Reuse any upstream identity configuration that covers these needs. |
| `feature/keyboard-dictation` | `upstream/dev` | Leave when Cohere starts loading to upstream. If a recording stops while it is still loading, wait for it. Keep long recordings on Cohere. Run full English cleanup on demand inside the keyboard using the app's cleanup switch, even with warm mic off. Respect memory and language guards. Review speech and cleanup independently and drop each part upstream covers. |
| `feature/ios-home` | `feature/keyboard-dictation` | Keep Home read-only except for Dictate and Advanced. Show the speech engine, cleanup and last keyboard result in one card. Use upstream settings behind Advanced, and show upstream's Meetings card when Meetings is on. Links must push `HomeRoute`; another type compiles but does nothing. Retire the card if upstream covers this. Leave the keyboard UI alone. |

## Each sync

1. Fetch both remotes. Before moving any refs, save the previous release
   (`origin/dev`), its upstream base, the new `upstream/dev` and the topic
   tips as commit IDs. Compare upstream with each behavior above, even if
   the patch applies cleanly. Record a keep, rewrite or drop decision for each.
2. Rebase topics in table order. For a dependent topic, replay **only** its
   own commit with `git rebase --onto <new-base> <old-base> <topic>`. When a
   parent goes away, move its children to the nearest surviving base. Adapt
   to upstream's current APIs and remove obsolete code, tests and notes.
3. Assemble a fresh integration branch from the pinned upstream revision.
   Merge surviving topics in order with `--no-ff`. Check the diff against
   upstream and compare it to the previous release. Resolve any integration
   conflicts in the owning topic so the next build is reproducible.
4. Run the checks for the parts that changed. For speech use the long-recording
   case in `StreamingAudioResamplerTests`. For cleanup use `KeyboardCleanupTests`.
   For Home check the model status and navigation to Dictation and Privacy. A simulator
   cannot verify Neural Engine latency. For runtime changes, check the model
   names on a phone after a short and a long English recording.
5. Point `dev` at the rebuilt branch and check that its tree matches the one
   that was built and tested. Push the topics and `dev` together with
   `git push --atomic` and an explicit `--force-with-lease=<ref>:<old-id>` for
   each. Force-push only these refs.
6. Build a signed standalone release with the next build number. After
   installing, open the keyboard once and leave it up for about 30 seconds. iOS
   prepares Cohere on its first load after an install (about 18 s). Later loads
   take about 0.2 s.

Keep personal settings, vocabulary, recordings, logs and signing material out
of Git.

## Settings changes in every rebase reply

Compare the old and new upstream revisions, then the previous Hex Lab release
and the integrated result. Check the app, Advanced (including Labs), keyboard,
shared defaults and migrations. A setting can change without its label changing.
Give the previous release and new upstream commit in the reply.

Include **Settings changes** in the reply to the user. Lead with anything
worth reviewing. For each new, changed, moved, renamed or removed setting,
give its path in Hex Lab, what changed and why it matters, its default, and
whether existing choices carry over or need action. Mention availability
limits and any upstream controls the fork hides, replaces or handles
automatically. Flag unknown upgrade behavior instead of guessing.

If there are no changes, say so explicitly. Summarize other user-visible
changes since the previous release separately.
