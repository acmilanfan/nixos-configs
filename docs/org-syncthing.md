# Keep Git metadata and sync state out of Org sync

Home Manager adds `/.git` and `/.wd-org-sync` as the first rules in
`~/org/.stignore` if the Org directory exists, leaving other ignore rules in
place. `/.wd-org-sync` holds the bridge's personal sync baselines, detached data
and crash-recovery history journal and must not be synced between machines.
The helper does not create the Org directory or change Syncthing's `.stfolder`
safety marker. Git and Syncthing now have separate jobs: use Syncthing for the
Org files and Git explicitly for history, not for transporting the index, refs,
or stashes.

`.stignore` is local to each device. For the initial rollout, pause the Org folder
on the other writable peers, or disconnect them. Apply the Home Manager config
on each Nix-managed host, or add `/.git` and `/.wd-org-sync` as the first rules
in the folder's **Ignore Patterns** on any other device. Check the rules on each
device before resuming. On a managed host where `~/org` was created after
activation, rerun activation or set the rules manually before starting sync. Do
not initialize a missing marker to bypass a Syncthing error; first check that
the expected folder is intact.

Before pulling an Org commit that removes the tracked `.stfolder` file, preserve
the existing local marker on each Git checkout. Git can remove the directory
when it removes its last tracked file. Verify the marker still exists before
resuming sync; if Git removed it, restore that checkout's saved marker only
after confirming the Org folder contents are intact.

Existing `.git` conflict copies are not repaired or removed by the exclusion. If
a checkout has trouble, preserve any unpushed work before performing Git recovery
on that device. Never copy a peer's `.git` directory over it.
