# JSON library evaluation

Candidate: dkjson 2.11 by David Heiko Kolf (MIT).

- Source: https://dkolf.de/dkjson-lua/dkjson-2.11.lua
- Published SHA-256: `197cb50834c642f84b4cf99fe724932c50e6d9c92faec7ad89aa25e91df4d481`
- Checksum list: https://dkolf.de/dkjson-lua/downloads
- Documentation: https://dkolf.de/dkjson-lua/documentation

The author includes the license in the Lua file. Do not edit the bundled
source. We are evaluating the pure Lua decoder, not LPeg.

The probe tests JSON values, safe loading, and how the parser handles
bad input. This is not a production protocol decoder. We still need to
decide how to enforce strict JSON, UTF-8, size and nesting limits, and
rules for SkyNet messages before using the library on a network.
