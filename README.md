# Shipyard — Dwork workspace integration

Independent local Noctalia fork of Ishan0121’s MIT-licensed Docker and Podman Shipyard 1.2.0. Upstream provenance is recorded in `UPSTREAM.md`. Dwork remains the workspace and execution policy owner.

## Workspaces

- Native Workspaces tab with names, paths, registration/lock status, tracked tasks and exact owned-container counts. The list appears immediately from cached inventory and refreshes the fast status first. Optional CPU/RAM figures are sampled separately on open or refresh through `dwork list --json --metrics`; host task resources are not included.
- Start activates only the selected workspace; Switch deliberately stops other eligible registered workspaces. Stop affects one selected registration and does not remove its containers, networks or volumes. Temporary lock/unlock preserves configuration/keep protections.
- The GUI shows Dwork's newly computed plan and live confirmations directly in the panel. It never automatically answers prompts or opens a separate operation terminal. Actual configured project terminals still launch normally. Dwork 0.6.1 local checkout includes `--confirm-plan` for named Start/Switch and the optional `DWORK_FRONTEND_DIR` one-shot reply protocol. A private runtime session times out unanswered consent after 120 seconds. Closing the panel is not consent. The runner is short-lived, serialized and does not poll while idle.
- Scan uses `dwork scan --json` (read-only) over existing configured scan directories or an explicitly entered path. Add invokes `dwork scan --add PATH`, registering only that selected directory with direct ownership checks; cancel registers nothing.
- Original Stacks, Containers, Images, Infrastructure and Podman Pods retain upstream implementation. Only one Shipyard daemon is enabled; explicit stock Docker controls are distinct from managed Dwork operations.

## Local launch and tests

```sh
noctalia msg panel-open hayyaun/shipyard:manager
noctalia msg panel-open hayyaun/shipyard:manager scan
noctalia plugins lint ./shipyard
```

For the local development setup, the plugin is installed as path source `shipyard-dev`; the original community plugin remains available but disabled. `dwork` (on PATH or `~/.local/bin/dwork`) and Python 3 must be available; the optional `dwork_source_entry` setting points to a source checkout if the CLI is absent. Sample cards can be viewed using the explicit `sample` context; their action buttons are disabled.

Tests exercised isolated host-only workspaces, exact consent tokens, duplicate and stale reply rejection, rejection/approval, timed-out consent, selected scan registration, fake-Docker lifecycle regression tests, and native panel rendering.
