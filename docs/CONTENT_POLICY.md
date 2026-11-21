# Content policy

System ROMs supplied by the user are external-only inputs. Do not add their
bytes to Git or source archives. Private local delivery packages may copy the
validated files into `sd/multitini/cores/<core>/roms/` from an explicit private
ROM collection. Record every input and output hash and any conversion. No games
or operating-system disks are included by the boot-ROM collection step.
Use `--public-release` with the core package scripts for a distributable bundle.
It includes setup instructions in each core's ROM directory and the source-built
IIgs SmartPort ROM when the IIgs core is selected.

Amiga SD data is ROM-free, including private delivery packages. Its `roms/`
directory contains only `readme.txt`; the user supplies a legally obtained
Kickstart image separately as `kick.rom` for the A600 or `kick-a1200.rom` for the
A1200 in `multitini/cores/amiga/roms/` on SD.
Private ROM test inputs remain outside the distributable data and source archives.

The earlier owner-directed C64 inclusion decision is retired as of 2026-10-15.
Historical hashes, credits and hardware acceptance remain in
`provenance/c64_roms.json`, `provenance/current_release.json` and
`licenses/files.csv`; those records do not grant a new redistribution license.
The original C64 ROM bytes and fast derivatives are no longer source inputs.

The pinned MIT SameBoy bootstrap, its deterministic memory representation, and
the licensed overlay font remain redistributable source-built assets. The IIgs
HDD bootstrap is built from its GPL source. Keep their exact licenses and
provenance. These open assets are distinct from user-supplied system ROMs.
For public releases, publish their notices and exact corresponding sources in
the required [source and evidence companion](../MULTITINI_ONE_PLAN.md#build-package-and-validation).

ROM preparation, fast-ROM patching and simulator tools read the private
`MULTITINI_ROM_SOURCE` collection (or explicit file arguments). Generated
private outputs stay under `build/`. `scripts/check_repo.py` rejects source
ROM binaries; there is no C64 ROM inclusion exception.
