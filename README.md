# drivekit

A free disk toolkit for the Mac (and a check/repair/format/recover toolkit on
Linux — see below). Run it as `drivekit` or the short alias `dk`.

Mount **NTFS (read/write)** and **ext2/3/4** external drives, verify/repair/format
disks, and **recover deleted or lost data**, all with free open-source engines.

Verified on macOS 15 (Sequoia), July 2026.

Everything mounts under `/Volumes` like a normal disk, so drives show up
**in Finder** (and to every app) — the tool is only the on/off switch, not a
gateway you browse files through.

## What it does

| Task | dk | How |
|---|---|---|
| NTFS read/write | ✅ `dk mount` | ntfs-3g |
| Auto-mount r/w on plug-in | ✅ `dk automount enable` | root LaunchDaemon + ntfs-3g |
| Read-only mode | ✅ `dk mount --ro` | native driver |
| Verify / repair | ✅ `dk check` / `repair` | ntfsfix, e2fsck |
| Format NTFS / ext4 / exFAT / FAT32 | ✅ `dk format` | mkntfs, mke2fs, diskutil |
| Volume label editing | ✅ `dk label` | ntfslabel, e2label |
| Volume info | ✅ `dk info` | ntfsinfo, dumpe2fs |
| ext2/3/4 read | ✅ `dk mount` | ext4fuse (read-only, no VM) |
| **ext4 write** | ✅ `dk mount --rw` | anylinuxfs (Linux VM, Apple Silicon — see below) |
| Menu-bar GUI | ❌ CLI by design | — |
| Boot from NTFS / startup disk | ❌ | needs a proprietary boot-time kext |
| Deep NTFS repair (chkdsk-level) | ⚠️ partial | only Windows chkdsk can; `repair` fixes journal/dirty flag & schedules chkdsk |

Bonus tools installed with the stack (CLI): `ntfsclone` (backup/clone),
`ntfsresize`, `ntfsundelete` (recover deleted files), `resize2fs`, `tune2fs`.

## Install

```sh
./install.sh         # links `dk` onto your PATH + installs the driver stack
```

Then one manual step (once): approve **macFUSE** when macOS asks
(System Settings → Privacy & Security), or for kext-free manual mounts enable it under
General → Login Items & Extensions → **File System Extensions**.

## Use

```sh
dk list                  # what's plugged in
dk mount                 # mount everything (NTFS read-write; ext read-only)
dk mount --ro disk4      # read-only session
dk mount --rw disk4s1    # ext read-write via a Linux VM (Apple Silicon)
dk unmount               # then unplug — only after "Safe to unplug"
dk automount enable      # NTFS auto-mounts read-write on plug-in
dk check disk4s1         # verify filesystem (no changes)
dk repair disk4s1        # fix dirty NTFS volume / full ext fsck
dk label disk4s1 BACKUP  # rename volume
dk format disk4 ntfs "My Disk"   # DESTRUCTIVE — asks for confirmation
dk info disk4s1          # detailed filesystem info
```

`mount`, `unmount`, etc. accept `diskX` (whole disk) or `diskXsY` (one
partition). Destructive commands require typed confirmation (`--yes` to skip
in scripts). Most commands use `sudo` and will ask for your password.

## Linux

On Linux the kernel mounts and writes ext/ntfs/exfat natively, so dk does not
provide `mount` / `unmount` / `automount` there (use `mount` and `umount`).
dk gives you the rest of the toolkit: `check`, `repair`, `label`, `format`,
`info`, `health`, `clone`, `partition`, and `recover`, with the same
safe-unmount, confirmation, and write-onto-source guards as on macOS.

Device ids are the Linux names (`sdb1`, `nvme0n1p2`, `mmcblk0p1`); a leading
`/dev/` is accepted. `dk setup` installs the stack with your package manager
(apt/dnf/pacman/zypper): e2fsprogs, ntfs-3g, exfatprogs, dosfstools,
util-linux, gptfdisk, smartmontools, ddrescue. `dk doctor` reports it.

