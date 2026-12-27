# VO SkyNet Client

This repo contains the core SkyNet plugin for Vendetta Online. It will
connect to the SkyNet server and provide a Lua API and game events.
It will not need RmlUi or IUP.

The optional RmlUi interface lives at
https://github.com/haxmeister/VO-Skynet-RmlUi.

## Current step: test our bundled libraries

This branch contains our TCP library and evaluates a port of Lunajson
1.2.4 that does not use metatables. It does not connect to any server
yet. The JSON library is still a candidate, not a production codec.

Install the plugin folder in VO's plugins folder as you would other
plugins. It must contain `main.lua`, `TCP/`, `JSON/` and `tests/`.
Restart VO or reload its interface.

In the VO console, type:

```text
/skynetjsontest
```

The probe prints the Lua version, whether the two libraries loaded,
and its JSON test results. Please send the output to the developer.
Policy warnings are expected: they report features of the parser that
SkyNet may need to guard against, not whether the module can load in VO.

On a machine with Lua, run from the root of the repo:

```sh
lua tests/run_json_probe.lua
```

Or use `texlua tests/run_json_probe.lua` if you have TeX Live. The command
`lua tests/mock_vo.lua` checks the plugin entry point with a fake VO API.
Read [the initial evaluation](docs/json-evaluation.md) for the results
and known limits.

## Dependencies

The libraries are included with the plugin. Players do not need to
install them separately. See [TCP's source details](TCP/UPSTREAM.md)
and [Lunajson's source details](JSON/UPSTREAM.md) for the pinned versions.

## Design

The core will own TCP communication, JSON messages, RPC calls, and the
game session. Slash commands will use the same public API as optional
interface plugins. The core will never depend on a graphical interface.

The server wire protocol is documented at
https://github.com/haxmeister/VO-Skynet-Server/blob/feature/server-foundation/docs/api.md.
