# Offsite backups live on an encrypted, squashed git branch

Offsite copies of every Backup set are GPG-encrypted (AES-256, one passphrase),
split into chunks under 100 MB, and pushed to a branch of a git remote
(`PI_LAB_BACKUP_REMOTE`, default this repo's origin). We chose git because the
Pi already holds a GitHub deploy key and git needs no extra account,
credentials or daemon. Every publish is also verifiable: a Restore drill is a
`git fetch` plus a checksum.

**Consequences.**

- **Size cap.** Git hosting suits the secrets and database Backup sets (MBs to
  low GBs), not bulk files. The Mastodon set leaves out the remote-media cache
  (re-downloadable) for the same reason. Nextcloud user files, Paperless documents and media
  are deliberately out of scope. They belong on Syncthing or a USB disk, not on
  this adapter.
- **Squashed history.** Deleting a file in a new commit doesn't shrink the
  remote, so the branch is squashed to a single commit on every publish
  (`PI_LAB_BACKUP_SQUASH=true`). Old copies then become unreachable and
  GitHub's GC can drop them; the Pi's own backup clone expires its reflog and
  runs `git gc --prune=now` after every publish, so they leave the SD card too.
  The push is a `--force-with-lease` on the backup branch only.
- **Private remote.** If the default origin is public, the ciphertext is public
  too. A separate private repository is the recommended setting.
- **Swapping the transport.** Every git detail sits inside `scripts/lib/offsite.sh`
  (plus `branch_checkout` in `common.sh`, shared with the State capture)
  behind `offsite_put` / `offsite_fetch_latest` / `offsite_latest_field`. Its
  internals (sync, publish, rotation, LATEST pointers) assume a working tree,
  so moving to restic, rclone or S3 means rewriting that module, but no caller
  changes.
