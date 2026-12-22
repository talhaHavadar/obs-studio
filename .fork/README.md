# Fork notes

This fork is upstream OBS Studio with one feature on top: macOS Screen Capture
in display mode can hide a list of applications. Enter application names or
bundle identifiers under "Hide applications from capture". An excluded
application stays hidden when it is launched while capturing.

The fork branch `master` is always upstream `master` with the fork commits
rebased on top. Fork-only files live in `.fork/` and in
`.github/workflows/fork-*.yaml`, so they never conflict with upstream.

## Workflows

| Workflow | Trigger | What it does |
| --- | --- | --- |
| Fork Upstream Sync | Daily at 05:23 UTC, or manual | Rebases `master` onto upstream `master`, pushes it with upstream tags, disables upstream workflows and starts an arm64 build to check the result. |
| Fork macOS Build | Manual | Builds an unsigned `.dmg` for arm64, x86_64 or both. With "release" checked, it publishes the disk images as a GitHub release. |

When the rebase conflicts, the sync workflow fails and opens an issue titled
"Upstream sync conflict" that lists the conflicting files.

## Sync deploy key

The sync workflow pushes with a deploy key, because upstream commits change files in `.github/workflows` and the default `GITHUB_TOKEN` cannot push those. The key only has access to this repository and does not expire. To replace it:

```sh
ssh-keygen -t ed25519 -N "" -C fork-upstream-sync -f sync-key
gh repo deploy-key add sync-key.pub --allow-write --title "Fork Upstream Sync"
gh secret set FORK_SYNC_DEPLOY_KEY < sync-key
rm sync-key sync-key.pub
```

Then delete the old key with `gh repo deploy-key delete`.

## Installing a build

The builds are ad-hoc signed, not notarized. After copying `OBS.app` to
`/Applications`, remove the quarantine flag so macOS opens it:

```sh
xattr -dr com.apple.quarantine /Applications/OBS.app
```

macOS ties the Screen Recording, Camera and Microphone permissions to the code
signature. Each new build has a new ad-hoc signature, so grant the permissions
again after updating.

Twitch, YouTube and Restream account connection needs API keys that only
upstream has. Streaming with a stream key works.

## Resolving a sync conflict

```sh
git fetch upstream
git rebase upstream/master
# resolve the conflicts, then check the feature still works:
.fork/tests/sck-exclusion/run.sh
git push --force-with-lease origin master
```

## Testing the feature

`.fork/tests/sck-exclusion/run.sh` compiles the macOS Screen Capture sources
against a stubbed libobs and runs them on this Mac. A test app fills the screen
with magenta, and the test counts captured frames that show it. It needs Nix,
the Xcode command line tools and Screen Recording permission for the terminal.
The screen flashes magenta for about two minutes.

## Contributing upstream

The OBS contribution guidelines require human-written code and descriptions.
This feature was written with an AI assistant, so it cannot be submitted
upstream as it is.