```sh
dk list                  # removable disks and partitions (lsblk-backed)
dk repair /dev/sdb1      # full fsck (ext/ntfs/exfat), after a safe unmount
dk format sdb ext4 DATA  # GPT + mkfs, typed confirmation
dk health sdb            # SMART verdict
dk recover scan /dev/sdb1
```

Internal disks are refused unless you set `EXTDISK_ALLOW_INTERNAL=1`. To try
dk on a disk image instead of a real stick, attach it as a loop device (loop
devices count as internal):

```sh
truncate -s 1G scratch.img
sudo losetup -fP --show scratch.img     # prints /dev/loop0
EXTDISK_ALLOW_INTERNAL=1 dk format loop0 ext4 TEST
EXTDISK_ALLOW_INTERNAL=1 dk check loop0p1
sudo losetup -d /dev/loop0
```

## Drive tools

```sh
dk health disk4               # SMART check — is this drive failing? (works on internal too)
dk benchmark disk4            # sequential read speed (add --write to also test writes)
dk clone disk4 -o ~/disk.img  # image a disk/partition (or: dk clone disk4 -o disk5 to another disk)
dk partition list disk4       # show the partition layout
dk partition shrink disk4s1 200G   # shrink a partition (DANGEROUS — see below)
dk partition grow disk4s1     # grow into free space right after it
dk partition create disk4 ext4 DATA   # new partition in free space
dk partition delete disk4s2   # remove a partition
```

**`health`** reads SMART data and gives a plain verdict — `OK`, `WARN` (e.g. cable
CRC errors, or an SSD past 90% wear), or `FAILING` (reallocated/pending/uncorrectable
sectors). If a USB enclosure blocks SMART it says so rather than guessing. A `FAILING`
verdict tells you to `dk clone` it immediately.

**`clone`** uses `ddrescue`, so it's resumable and safe on flaky drives. Disk-to-image
is non-destructive; disk-to-disk erases the target and asks first (with a size check).

**`partition` is the most dangerous command in the tool.** Resizing keeps your data,
but a crash or power loss mid-resize can lose the whole partition. It enforces:
external disks only, unmounts first, filesystem check must pass, prompts you to
`dk clone` a backup first, shows the exact sector changes, and requires typed
confirmation. It only grows into free space *immediately after* a partition (it won't
move or merge partitions — those are refused). ext resize is fully supported; NTFS
resize needs the ntfs stack installed. Validated on scratch images with checksums
proving data survives a shrink-and-grow round-trip.

## Data recovery (deleted files & formatted disks)

Built on proven open-source engines: **The Sleuth Kit** (metadata undelete),
**PhotoRec** (signature carving), and **GNU ddrescue** (imaging failing
drives). Works on macOS **and Linux**. Recovery pipelines were validated
end-to-end on scratch disk images with byte-for-byte checksum matches before shipping.

```sh
dk recover deps --install         # one-time: install the engines
dk recover scan  disk4s1          # list deleted files still recoverable by name
dk recover files disk4s1 -o ~/rescued   # recover them (keeps names/folders)
dk recover carve disk4s1 -o ~/rescued   # deep scan for formatted/damaged disks (names lost)
dk recover image /dev/disk4 -o ~/disk.img   # failing drive? image it FIRST, recover from the image
```

On Linux the source is a device like `sdb1` or `/dev/nvme0n1p2` (see `lsblk`);
on macOS it's `disk4s1` (see `dk list`) or any image file.

**Which command:** `scan`/`files` when a file was just deleted and the disk is
healthy (fast, restores names). `carve` when the disk was formatted, the
filesystem is damaged, or it's ext4 (whose deletes wipe the file's location
metadata — carving is the only real option; names are lost). `image` first,
always, if the drive is clicking or throwing I/O errors.

**Safety built in:** the source is only ever opened read-only; the tool refuses
to recover onto the same disk it's reading (that would overwrite what you're
saving); and it warns before scanning a mounted volume.

**Honest limits — read before spending hours:**
- **Stop using the affected disk immediately.** Every write can overwrite the
  data you want back.
- **Internal Mac SSD (APFS):** a deleted file is almost always *physically gone*
  within minutes (TRIM zeroes freed space) — no tool, free or $500, recovers it.
- **External USB SSDs, HDDs, USB sticks, SD cards:** macOS doesn't TRIM these, so
  recovery odds are **good** until the space is reused.
