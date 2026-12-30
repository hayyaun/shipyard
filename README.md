# Shipyard — Dwork workspace integration

Independent Noctalia fork of Ishan0121’s MIT-licensed Docker and Podman Shipyard 1.2.0. Upstream provenance is recorded in `UPSTREAM.md`. This is a working reference implementation of the optional [Dwork plugin IPC v1 contract](https://github.com/hayyaun/dwork/tree/main/integrations/noctalia/dwork).

## Architecture

Shipyard → Noctalia IPC v1 → standalone Dwork plugin → Dwork CLI.

Shipyard does not execute Dwork or Python, resolve CLI paths, own an operation runner, or duplicate lifecycle policy. The standalone plugin handles all of that, including confirmation, ownership and shared operation state. Install and enable `hayyaun/dwork` in Noctalia 5.8+ and turn on **External plugin integration** in its settings. This is off by default; only enable it for trusted local plugins. Without the plugin or opt-in, stock Shipyard remains usable; a Workspaces tab explains how to enable it. Docker mode only.

The Workspaces implementation embeds the [reference Luau client](https://github.com/hayyaun/dwork/blob/main/integrations/noctalia/dwork/examples/client.luau) with explicit panel tick opt-in while requests are outstanding. Calls use correlated one-shot JSON replies, a bounded deadline, and no idle IPC polling.

## Workspaces

- Cached inventory appears immediately; live status and optional CPU/RAM metrics arrive separately. Host services, workspace artwork, lock status and owned-container counts are preserved.
- Start activates only the selected workspace. Switch deliberately stops other eligible registered workspaces. Stop affects one registration without removing containers, networks or volumes. Temporary lock/unlock preserves configuration/keep protections.
- Start and Switch relay Dwork's live plan and exact prompt IDs. An unanswered prompt is never treated as consent; uncertain or lost responses trigger a status check, never an automatic retry of a mutation. Closing and reopening the panel can recover the same shared operation.
- Scan discovers candidates read-only; Add registers only the selected path. Adding the last candidate returns to the list. No workloads start on discovery.
- Original Stacks, Containers, Images, Infrastructure and Podman Pods retain upstream implementation. Container resources exclude native host services.

## Local development and tests

```sh
noctalia msg panel-open hayyaun/shipyard:manager
noctalia msg panel-open hayyaun/shipyard:manager sample
noctalia plugins lint ./shipyard
python3 -B -m unittest discover -s tests -v
```

The sample uses synthetic data and disables every mutation. Tests exercise capability negotiation, optional availability, reference transport, operation status and confirmations, registered-workspace selection and scan behavior without changing real workspaces. The standalone plugin is responsible for testing its CLI and runtime bridge.
