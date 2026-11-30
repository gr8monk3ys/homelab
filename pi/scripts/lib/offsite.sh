# shellcheck shell=bash
# Offsite backup module: encrypted copies of a Backup set on a git branch.
# See docs/adr/0001-offsite-backups-on-an-encrypted-git-branch.md for why git.
#
#   source "$(dirname "${BASH_SOURCE[0]}")/../lib/offsite.sh"   # also loads common.sh
#
# Interface:
#   offsite_put <set> <dir> [label]      tar the *contents* of <dir>, encrypt, checksum,
#                                        split, publish as the set's new latest copy,
#                                        rotate old copies. Prints KEY=VAL lines.
#   offsite_fetch_latest <set> <dest>    fetch, reassemble, verify checksum, decrypt and
#                                        extract the latest copy into <dest>.
#                                        Prints KEY=VAL lines (file, timestamp, source).
#   offsite_latest_field <set> <field>   read a field of the set's LATEST pointer as last
#                                        fetched, without fetching ("" when absent).
#
# Sets and their per-set settings (directory, LATEST pointer, archive prefix,
# retention, branch) come from the Backup set table in backup_sets.sh. All sets
# share one lock, so writers never race on the working clone.
#
# Configuration (per-set settings: see backup_sets.sh):
#   PI_LAB_BACKUP_PASSPHRASE     required; placeholder values are refused
#   PI_LAB_BACKUP_REMOTE         git remote URL (default: this repo's origin — prefer a
#                                separate *private* repository)
#   PI_LAB_BACKUP_REPO_DIR       working clone (default ~/homelab-secure-backups)
#   PI_LAB_BACKUP_WORK_DIR       scratch space (default ~/.local/state/pi-lab/backup-work)
#   PI_LAB_BACKUP_SQUASH         true (default): publish each copy as a single-commit branch
#                                so deleted copies really leave the remote
#   PI_LAB_BACKUP_CHUNK_SIZE     split size (default 90m, under GitHub's 100 MB limit)

# shellcheck source=scripts/lib/backup_sets.sh
source "$(dirname "${BASH_SOURCE[0]}")/backup_sets.sh"

_offsite_check_set() { backup_set "$1" offsite_dir >/dev/null; }

_offsite_repo_dir() { echo "${PI_LAB_BACKUP_REPO_DIR:-$HOME/homelab-secure-backups}"; }

_offsite_remote() {
  if [[ -n "${PI_LAB_BACKUP_REMOTE:-}" ]]; then
    echo "$PI_LAB_BACKUP_REMOTE"
  else
    git -C "$REPO_DIR" remote get-url origin
  fi
}

_offsite_require_passphrase() {
  if is_placeholder "${PI_LAB_BACKUP_PASSPHRASE:-}"; then
    die "PI_LAB_BACKUP_PASSPHRASE is unset or a placeholder; run scripts/backup/bootstrap_backup_passphrase.sh"
  fi
}

_offsite_gpg() {
  printf '%s' "$PI_LAB_BACKUP_PASSPHRASE" |
    gpg --batch --yes --quiet --pinentry-mode loopback --passphrase-fd 0 "$@"
}

_offsite_sync() { branch_checkout "$(_offsite_repo_dir)" "$(_offsite_remote)" "$1" "$2"; }

# Squashed-away copies are unreachable after a publish; drop them from the local
# clone too, or every copy ever published accumulates on the SD card. Loose
# objects go every time (cheap); packs are rewritten only when several pile up.
_offsite_drop_unreachable() {
  local dir="$1" packs
  {
    git -C "$dir" reflog expire --expire=now --all &&
      git -C "$dir" prune --expire=now
  } || warn "pruning the backup clone failed"
  packs="$(git -C "$dir" count-objects -v | awk '$1 == "packs:" {print $2}')"
  if ((${packs:-0} > 4)); then
    git -C "$dir" gc -q --prune=now || warn "git gc of the backup clone failed"
  fi
}

