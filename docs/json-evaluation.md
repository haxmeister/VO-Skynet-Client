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
codec. It is retained in Git history as a tested candidate. Continue evaluating a strict codec that uses regular Lua
tables and explicit parsing.

## Second candidate: Lunajson 1.2.4

Lunajson is a pure Lua JSON library with an MIT license. We made a
small port of the decoder and encoder so they use ordinary table lookups
instead of metatables. The original parser and encoder remain the basis
of this port. See [source details](../JSON/UPSTREAM.md).

The evaluation adapter uses an ordinary table as the JSON null value.
Decoded arrays carry their length at index zero. This keeps empty
arrays, empty objects, and arrays containing null distinct. The probe
also checks that the decoder consumes the whole input.

### Local results

- Lua 5.3 and Lua 5.4: 33 compatibility checks passed, 0 failed.
- Both runtimes passed the restricted loader and mock VO command tests.
- The restricted loader now also hides setmetatable and getmetatable.
- [GitHub Actions](https://github.com/haxmeister/VO-Skynet-Client/actions/runs/52167975623): Lua 5.1 and 5.4 passed the compatibility, restricted loader, and mock VO command tests.
- The actual Lua 5.1 game test is still pending.

### Remaining gaps

The port produces 4 warnings out of the original 19 policy checks.
It accepts invalid UTF-8, repeated object keys, nesting beyond the
server's depth limit, and number overflow to infinity. It does reject
malformed escapes, comments, bad commas, NaN and infinity on encoding,
and the other original policy cases.

Six extra encoder checks also produce warnings. The encoder accepts
invalid UTF-8, sparse arrays, mixed table keys, negative or fractional
array length markers, and elements beyond the marked length. A valid
JSON result must not silently lose application data.

These are 10 warnings out of 25 policy checks in total. Do not use this
candidate for live network messages yet. First verify that it runs in
VO. Then enforce valid UTF-8, unique object names, finite numbers,
the server's nesting and frame limits, and valid outgoing table shapes.
Repeat the tests against the real game before adopting the codec.

Run `/skynet test json` in VO to test loading and basic behavior. This
command does not connect to the server or create a new UI.

### Game test (2026-12-27): diagnostic stopped early

The game loaded the core plugin and reported Lua 5.1 and TCPSocket as
a table. The new command then failed while trying to check the type of
the unavailable setmetatable global:

```text
attempt to read from undeclared variable setmetatable
```

VO raises an error when a plugin reads an undeclared global. Even
`type(setmetatable)` is not safe. This error came from the test command,
not the Lunajson codec. The game has not reported the codec's load or
test results yet.

We removed the unnecessary checks for missing globals. The standalone
test harness now also raises an error on undeclared global reads,
instead of returning nil. That simulation remains entirely outside
the game. Lua 5.3 passed all 33 checks and the mock plugin command
with this stricter test harness.

Repeat the command in VO to obtain the actual library results.

### Game test (2026-12-27): first port passed

After the command fix, VO reported Lua 5.1, TCPSocket as a table, and
PASS for both bundled TCP and Lunajson loads. All 33 compatibility
checks passed; the 25 policy checks produced the same 10 warnings
as the standalone tests. This confirms the original port works in the
actual game, not just in the simulated environment. No connection was
attempted.

## Strict VO port

We kept the same underlying library and its original encoder. The
adapter now checks valid UTF-8 (RFC 3629) before decoding or encoding,
validates outgoing table shapes, and consumes exactly one JSON
document. The decoder rejects duplicate names after interpreting
escapes, rejects non-finite numeric results, and checks depth before
entering each object or array. The null sentinel ensures JSON null
does not become a missing Lua table entry.

Limits are based on the current SkyNet server protocol: 65,536 bytes
per JSON document (not including the framing bytes), and at most 32
nested containers. The client applies the same size limit in both
directions. The agreed U32BE wire format adds four bytes to each JSON
payload; the server and desktop client use the same native size limit. The adapter still accepts JSON scalar roots for testing.
The future protocol layer will require an object with an action field.

Output uses these rules:

- A plain empty table is an object; a table with index 0 set to 0 is
  an empty array.
- Arrays are dense, start at index 1, and may carry an exact length at
  index 0. Use `json.null`, not missing Lua entries, for JSON null.
- Object keys must be strings. Array indices must be positive integers.
  Mixed keys, oversized or inconsistent array markers, cycles, and
  unsupported Lua values are rejected.
- Strings and object names must be valid UTF-8. Numbers must be finite.
  Lua 5.1 uses floating-point numbers; arbitrary-precision JSON numbers
  are not promised.
- A size preflight bounds work even for shared tables; the final encoded
  byte length is checked again.

These are SkyNet policy rules, including some choices stricter than the
JSON grammar in RFC 8259. They do not mean every JSON library must
reject duplicate names or use our limits.

### Strict port tests

Lua 5.3 and 5.4: 47 compatibility checks passed, 0 failures; all 25 policy
checks passed (0 warnings). The strict global mock also passed.
The strict port still needs a fresh test in the actual game.

CI uses the public [JSONTestSuite](https://github.com/nst/JSONTestSuite)
parsing corpus pinned at `1ef36fa01286573e846ac449e8683f8833c5b26a`. It expects all
93 policy-compatible valid documents to decode and round-trip, all 188
invalid documents to be rejected, and the two otherwise valid documents
with duplicate keys to be rejected by SkyNet policy. The 35
implementation-defined cases are reported separately. This corpus is
host-only and is not installed by players.

[CI results](https://github.com/haxmeister/VO-Skynet-Client/actions/runs/52169268508):
Lua 5.1 and 5.4 both passed the 47 compatibility checks, all 25 policy
checks, and the restricted loader and mock game command. JSONTestSuite
had zero failures in each runtime: 93 valid cases, 188 invalid cases,
and two intentional duplicate-key policy exceptions all behaved as
expected. Of the 35 implementation-defined cases, five were accepted
and 30 rejected in each runtime.

References:
- [RFC 8259: JSON](https://www.rfc-editor.org/rfc/rfc8259.html)
- [RFC 3629: UTF-8](https://www.rfc-editor.org/rfc/rfc3629.html)
- [SkyNet server API](https://github.com/haxmeister/VO-Skynet-Server/blob/feature/server-foundation/docs/api.md)

### Game test (2026-12-27): strict port passed

VO (Lua 5.1, API version 19) reported:

```text
Bundled TCP loads: PASS
Lunajson load: PASS
JSON evaluation: Lunajson 1.2.4 (VO strict port)
JSON compatibility: 47 passed, 0 failed
JSON policy observations: 0 warnings / 25 checks
```

The strict port is adopted as the SkyNet JSON codec. The TCP library
loads, but no live network connection has been tested in this step.
The transport and its framing format are separate design work.
