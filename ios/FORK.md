# Maintaining Hex Lab

`upstream/dev` is stock Hex. `origin/dev` integrates the fork and is the only
branch to ship. Keep one small commit per behavior, including its relevant
checks and notes. Fold fixes into the owning commit on the next sync. The
old `ios-*` PR branches are history. Never replay them on top of these.

| Topic | Base | What to keep and when to drop it |
| --- | --- | --- |
| `feature/ios-identity` | `upstream/dev` | Keep the signing team, bundle IDs, App Group, URL scheme, disabled upstream feedback and blue iOS icon separate from the store install. Check new targets and entitlements. Reuse any upstream identity configuration that covers these needs. |
| `feature/keyboard-cohere` | `upstream/dev` | Start speech when the keyboard appears. An immediate stop waits for the same load. Longer clips stay on Cohere across 35 and 90 seconds. Drop each part upstream handles. Keep the memory and language guards. |
| `feature/keyboard-cleanup` | `feature/keyboard-cohere` | Use the existing cleanup preference for both the app and keyboard. With warm mic off, finish eligible English dictation in the keyboard. Load cleanup on demand and respect memory warnings. Remove the shared snapshot and runner once upstream covers this locally. |
| `feature/ios-home` | `feature/keyboard-cleanup` | Keep Home read-only except for Dictate and Advanced. Show the speech engine and cleanup, distinguishing the last keyboard result from configured models. Use upstream settings behind Advanced. Retire the card if upstream covers this. Leave the keyboard UI alone. |

## Each sync

1. Fetch both remotes. Save the old base and topic tips locally. Compare the
   new upstream implementation with each behavior above, even if the patch
   applies cleanly. Record a keep, rewrite or drop decision per behavior.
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
5. Update only the fork's topic refs, using explicit leases for rebased refs.
   Integrate through a PR to the fork's `dev`. Preserve its prior history and
   verify that the merged tree matches the tested integration. Build a signed
   standalone release with the next build number. Keep personal settings,
   vocabulary, recordings, logs and signing material out of Git.