_offsite_publish() {
  local branch="$1" message="$2" dir old tree commit
  dir="$(_offsite_repo_dir)"
  git -C "$dir" add -A . || die "staging the backup failed"
  if git -C "$dir" rev-parse -q --verify HEAD >/dev/null && git -C "$dir" diff --cached --quiet; then
    return 0
  fi
  if [[ "${PI_LAB_BACKUP_SQUASH:-true}" == true ]]; then
    # Lease on the tip branch_checkout just fetched (or on absence, when the
    # branch is new), so a concurrent writer from another host is never clobbered.
    old="$(git -C "$dir" rev-parse -q --verify "refs/remotes/origin/$branch" || true)"
    tree="$(git -C "$dir" write-tree)" || die "git write-tree failed"
    commit="$(git -C "$dir" commit-tree "$tree" -m "$message")" || die "git commit-tree failed"
    git -C "$dir" update-ref "refs/heads/$branch" "$commit" || die "git update-ref failed"
    git -C "$dir" push -q --force-with-lease="$branch:$old" origin "$branch" ||
      die "push of $branch was rejected; the offsite copy was NOT published"
    # The squashed-away copies are unreachable now; drop them from the local clone
    # too, or every copy ever published accumulates in its .git on the SD card.
    git -C "$dir" update-ref "refs/remotes/origin/$branch" "$commit"
    _offsite_drop_unreachable "$dir"
  else
    git -C "$dir" commit -q -m "$message" || die "git commit failed"
    git -C "$dir" push -q origin "$branch" || die "push of $branch was rejected; the offsite copy was NOT published"
  fi
}

# Delete copies older than the retention window, judged by the timestamp in the
# file name (checkout mtimes are meaningless). The copy LATEST points at is kept.
_offsite_rotate() {
  local set="$1" dir="$2" keep cutoff prefix current checksum stem stamp
  keep="$(backup_set "$set" offsite_keep_days)"
  [[ "$keep" =~ ^[0-9]+$ ]] || return 0
  cutoff="$(date -u -d "-$keep days" +%Y-%m-%dT%H-%M-%SZ)"
  prefix="$(backup_set "$set" offsite_prefix)"
  current="$(kv_get checksum "$(cat "$dir/$(backup_set "$set" offsite_latest)" 2>/dev/null)")"
  for checksum in "$dir/$prefix"-*.tar.gz.gpg.sha256; do
    [[ -f "$checksum" ]] || continue
    [[ "$(basename "$checksum")" == "$current" ]] && continue
    stem="$(basename "$checksum" .sha256)"
    stamp="${stem#"$prefix"-}"
    stamp="${stamp%.tar.gz.gpg}"
    if [[ "$stamp" < "$cutoff" ]]; then
      rm -f "$checksum" "$dir/$stem" "$dir/$stem.part."*
    fi
  done
}

# Runs inside with_lock's subshell: the EXIT trap cleans up however it ends, and
# every step is checked explicitly so a failure can't be reported as success.
_offsite_put_locked() {
  local set="$1" src="$2" label="$3"
  local branch subdir work stamp stamp_iso prefix stem archive enc dest repo part
  local -a parts=()
  branch="$(backup_set "$set" offsite_branch)"
  subdir="$(backup_set "$set" offsite_dir)"
  repo="$(_offsite_repo_dir)"
  work="${PI_LAB_BACKUP_WORK_DIR:-$PILAB_STATE_DIR/backup-work}"
  stamp="$(utc_stamp)"
  stamp_iso="${stamp:0:13}:${stamp:14:2}:${stamp:17}"
  prefix="$(backup_set "$set" offsite_prefix)"
  stem="$prefix-$stamp.tar.gz.gpg"
  archive="$work/$prefix-$stamp.tar.gz"
  enc="$work/$stem"
  mkdir -p "$work" || die "cannot create $work"
  # shellcheck disable=SC2064  # expand now: the paths are fixed for this run
  trap "rm -f '$archive' '$enc' '$enc'.part.*" EXIT

  tar -C "$src" -czf "$archive" . || die "archiving $src failed"
  _offsite_gpg --symmetric --cipher-algo AES256 --output "$enc" "$archive" || die "encryption failed"
  split -b "${PI_LAB_BACKUP_CHUNK_SIZE:-90m}" -d -a 3 "$enc" "$enc.part." || die "splitting failed"

  _offsite_sync "$branch" write
  dest="$repo/$subdir"
  mkdir -p "$dest" || die "cannot create $dest"
  (cd "$work" && sha256sum "$stem") >"$dest/$stem.sha256" || die "checksum failed"
  for part in "$enc.part."*; do
    cp "$part" "$dest/" || die "copying $part failed"
    parts+=("$(basename "$part")")
  done
  cat >"$dest/$(backup_set "$set" offsite_latest)" <<LATEST || die "writing the LATEST pointer failed"
format=chunked-v1
file=$stem
checksum=$stem.sha256
parts=$(
    IFS=,
    echo "${parts[*]}"
  )
timestamp=$stamp_iso
host=$(host_short)
source=$label
LATEST
  _offsite_rotate "$set" "$dest"
  _offsite_publish "$branch" "chore(backup): $(host_short) $set $stamp"

  echo "offsite_backup=ok"
  echo "set=$set"
  echo "branch=$branch"
  echo "file=$stem"
  echo "parts=${#parts[@]}"
  echo "timestamp=$stamp_iso"
  echo "source=$label"
}

