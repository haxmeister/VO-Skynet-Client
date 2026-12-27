# VO SkyNet Client

This repo contains the core SkyNet plugin for Vendetta Online. It will
connect to the SkyNet server and provide a Lua API and game events.
It will not need RmlUi or IUP.

The optional RmlUi interface lives at
https://github.com/haxmeister/VO-Skynet-RmlUi.

## Current step: persistent connection and settings

This branch contains our TCP library and a strict port of Lunajson
1.2.4 that does not use metatables. The strict port passed 47 compatibility
tests and all 25 policy checks in VO and is adopted as the JSON codec.
The transport uses U32BE framing, matching the updated server and desktop
client. No connection opens automatically.

Install the plugin folder in VO's plugins folder as you would other
plugins. It must contain `main.lua`, `TCP/`, `JSON/`, `Skynet/` and `tests/`.
Restart VO or reload its interface.

In the VO console, type:

```text
/skynet test json
```

The probe prints the Lua version, whether the two libraries loaded,
and its JSON test results. Please send the output to the developer.
Both compatibility failures and policy warnings should now be zero.
The decoder and encoder reject invalid UTF-8, duplicate object names
on input, invalid numbers, unsafe Lua table shapes, and overly large or
deep messages.

Run `/skynet test framing` in VO to test binary framing without a connection.
To test live communication, start the updated local SkyNet server
(`feature/server-foundation`, port 6736). In VO, run these commands:

| Command | What it does |
| --- | --- |
| `/skynet help` | Shows the available commands. |
| `/skynet connect` | Opens a connection to the saved server. |
| `/skynet server` | Shows the saved server address and port. |
| `/skynet server set <host> <port>` | Saves the server address and port. |
| `/skynet server reset` | Restores the default local server. |
| `/skynet status` | Shows connection state and pending requests. |
| `/skynet ping` | Sends a public system ping on the open connection. |
| `/skynet disconnect` | Closes the connection. |

Wait for the Connected message before sending a ping. You can ping
more than once without reconnecting. On a timeout, the client closes
the connection and reports an error. It does not send credentials
automatically or reconnect on its own.

### Server settings

The default address is `127.0.0.1:6736`. Change it without editing
the plugin:

```text
/skynet server set 127.0.0.1 6737
/skynet server
```

Use the address and port of your own development server. IPv4
addresses and host names are accepted. Disconnect first if a connection
is active. Settings are saved together using VO's built-in
`gkini.ReadString` and `gkini.WriteString` configuration API
(section `skynet`, key `server_v1`). They load when the core starts
and are shared across characters. They do not contain credentials.
Use `/skynet server reset` to go back to the local default. Changing
settings does not connect or reconnect.

The transport is still plain TCP, not TLS. Use only a trusted
development server; never send real passwords over this connection.

Chat messages have an orange [Skynet] label, white normal text, and red
error text. This uses VO's existing chat window, not RmlUi or IUP.

See the [client API](docs/client-api.md) and [transport details](docs/transport.md).

On a machine with Lua, run from the root of the repo:

```sh
lua tests/run_json_probe.lua
lua tests/transport_probe.lua
lua tests/mock_vo.lua
```

Or use `texlua tests/run_json_probe.lua` if you have TeX Live. The command
`lua tests/mock_vo.lua` checks the plugin entry point with a fake VO API.
CI also runs a pinned external JSONTestSuite corpus using the restricted
loader. This is a developer test only, not a player dependency.
Read [the evaluation](docs/json-evaluation.md) for the results
and known limits.

## Dependencies

The libraries are included with the plugin. Players do not need to
install them separately. See [TCP's source details](TCP/UPSTREAM.md)
and [Lunajson's source details](JSON/UPSTREAM.md) for the pinned versions.

## Design

The core will own TCP communication, JSON messages, RPC calls, and the
game session. Slash commands use the same session as the public API for optional
interface plugins. The core will never depend on a graphical interface.

The server wire protocol is documented at
https://github.com/haxmeister/VO-Skynet-Server/blob/feature/server-foundation/docs/api.md.