- **Quick format:** very recoverable (NTFS especially). **Full format** writes
  zeros — nothing survives.
- Carving recovers file *contents*, not names/folders, and produces some false
  positives you sort through.

## ext4 write support

macOS has **no native ext4 write driver**, so dk splits the two cases by engine:

- `dk mount <id>` reads ext with ext4fuse. A local mount, no VM.
- `dk mount --rw <id>` writes with [anylinuxfs](https://github.com/nohajc/anylinuxfs)
  (GPL-3) on Apple Silicon. It runs a small Linux microVM that mounts the
  partition with the real kernel ext4 driver and exports it to macOS over NFS on
  localhost, so the volume still shows up in Finder. The VM runs only while the
  write session is open. `dk setup` installs it on Apple Silicon; `dk doctor`
  reports it.

**Behavior change (0.5.0):** plain `dk mount` on an ext volume is now read-only.
Writing needs `--rw`. Previously a self-built `fuse2fs` made plain `dk mount`
read-write.

Trade-offs of a `--rw` session:

- One VM per mounted volume, about 256 MB RAM each.
- macOS sees the volume as a network (NFS) drive, so Spotlight and some apps
  (editing a file in place) behave differently.
- First run downloads an Alpine image into `~/.anylinuxfs/alpine`, so it needs
  network once.
- Apple Silicon only (libkrun).

Fallbacks if anylinuxfs is not installed: `dk mount --rw` uses a self-built
`fuse2fs` (from e2fsprogs against macFUSE) when present, after an automatic
`e2fsck`; it is flaky, so keep backups. Otherwise mount read-only and copy
files off. For regular cross-platform writing, `dk format diskX exfat`
(after copying data off) works natively on macOS, Windows, and Linux.

## Automount details

`dk automount enable` installs a root LaunchDaemon
(`/Library/LaunchDaemons/com.drivekit.automount.plist`) plus a root-owned copy
of the script at `/usr/local/libexec/drivekit-automountd`. It wakes on disk
events (`diskutil activity` used purely as a wake-up signal), re-reads
authoritative state from `diskutil info`, and mounts any unmounted NTFS
partition read-write. Log: `/var/log/drivekit-automount.log`. The daemon needs
the macFUSE **kext** backend (FSKit is per-user and unavailable to daemons).
`dk automount disable` removes everything.

The daemon runs as root, so it never runs tools from the Homebrew prefix, which
your user account can write to. `enable` copies `ntfs-3g`, `ntfsfix` and the
libraries they load into the root-owned `/usr/local/libexec/drivekit/`. Paths
built into those copies that point back into a user-writable folder (such as
ntfs-3g's plugin folder) are rewritten to a root-owned path that does not exist,
and `enable` stops if any remain. Before each mount the daemon refuses to run
anything unless every file there, every library the copies still load from
elsewhere (listed in `deps.list`), and every folder above them are root-owned
and writable only by root. After upgrading ntfs-3g or macFUSE, run
`dk automount enable` again to refresh those copies; until then the daemon logs
why it skipped the mount.

## Troubleshooting

- **Drive doesn't appear in `dk list` at all** → not a filesystem problem.
  Check cable/port and `system_profiler SPUSBDataType`. Spinning 2.5" HDDs can
  fail on low-power hubs — plug directly into the Mac.
- **"diskutil did not answer within 10s"** → the disk or its driver stopped
  responding (often a stalled read: weak power, a bad cable, or failing
  sectors). dk stops instead of hanging. Release the volume with
  `sudo umount -f '/Volumes/NAME'` (single quotes keep a `!` in the name
  literal), or unplug and replug. If it recurs, give the drive its own power,
  then image it before anything else: `dk recover image`.
- **NTFS volume won't mount, "dirty" errors** → unclean Windows shutdown/unplug:
  `dk repair diskXsY`, or plug into Windows once and eject properly.
- **"Journal needs recovery" on ext** → `dk repair diskXsY` (runs e2fsck).
- **NTFS mounts read-only by macOS before you run `dk mount`** — expected;
  the tool replaces Apple's read-only mount with a read-write one.
