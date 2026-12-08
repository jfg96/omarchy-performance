# Changelog

## Unreleased

- Sample without starting a process while the panel is closed. The shell reads
  `/proc`, the CPU temperature sensor and the root disk's counters itself, and
  runs the collector once a minute instead of every 8 seconds. Processes are
  read only by the full collector.
- Show the page cache and swap in use under memory, and the 1-, 5- and
  15-minute load averages under CPU. A machine without swap says **None**.
- Chart the last minute of CPU usage. The history is kept while the panel is
  closed too, so it opens on a full minute, and every monitor shows the same.
- List applications instead of single processes. Processes with the same name
  add up, so a browser's tabs or an app's helpers fill one row that says how
  many it stands for, with the app's name and icon when it has a desktop entry.
- Declare the settings so Omarchy's bar editor shows them: sort order, how many
  applications to list (3 to 10) and whether to add up processes by name.
- Collect once per session instead of once per monitor. Every bar shares the
  same readings, the `oma.performance` IPC target is registered once, and the
  faster sampling continues while a panel is open on any monitor.
- Align the panel with Omarchy's own panels. Refresh and the full activity
  monitor are icons in the header, as the network panel shows its quick
  actions, replacing the button at the bottom. Readings are flat sections
  instead of bordered cards, each with a bar and its details as dimmed labels
  with values at the far end, as the power panel shows them. The CPU section
  adds the logical CPU count.
- Draw warnings in the theme's warning colour and keep the urgent colour for
  critical readings. A hot CPU or GPU is marked on its temperature instead of
  on its load.

## 1.1.6

- Switch to the neighbouring bar panel with Tab, like Omarchy's own panels.
- Follow Omarchy's animation setting and its motion guidance in the panel.
- Ignore Enter and Space until the keyboard cursor is visible, so a key meant for
  another window no longer changes the sort or opens btop as the panel opens.

## 1.1.5

- Qualify the palette as `Commons.Color`. Qt 6.12's `QtQuick` adds its own
  `Color` singleton, which shadowed Omarchy's and left the accent undefined on
  selected and hovered rows.

## 1.1.4

- Show a powered-down dedicated GPU as sleeping instead of waking it. Opening the
  panel no longer waits seconds for NVIDIA or loses the other GPUs to a timeout.
- Name GPUs from the PCI ID database instead of `lspci`, which also woke them.

## 1.1.3

- Render GPU device telemetry independently of DRM activity scans and failures.
- Warm up visible client activity with one additional sample after 400 ms.
- Show pending activity without inventing idle usage; stop warm-up when closed.
- Avoid redundant NVIDIA name lookup and parsing non-DRM fdinfo fields.

## 1.1.2

- Refresh processes independently of GPU telemetry and bound GPU reads.
- Hide stale process rows and report GPU freshness separately from system data.

## 1.1.1

- Show used and total root filesystem capacity beneath the storage percentage.

## 1.1.0

- Detect multiple NVIDIA, AMD and Intel GPUs, with device metrics or visible
  client activity where the kernel and driver expose them.
- Present GPUs in a compact adaptive grid with concise names, stable ordering
  and clear labels for direct versus visible-client activity.
- Preserve DRM counter high-water marks and reject implausible activity jumps.
- Show collector failures and identify readings that have stopped updating.
- Add model and collector checks, plus ShellCheck in Linux CI.
- Document sampling, unavailable sensors and basic troubleshooting.
- Make the full activity monitor action optional when `btop` is absent.

## 1.0.0

- Initial public release.
- Adaptive lightweight/full telemetry sampling.
- CPU, memory, temperature, storage, optional NVIDIA GPU telemetry and process view.
