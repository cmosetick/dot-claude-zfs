# dot-claude-zfs  

**WHAT:** Production Ready ~/.claude directory on your ZFS  

`zsh` script and `systemd` tooling to productionize Claude Code on your existing ZFS setup, so critical history 
never gets fully deleted, purged or pruned by inconsistent retention behavior in Claude Code. 
You are left with restore points, and a read-only view of every snapshot.  

**SYNOPSIS:** Claude Code violates its own rules: its transcript cleanup does not follow the settings hierarchy it applies everywhere
else.  

`dot-claude-zfs` helps work around this.  

⭐ https://github.com/anthropics/claude-code/issues/59248 (seems to be the primary issue)  
https://github.com/anthropics/claude-code/issues/41458  
https://github.com/anthropics/claude-code/issues/62476  
https://github.com/anthropics/claude-code/issues/109897  
https://github.com/anthropics/claude-code/issues/113102  
https://github.com/anthropics/claude-code/issues/62272  
https://github.com/anthropics/claude-code/issues/86991  
https://github.com/anthropics/claude-code/issues/60368  
https://github.com/anthropics/claude-code/issues/78821  
https://github.com/anthropics/claude-code/issues/48334  
https://github.com/anthropics/claude-code/issues/69140  
https://github.com/anthropics/claude-code/issues/75419  
https://github.com/anthropics/claude-code/issues/61952  

---

**SOLUTION:** Put `~/.claude` on its own ZFS dataset with rotating snapshots, so Claude Code session transcripts can be restored after they are
deleted by claude code itself.  

## The problem  

Claude Code stores session transcripts in `~/.claude/projects/*/*.jsonl` and runs a cleanup sweep that deletes them by file age
(`cleanupPeriodDays`, default 30). Users have reported:  

- Transcripts deleted with no prompt, no warning and no trash or restore path.  
- Deletions that do not match the configured or documented retention.  
- User-wide and per-project retention settings that do not nest the way other Claude Code settings do.  

See the issue list in the synopsis above.  

Raising `cleanupPeriodDays` helps going forward, but cannot bring back what is already gone, and the reports above suggest the setting
alone is not reliable. Snapshots give an independent restore path.  

A future fix in Claude Code may make some of this unnecessary.  

## What you get  

| Snapshot | When | Kept |  
|----------|------|------|  
| `auto-hourly-*` | hourly, while awake | 24 |  
| `auto-daily-*` | first run each day | 14 |  
| `auto-weekly-*` | first run each ISO week | 8 |  
| `auto-monthly-*` | first run each month | 12 |  
| `auto-presleep-*` | before every suspend and shutdown/reboot | 14 |  
| `migrated-*` | once, at migration | never pruned |  

The `presleep` snapshot matters most: it captures state when the day's work is furthest along. Missed hourly runs during sleep collapse
into one catch-up run on wake, so 24 hourly snapshots usually span more than one calendar day. Snapshots only hold changed blocks;
transcripts are compressible text, so the cost is small.  

Snapshots you take by hand are never touched.  

## What it looks like  

Right after migration and the first timer run:  

```
$ zsh migrate-claude-dataset.zsh
Migrating /home/user/.claude -> zpool/home/user/dot-claude
sha256 verified: 2931 files
NAME                         MOUNTPOINT           USED  COMPRESS
zpool/home/user/dot-claude   /home/user/.claude   250M  on

$ zfs list -t snapshot -o name,used -d 1 zpool/home/user/dot-claude
NAME                                                      USED
zpool/home/user/dot-claude@migrated-2026-12-02_1008       236K
zpool/home/user/dot-claude@auto-hourly-2026-12-02_10      0B
zpool/home/user/dot-claude@auto-daily-2026-12-02          0B
zpool/home/user/dot-claude@auto-weekly-2026-W49           0B
zpool/home/user/dot-claude@auto-monthly-2026-12           0B
zpool/home/user/dot-claude@auto-presleep-2026-12-02_1011  0B
```  

`USED` is the space unique to each snapshot; it grows only as transcripts change or get deleted.  

## Requirements  

- Linux with OpenZFS, `$HOME` (or a parent) on a ZFS dataset  
- systemd, zsh, rsync, sudo  

No ZFS, but `$HOME` on Btrfs? See `btrfs/README.md` for a sibling setup using a Btrfs subvolume and read-only snapshots.  

## Install  

1. Close every Claude Code session (the script refuses to run otherwise).  
2. From a plain terminal:  
   ```
   zsh migrate-claude-dataset.zsh
   ```  
   It creates `<dataset at $HOME>/dot-claude` (override with `DS=pool/path`), copies with `rsync -aHAX` (keeps mtimes), verifies sha256
   of every file, swaps the mountpoint to `~/.claude` and takes a `migrated-*` snapshot. If anything fails after the swap starts, it
   prints the rollback command.  
3. Install the script and template units (once per system):  
   ```
   sudo install -m 755 dot-claude-snap.zsh /usr/local/sbin/
   sudo install -m 644 systemd/* /etc/systemd/system/
   sudo systemctl daemon-reload
   ```  
