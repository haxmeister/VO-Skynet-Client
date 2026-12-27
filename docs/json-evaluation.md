# Initial JSON evaluation

We are testing dkjson 2.11 as a possible replacement for the JSON code
used in the old SkyNet plugins. The new core is not connecting to the
server yet.

## Source

The bundled file matches the author's published SHA-256 checksum.
The TCP source and license also match their upstream Git object IDs.
See [JSON source details](../JSON/UPSTREAM.md) and
[TCP source details](../TCP/UPSTREAM.md).

## Local results

- Lua 5.3 (texlua): 27 compatibility checks passed, 0 failed.
- Lua 5.4 (system shared library): 27 compatibility checks passed, 0 failed.
- Restricted Lua module load: both runtimes passed. The test removes
  access to require, package, debug, loadstring, io, and os.
- Mock VO plugin command: passed. No socket was opened.
- All three upstream TCP mock test suites passed against the bundled
  source (mock_socket.lua, edge_cases.lua, delimiters.lua).

The compatibility checks cover ordinary JSON, null values, empty objects
and arrays, escaped Unicode, control bytes, fractions and exponents,
a server-sized message, output cycles, and unsupported types.
These tests are not proof of full RFC 8259 compliance.

## Strictness and data limits

All 19 policy observations produced warnings in both runtimes. These
are separate from the compatibility tests. The library accepts comments,
some invalid numbers, malformed escapes, raw control bytes, invalid
UTF-8, unpaired surrogates, missing commas, and trailing commas. It
accepts duplicate names and nesting beyond the server's depth limit.
It encodes NaN and infinity as null, accepts exponent overflow, and can
treat an object with the sole key `n` as an array on re-encoding.

A parser can accept extensions under RFC 8259, but we want strict
messages on our network. The current probe checks the returned end
position so it can detect an extra document or garbage after a value.
That does not make the decoder strict.

Before adopting a production codec, decide whether a small, reliable
validation layer is appropriate or whether a stricter Lua library would
be a better choice. Enforce the server's message-size and depth limits
and validate incoming and outgoing data. Do not assume a successful
decode means the input is acceptable to SkyNet.

## Game test result (2026-12-27)

The user ran `/skynetjsontest` in Vendetta Online (VO API version 19).
The game log reported:

```text
[Skynet] Lua runtime: Lua 5.1
[Skynet] TCPSocket: table
[Skynet] Bundled TCP loads: PASS
[Skynet] dkjson load: FAIL (attempt to call local 'setmetatable' (a nil value))
```

The bundled TCP module loads successfully. This is not yet a live socket
test. The dkjson module cannot initialize in VO because the sandbox does
not expose `setmetatable()`. The JSON compatibility tests therefore did
not run in the game.

The standalone sandbox simulation allowed metatables, so it did not
model this part of the real game environment. Future candidates must
work without `setmetatable()`; do not try to restore restricted
functions in the game.

**Decision:** do not use unmodified dkjson as the production SkyNet
codec. It is retained on this development branch only as a tested
candidate. Continue evaluating a strict codec that uses regular Lua
tables and explicit parsing.
