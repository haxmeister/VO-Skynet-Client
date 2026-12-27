# JSON library evaluation

Candidate: Lunajson 1.2.4 (VO port), by Shunsuke Shimizu (grafi).
The MIT license is included in `lunajson/LICENSE`.

- Upstream: https://github.com/grafi-tt/lunajson
- Commit: `f22fd69bffd11d089a74c711ed557421aef5d306`
- Original decoder Git blob: `6bcf22c02dcb68b2768fce2c72d97c238da4e28d`
- Original encoder Git blob: `7e36e8e87017f18fca298c865662f0e47c95ebc8`
- Original license Git blob: `64547378c68866300a4e4217a8be56da42597c23`

Only the decoder and encoder factories are included. We do not need
the upstream entry point, package loader or SAX/file parser.

The game does not provide `setmetatable()`. In the decoder, three
metatable-based lookup tables were replaced with explicit lookups and
error handling. In the encoder, two such tables were replaced with
plain lookup functions. The underlying parser and encoder remain the upstream implementations.
The strict port additionally checks duplicate decoded object names,
finite numeric results, and nesting inside the decoder. The original
encoder remains unchanged from the metatable-free port. No restricted functions are
restored or emulated.

`lunajson/adapter.lua` is our small evaluation adapter. It supplies
a unique ordinary-table null marker and enables Lunajson's optional
array length marker at index 0. It validates UTF-8, limits message size
and nesting, checks output table shapes, and rejects trailing input.
The caller receives a decode result, ending position and error.

The first candidate, dkjson 2.11, failed to load in the game. Its
exact original copy is preserved in Git history at commit
`73c4fc95aee9b9fb75db55d671c9d4231d067e19`. It is no longer
part of the installed evaluation plugin.

See [the evaluation report](../docs/json-evaluation.md) before using
the new candidate for any network traffic.
