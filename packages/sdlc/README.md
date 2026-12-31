# sdlc tooling

The stdlib-only `sdlc` state ledger CLI and checker. `state/hooks/` holds the
pre-commit gate installer for state checkouts; agent skills live in
`modules/agents/files/skills/`.

The package is built by Nix from `packages/sdlc/package.nix` and installed into
Home Manager (`tools.nix`):

```sh
sdlc --help
```

State checkouts name the tool directory in `flow.toml`:

```toml
[repos]
tool = "../homelab-nix/packages/sdlc/src/homelab/sdlc"
```

Install the gate into a state checkout once with:

```sh
sh packages/sdlc/state/hooks/install.sh /path/to/state
```
