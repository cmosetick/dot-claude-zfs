# Btrfs variant (no ZFS)  

For homes on Btrfs without ZFS. `~/.claude` becomes its own Btrfs subvolume, with the same snapshot tags and retention as the ZFS
version (hourly 24, daily 14, weekly 8, monthly 12, presleep 14, `migrated-*` never pruned).  

Both variants can live on one machine: the Btrfs scripts refuse to run unless `~/.claude` is a Btrfs subvolume (or, for the
migration, a plain directory on Btrfs), so a `~/.claude` that is a ZFS dataset is never touched. Units, script names and the config
dir (`/etc/dot-claude-btrfs/`) are all separate from the ZFS ones.  

## Install  

1. Close every Claude Code session, then from a plain terminal:  
   ```
   zsh btrfs/migrate-claude-subvolume.zsh
   ```  
   It creates the subvolume as `~/.claude-new`, copies with `rsync -aHAX` (keeps mtimes), verifies sha256 of every file, swaps it
   into place with two renames and takes a read-only `migrated-*` snapshot in `~/.claude-snapshots/` (root-owned, 755).  
2. Install the script and units (once per system):  
   ```
   sudo install -m 755 btrfs/dot-claude-btrfs-snap.zsh /usr/local/sbin/
   sudo install -m 644 btrfs/systemd/* /etc/systemd/system/
   sudo systemctl daemon-reload
   ```  
3. Enable them per user:  
   ```
   sudo systemctl enable --now dot-claude-btrfs-snap@$USER.timer dot-claude-btrfs-snap-preshutdown@$USER.service
   sudo systemctl enable dot-claude-btrfs-snap-presleep@$USER.service
   ```  
4. Once happy, remove `~/.claude.pre-btrfs`.  

Optional `/etc/dot-claude-btrfs/<user>.conf`: `SUB`, `SNAPDIR`, `KEEP_HOURLY`, `KEEP_DAILY`, `KEEP_WEEKLY`, `KEEP_MONTHLY`,
`KEEP_PRESLEEP`. Users who are not logged in are skipped, as in the ZFS version.  

## Restore  

Snapshots are plain read-only directories; the user can read them but not delete them:  

```
ls ~/.claude-snapshots/
less -S ~/.claude-snapshots/auto-presleep-2026-12-02_1011/projects/<project>/<session>.jsonl
cp -a ~/.claude-snapshots/auto-presleep-2026-12-02_1011/projects/<project>/<session>.jsonl ~/.claude/projects/<project>/
```  

## Caveats  

- Btrfs snapshots do not recurse into nested subvolumes. Once `~/.claude` is a subvolume, snapshots of the parent (Timeshift,
  snapper or `btrfs subvolume snapshot` of `@home`) no longer include it. The same applies to `btrfs send` of the parent.  
- Snapshots live on the same filesystem; they protect against Claude Code deleting files, not against disk failure.  
- Only the scripts' safety checks and logic were tested (loop-file Btrfs in the Ubuntu 26.04 test VM), not the systemd units.  
