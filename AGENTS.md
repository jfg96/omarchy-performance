# Repository guidance

These instructions apply to this repository. Keep changes small, preserve
existing user settings, and check the current branch and diff before editing.
Read `README.md` for supported behavior and `.github/workflows/ci.yml` for the
automated checks.

## Project layout

- `manifest.json` declares a `service` entry point, `Service.qml`, and a
  `bar-widget` entry point, `Panel.qml`, under the stable ID `oma.performance`.
  Omarchy manages installation, updates, settings and removal.
- `Service.qml` is loaded once per shell session. It owns the collector
  processes, independent system and GPU sample timing, the samples, and the
  `oma.performance` IPC target, whose calls it hands back to the shell.
- `Panel.qml` is built once per monitor. It is a view onto the service plus its
  own cursor, sort order and popup; it must not start collectors, sample timers
  or register the IPC target. Each widget reports its popup with `viewOpened` /
  `viewClosed`, and the service counts open views: closing one monitor's popup
  must not stop sampling that another open popup needs.
- `Model.js` parses collector records and calculates rates, health and display
  values. It is a QML library; Node tests evaluate the same source after
  removing the QML-only `.pragma library` directive.
- `collect.sh` reads CPU, memory, root storage and processes from Linux
  interfaces. It must not wait for GPU collection. Its `PATHS` record names the
  temperature input and block `stat` file it read: between its once-a-minute
  runs, a closed panel builds the same `SYSTEM` and `DISK` records with
  `Model.lightSample` from `FileView` reads, without a subprocess. Keep the two
  producers in sync.
- `collect-gpu.sh` discovers PCI DRM cards, reads driver telemetry and emits
  `GPU_SCAN` and `GPU2` records. `collect-gpu-activity.sh` emits
  `GPU_ACTIVITY` and `GPUCLIENT` records independently. The model derives client
  activity from consecutive activity samples. It runs separately, with a timeout, only while
  the panel is open. Keep producers and the parser in sync when changing this
  tab-separated protocol.

## Metric correctness

- A missing, unreadable or unsupported metric is unavailable, not zero. Keep
  partial GPU records visible and label their missing fields accurately.
- Never wake a runtime-suspended GPU (`power/runtime_status` is `suspended`):
  `nvidia-smi`, `lspci`, config space and most driver attributes power it up,
  which blocks in the kernel for seconds and ignores timeouts and `SIGKILL`.
  Report it as asleep from sysfs instead.
- NVIDIA uses `nvidia-smi`; AMD uses `amdgpu` sysfs values. Intel and other GPUs
  may only expose readable DRM client busy counters. The card labels this as
  visible app activity: its percentage is the busiest observed engine across
  visible clients, not device-wide utilization.
  Deduplicate shared DRM descriptors by device and client ID.
- Keep GPU identities stable across samples and cards. A card can have no
  temperature or dedicated VRAM, and a machine can have several GPUs.
- CPU, process, disk-rate and DRM-client activity calculations need two valid
  samples. Handle new processes/clients, reused PIDs and reset counters without
  inventing a spike. Do not present an old sample as live after collection
  fails or stalls.
- Preserve cheap closed-panel polling. Hide stale process rows rather than
  presenting exited processes as live. Avoid new mandatory packages, root
  privileges or long-running commands in the 1.5-second system path.

## Validation and handoff

Choose tests for the changed behavior. For runtime changes, run from the
repository root:

```sh
bash -n collect.sh collect-gpu.sh collect-gpu-activity.sh
shellcheck collect.sh collect-gpu.sh collect-gpu-activity.sh
node tests/model.test.js
node tests/collector.test.js
node tests/gpu.test.js
node tests/gpu-lifecycle.test.js
node tests/service.test.js
node tests/panel.test.js
qmllint Service.qml Panel.qml
git diff --check
```

`tests/model.test.js` exercises calculations with fixed samples;
`tests/gpu.test.js` uses fake DRM, procfs and NVIDIA sources;
`tests/collector.test.js` reads the host's Linux interfaces;
`tests/service.test.js` checks that collection, timers and IPC stay in the
service and evaluates the per-monitor view counting.
`tests/panel.test.js` checks the popup's Omarchy layout conventions and
evaluates its keyboard cursor order. CI runs the shell
and Node checks. `qmllint` checks syntax but cannot verify a live Omarchy UI.
For UI or collector lifecycle changes, also smoke-test in Quickshell when
available and say explicitly if that was not done. Do not claim AMD hardware,
other GPUs, or GPU access permissions were verified by fixture tests alone.

Update `README.md` when changing supported metrics, dependencies, sampling or
troubleshooting behavior. Keep `CHANGELOG.md` current for user-visible changes.
Before handoff, inspect the final diff and report the checks that actually ran
and any hardware or live-session behavior still unverified.
