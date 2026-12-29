# Upstream provenance

- Repository: https://github.com/noctalia-dev/community-plugins
- Directory: `shipyard/`
- Upstream revision: [a554dbed342d9d43393b7e05a601cca482225a9a](https://github.com/noctalia-dev/community-plugins/commit/a554dbed342d9d43393b7e05a601cca482225a9a)
- Upstream plugin: `ishan0121/shipyard`, version 1.2.0, plugin API 43
- Original author: Ishan0121; MIT license preserved verbatim in `shipyard/LICENSE`.
- Local plugin ID: `hayyaun/shipyard`

The starting files were matched byte-for-byte against the installed plugin and extracted from the already cached Git revision. The local ID, manifest display name/author, IPC routes and README attribution were adjusted; operational logic is unchanged.

When refreshing upstream, compare only its `shipyard/` directory to this base, preserve attribution and keep local changes to the workspace integration separate. Do not update the app-managed materialized plugin cache. The separate ID isolates plugin settings/routing, not the underlying container daemon. During the initial preview the fork was disabled/panel-only. After isolated tests, the original daemon was disabled and the full local fork enabled; avoid enabling both simultaneously.

## Original file SHA-256

```text
3b5261c36f96703073c41ff50d5f47c4cd5b902c7eff67d66a60cf08a275546c  shipyard/LICENSE
fe3deeed19612eff542da904b06532d0ddca644e093e836ed4edc8aee1e07eb6  shipyard/README.md
1d226cf54fac213dff84d0c458c628f37368e2e9a63e49ced9da997eb2ff62d5  shipyard/panel.luau
928d500604076afc9c7d91d9b512362c7dd4c6d8e55fd0890955c32a99aa1d3f  shipyard/plugin.toml
77979c19f383b308160eb8fabd4ca65b97403954e4cf26f2367509f894874b2a  shipyard/service.luau
e6dbd2d8132fbedb2d2adbd94eeca4b3c6cd64e6f40338fdacf9fb1987c44a16  shipyard/shortcut.luau
9bf338b5eb6a4ccedece5c5d3e32d19792062b45f994c62107b27e7f6a92c7db  shipyard/thumbnail.webp
8fe7778ebe2c083ccd78737974be285ca6a504e498c3cec4e877b26d52a31fa1  shipyard/translations/en.json
6b9bd68c927692a32921d9259eb2793aeb040739e8510b71029ddaa96b321dda  shipyard/translations/zh-Hans.json
2f3a0e970d8e5bcde2ef579e72429f39b9ae3bd1b5852ea1301a385d78c189f2  shipyard/widget.luau
```