offsite_put() {
  local set="$1" src="$2" label="${3:-}"
  _offsite_check_set "$set"
  [[ -d "$src" ]] || die "offsite_put: not a directory: $src"
  _offsite_require_passphrase
  require_cmds gpg tar git sha256sum split
  with_lock offsite _offsite_put_locked "$set" "$src" "${label:-$(basename "$src")}"
}

# Runs inside with_lock's subshell (see _offsite_put_locked).
_offsite_fetch_locked() {
  local set="$1" dest="$2"
  local branch dir latest pointer file checksum parts_csv merged part expected actual
  local -a parts=()
  branch="$(backup_set "$set" offsite_branch)"
  _offsite_sync "$branch" read
  dir="$(_offsite_repo_dir)/$(backup_set "$set" offsite_dir)"
  latest="$dir/$(backup_set "$set" offsite_latest)"
  [[ -f "$latest" ]] || die "missing latest pointer: $latest (hostname changed? see docs/playbooks/restore-raspberrypi.md)"

  pointer="$(cat "$latest")"
  file="$(kv_get file "$pointer")"
  checksum="$(kv_get checksum "$pointer")"
  parts_csv="$(kv_get parts "$pointer")"
  [[ -n "$checksum" && -f "$dir/$checksum" ]] || die "missing checksum for latest $set copy in $dir"

  mkdir -p "$dest" || die "cannot create $dest"
  merged="$(mktemp "${TMPDIR:-/tmp}/pi-lab-offsite-XXXXXX")" || die "mktemp failed"
  # shellcheck disable=SC2064
  trap "rm -f '$merged' '$merged.tar.gz'" EXIT

  if [[ -n "$parts_csv" ]]; then
    IFS=',' read -r -a parts <<<"$parts_csv"
    : >"$merged"
    for part in "${parts[@]}"; do
      [[ -f "$dir/$part" ]] || die "missing chunk: $dir/$part"
      cat "$dir/$part" >>"$merged" || die "reading $part failed"
    done
  else
    # Pre-chunking copies: a single encrypted file named by file=.
    [[ -n "$file" && -f "$dir/$file" ]] || die "latest $set pointer names no parts and no file"
    cp "$dir/$file" "$merged" || die "reading $file failed"
  fi

  expected="$(awk '{print $1}' "$dir/$checksum")"
  actual="$(sha256sum "$merged" | awk '{print $1}')"
  [[ -n "$expected" && "$expected" == "$actual" ]] || die "checksum mismatch for latest $set copy"

  _offsite_gpg --decrypt --output "$merged.tar.gz" "$merged" ||
    die "decryption failed (wrong PI_LAB_BACKUP_PASSPHRASE?)"
  tar -xzf "$merged.tar.gz" -C "$dest" || die "extracting the $set copy failed"

  echo "set=$set"
  echo "branch=$branch"
  echo "file=${file:-${parts[0]:-unknown}}"
  echo "timestamp=$(kv_get timestamp "$pointer")"
  # source_snapshot: the field's name in copies made before the offsite module
  echo "source=$(kv_get source "$pointer")$(kv_get source_snapshot "$pointer")"
  echo "checksum=ok"
}

offsite_fetch_latest() {
  local set="$1" dest="$2"
  _offsite_check_set "$set"
  _offsite_require_passphrase
  require_cmds gpg tar git sha256sum
  with_lock offsite _offsite_fetch_locked "$set" "$dest"
}

offsite_latest_field() {
  local set="$1" field="$2" path pointer
  _offsite_check_set "$set"
  path="$(backup_set "$set" offsite_dir)/$(backup_set "$set" offsite_latest)"
  # From the set's own branch as last fetched, whatever the clone has checked out.
  pointer="$(git -C "$(_offsite_repo_dir)" show "refs/remotes/origin/$(backup_set "$set" offsite_branch):$path" 2>/dev/null)" ||
    return 0
  kv_get "$field" "$pointer"
}
