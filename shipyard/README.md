# Docker & Podman Shipyard — local fork

Derived from Ishan0121’s MIT-licensed Shipyard. See the repository-level `UPSTREAM.md` for the exact upstream revision. This fork adds Dwork-managed Workspaces alongside the original Docker/Podman tools.

A unified, zero-clutter Docker and Podman manager for Wayland. It bridges the gap between atomic container management and directory-based Docker Compose workflows, strictly inheriting all visual styling and design tokens from the Noctalia desktop environment.

## Plugin

| Field | Value |
| --- | --- |
| ID | `hayyaun/shipyard` |
| Entries | Bar widget: `shipyard`; panel: `manager`; service: `daemon`; shortcut: `toggle` |

## Requirements

Install `docker` or `podman` on `PATH`. The original tabs do not require Dwork or Python. The optional Workspaces tab is Docker-only and needs `python3` and `dwork` [version 0.7.0](https://github.com/hayyaun/dwork/releases/tag/v0.7.0) or newer (including a user-local `~/.local/bin/dwork`). The manifest declares these commands for transparency; runtime checks prevent incompatible operations without disabling the original tabs. For compose stack discovery and control, ensure `docker compose` or `podman compose` is installed. `setsid` (from `util-linux`) is used for process group management during long-running tasks.

## Workspaces

The Workspaces tab uses the Dwork CLI for its ownership and confirmation rules. Start leaves other projects running; Switch is deliberate; Stop targets one workspace. Scan discovers candidates read-only and Add explicitly registers one directory. The inventory arrives first, while container-only resource usage refreshes separately. See the [integration guide](../README.md).

### Workspaces runtime and permissions

Workspaces uses the installed CLI for `--version`, `list --json` (optional `--metrics` separately), and `scan --json`. The Python helper executes expressly selected operations (`up`/`switch` with `--confirm-plan`, `down`, `lock`, `unlock`, or `scan --add PATH`) and relays the CLI’s exact confirmation prompts. No software is downloaded or installed by this integration; it makes no direct network requests. Dwork uses the configured local Docker engine and may perform configured loopback health checks and launch project-owned tasks. The optional source entry is explicitly configured by the user.

The panel caches workspace snapshots in Noctalia state. The Python helper uses a private, user-owned runtime directory under `$XDG_RUNTIME_DIR` (`hayyaun-shipyard-dwork`) for an operation lock, state, prompt/reply JSON and output logs. No new daemon persists or polls in the background when idle. Dwork owns its normal registry and any selected workspace lifecycle changes; stock Shipyard operations are unchanged.

## Usage

Open the Shipyard management panel with:

```sh
noctalia msg panel-toggle hayyaun/shipyard:manager
```

### Features

- **Persistent Header:** Seamless toggle switch between Docker and Podman, with live daemon-wide CPU and RAM aggregation.
- **Stacks Tab (Compose Director):** Scans configured directories for `docker-compose.yml` or `compose.yaml`. Provides `Up` and `Down` controls alongside a **Deploy & Eject** action that starts a stack and switches directly to the Containers view for atomic container inspection and management.
- **Containers Tab (Atomic View):** Live event-stream-driven container inspection. Displays live CPU and memory usage, status badges, and inline Start, Stop, Restart, and Remove buttons.
- **Images Tab (Asset Manager):** Lists downloaded images with tags, size, and container reference count, with a one-click **Prune Unused Images** action.
- **Infrastructure Tab (Volumes & Networks):** Split view for volumes and networks, highlighting unattached orphans for quick deletion.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `daemon_type` | `select` | `"docker"` | Active container engine (`"docker"` or `"podman"`). |
| `compose_scan_dirs` | `string_list` | `["~/docker", "~/Projects", "~/Labs", "~/compose"]` | Directories scanned recursively for Compose files. |
| `dwork_source_entry` | `string` | `""` | Optional trusted local CLI source entry; only used if the installed CLI is absent. |
| `refresh_interval` | `int` | `3` | Interval in seconds for live container CPU and memory stats while panel is viewed. |
| `confirm_destructive` | `bool` | `true` | Whether to confirm before removing containers, volumes, networks, or pruning images. |
| `show_stats` | `bool` | `true` | Bar widget setting: Display live CPU and RAM percentages directly in the status bar. |
| `glyph` | `glyph` | `"ship"` | Bar widget setting: Icon displayed on the top bar. |

## IPC

Refresh state snapshot or switch daemons externally:

```sh
noctalia msg plugin hayyaun/shipyard:daemon all refresh
noctalia msg plugin hayyaun/shipyard:daemon all toggle_daemon
```

## Notes

- Runtimes run asynchronously using `noctalia.runAsync` to ensure no blocking operations occur on the compositor thread.
- Decoded rows are batched per Luau tick to maintain 60 FPS compositor smoothness.
- Panel and daemon strings are resolved through `noctalia.tr`, so the panel UI, notifications, and task progress follow the shell language. Translations ship in `translations/`. Adding a locale means copying `en.json` and translating its values; keys missing from a locale fall back to English.
