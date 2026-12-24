# Kernel CPU governor (Linux)

Pins the CPU for desktop input latency. Skipped on laptop/tablet chassis (types 8, 9, 10, 14, 30–32). systemd runs the pin, so to have it there as well, put `Environment=KICKSTART_CPU_GOVERNOR=force` under `[Service]` with `sudo systemctl edit` for both `kickstart-cpu-governor.service` and `kickstart-cpu-governor-reapply.service`, then restart the first one.

| Knob | What kickstart does |
|------|---------------------|
| Governor | `performance` on every cpufreq policy |
| Max freq | **Pre-boost only** — ACPI `nominal_freq` (AMD) or `base_frequency` (Intel). Turbo stays unreachable even though global `boost` stays `1` (so power-profiles-daemon can still write per-policy `boost`; `boost=0` makes those writes `EINVAL`) |
| Min freq | `amd_pstate_lowest_nonlinear_freq` when present, otherwise `cpuinfo_min_freq` |
| PPD | `powerprofilesctl set performance` |
| Watcher | `kickstart-cpu-governor.path` re-runs the pin when `/var/lib/power-profiles-daemon/state.ini` changes (sysfs has no inotify) |
| RTTIME | `/etc/systemd/user.conf.d/10-kickstart-rttime.conf` — `DefaultLimitRTTIME=200000`. rtkit refuses a realtime request from a client whose `RLIMIT_RTTIME` is infinity, and systemd's default *is* infinity, so this is what lets pipewire get RT at all. It also turns a runaway RT thread into `SIGXCPU`/`SIGKILL` instead of a pinned core. **Needs a reboot when `loginctl show-user $UID -p Linger` is `yes`, otherwise a new login.** |

No `DefaultLimitRTPRIO`. It is not needed — rtkit holds `CAP_SYS_NICE` and grants `SCHED_RR` regardless of the client's `RLIMIT_RTPRIO` — and it cannot work from `user.conf.d` anyway: the user manager inherits a hard limit of `0` from `user@.service` and cannot raise its own hard limit, so systemd clamps it. `systemctl --user show -p DefaultLimitRTPRIO` reports `95` while `/proc/<pid>/limits` still reads `0`. Setting it for real (from `/etc/systemd/system/user@.service.d/`) would grant every process in the session `SCHED_FIFO` up to 95 — above every threaded IRQ handler at FIFO 50 — for no benefit.

A handmade `/etc/systemd/system/cpu-freq-cap.service`, if present, is disabled (not deleted). Uninstall stops the units, puts back the governor, frequency range, boost and PPD profile recorded before the first pin, removes the RTTIME drop-in, and prints how to re-enable your `cpu-freq-cap.service`.