4. Enable them for your user (the instance name after `@` is the username):  
   ```
   sudo systemctl enable --now dot-claude-snap@$USER.timer dot-claude-snap-preshutdown@$USER.service
   sudo systemctl enable dot-claude-snap-presleep@$USER.service
   ```  
5. Verify:  
   ```
   sudo systemctl start dot-claude-snap@$USER.service
   zfs list -t snapshot -d 1 <dataset>
   ```  
6. Once happy, remove `~/.claude.pre-zfs`. If the parent dataset has snapshots, the space is freed only when those rotate out.  

## Multiple users  

Each user runs `migrate-claude-dataset.zsh` as themselves, then an admin repeats step 4 with their username, e.g.
`dot-claude-snap@alice.timer`. Every user gets independent units, snapshots and logs (`systemctl status dot-claude-snap@alice`).  

Snapshots are only taken while the user is logged in (`loginctl` state `active`, `online` or `closing`) or has a `claude` process
running (covers SSH, tmux and lingering sessions). Otherwise the run is skipped, so a logged-out user's hourly slots are not filled
with identical snapshots that push out the useful ones.  

The dataset defaults to `<dataset mounted at the user's home>/dot-claude`. That default only applies when each home is its own
dataset; if homes are plain directories inside one shared dataset, both scripts refuse to guess (every user would map to the same
`<shared>/dot-claude`). In that case pass `DS=` to the migration script and set the same `DS=` in the user's config file.  

To override the dataset or retention, create `/etc/dot-claude-zfs/<user>.conf` (root-owned), e.g.:  

```
DS=zpool/home/alice/dot-claude
KEEP_HOURLY=48
```  

Available keys: `DS`, `KEEP_HOURLY`, `KEEP_DAILY`, `KEEP_WEEKLY`, `KEEP_MONTHLY`, `KEEP_PRESLEEP`.  

## Restore  

Every snapshot is browsable read-only under `~/.claude/.zfs/snapshot/<name>/`. The `.zfs` directory is hidden even from `ls -a`, but
`cd` and `ls` into it by path work:  

```
ls ~/.claude/.zfs/snapshot/
ls -lt ~/.claude/.zfs/snapshot/auto-presleep-2026-12-02_1011/projects/<project>/
```  

Read a chat transcript straight from a snapshot (one JSON object per line; `-S` stops long lines from wrapping, `jq` pretty-prints):  

```
less -S ~/.claude/.zfs/snapshot/auto-presleep-2026-12-02_1011/projects/<project>/<session>.jsonl
jq . ~/.claude/.zfs/snapshot/auto-presleep-2026-12-02_1011/projects/<project>/<session>.jsonl | less
```  

Copy back what you need, keeping mtimes:  

```
cp -a ~/.claude/.zfs/snapshot/auto-presleep-2026-12-02_1011/projects/<project>/<session>.jsonl \
      ~/.claude/projects/<project>/
```  

Avoid `zfs rollback` on a live dataset unless you want to discard everything newer.  

## Off-host backups  

The new dataset is a child of your home dataset. Incremental `zfs send -i` of the parent does **not** include it; send it separately
(first send must be a full send).  

## Useful to watch  

`~/.claude/.last-cleanup` holds the UTC timestamp of the last cleanup sweep. If it advances and transcripts younger than
`cleanupPeriodDays` disappear, that is evidence of the retention bug, and the snapshots have copies.  

## Tests  

- `tests/containers/`: privileged podman test with a throwaway file-backed pool (`<pool>/home/alice`, `<pool>/home/bob`, plus a
  shared-home user). Covers migration, pruning, logged-in vs skipped users. Default image Ubuntu 24.04; set `IMAGE=` for others.  
- `tests/vm/`: Ubuntu 26.04 libvirt VM on thin ZVOLs. Adds what containers cannot: systemd running the units, a real logind
  session, real suspend/resume and reboot. See `tests/vm/README.md`.  

Limitations: the tests do not install Claude Code; they use a placeholder transcript and a stand-in for a logged-in user. Neither
test reproduces Claude Code's own cleanup sweep. The bugs in Claude Code are already widely documented. (see above)  
The container test shares the host kernel's ZFS module, so it refuses to run when the image's ZFS userland differs (major.minor)
unless `FORCE=1`.  

## Uninstall  

```
# per user
sudo systemctl disable --now dot-claude-snap@alice.timer dot-claude-snap-preshutdown@alice.service \
    dot-claude-snap-presleep@alice.service
sudo rm -f /etc/dot-claude-zfs/alice.conf

# once no users are left
sudo rm /etc/systemd/system/dot-claude-snap*@.* /usr/local/sbin/dot-claude-snap.zsh
sudo systemctl daemon-reload
```  

Disabling `preshutdown@` stops it, which takes one last `presleep` snapshot. The dataset and its snapshots are left in place.  

### Tags  

- zpool
- zfs
- claude code
- `claude`
- home-directory
