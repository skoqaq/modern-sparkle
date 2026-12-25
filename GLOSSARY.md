# Clash for Windows family

Language for the three products sharing this repository (ClashElectron, ClashNative, ClashModern). Each product keeps its own sources and its own protocol vocabulary; the definitions below are scoped to the product they name.

## ClashModern

**Engine Protocol**:
The vocabulary of method names, arguments, results, and sub-key values exchanged between the ClashModern UI and its Rust **Core Engine** across the FFI seam.
_Avoid_: API, method list, RPC surface

**Protocol Registry**:
The single definition of the **Engine Protocol**, against which every spelling of a method name or sub-key vocabulary is pinned.
_Avoid_: schema, methods file

**Wire Envelope**:
The JSON wrapper around every **Engine Protocol** response: either a result or an error.
_Avoid_: response format, envelope

**Core Engine**:
The Rust `clashmodern_core` library that supervises mihomo and dispatches the **Engine Protocol**. Not the mihomo binary itself.
_Avoid_: core, engine
