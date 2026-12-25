#!/usr/bin/env python3
"""Check immediate and deferred VTK imports against synthetic linker rows."""
from copy import deepcopy
import json
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

import legacy_vtk_bindings as bindings

imports = ["__Z8vtkFirstv", "__Z9vtkSecondv", "_unrelated"]
tables = {
    "bind": ["__DATA_CONST __const 0x1000 pointer 0 flat-namespace __Z8vtkFirstv",
             "__DATA_CONST __got 0x1008 pointer 0 flat-namespace __Z8vtkFirstv"],
    "lazy-bind": ["__DATA __la_symbol_ptr 0x2010 flat-namespace __Z9vtkSecondv"],
    "weak-bind": ["__DATA_CONST __got 0x1020 pointer 0 __Z8vtkLocalv"],
}


def reject(error, function, *args):
    try:
        function(*args)
    except error:
        return
    raise AssertionError(f"Unexpected success in {function.__name__}")


slots = bindings.manifest(tables, imports)
assert len(slots) == 4 and sum(s["weak"] for s in slots) == 1
for source, old, new in (
    ("weak-bind", "0x1020", "0x1008"),
    ("weak-bind", "vtkLocal", "vtkFirst"),
    ("bind", "0x1000", "0x1001"),
    ("bind", "pointer 0", "pointer 4"),
    ("lazy-bind", "flat-namespace", "unexpected"),
    ("lazy-bind", "__la_symbol_ptr", "__const"),
):
    change = deepcopy(tables)
    change[source][0] = change[source][0].replace(old, new)
    reject(ValueError, bindings.manifest, change, imports)
reject(ValueError, bindings.manifest, dict(tables, **{"lazy-bind": []}), imports)

with TemporaryDirectory() as directory:
    def sample(**changes):
        row = dict(slots={"__const": 1, "__got": 1, "__la_symbol_ptr": 1}, symbols=2,
                   factory_orders=["native-first", "legacy-first"], pending=[], weak_provider=0, weak_client=1)
        return json.dumps(dict(row, **changes))

    def linker(command, text):
        assert text and command[1] == "llvm-objdump"
        return "\n".join(tables[command[-2].removeprefix("--")])

    with patch.object(bindings.subprocess, "check_output", linker):
        for unresolved in (True, False):
            audit = bindings.Audit(Path(directory) / str(unresolved), "fixture", imports)
            lazy = sample(pending=[imports[1]])
            reject(RuntimeError, audit.record, 1, "scene", sample())
            for invalid in (sample(symbols=1), sample(slots={}), sample(weak_provider=1),
                            sample(factory_orders=[]), sample(pending=[imports[0]]), "Invalid provider"):
                reject(RuntimeError, audit.record, 1, "registered", invalid)
            audit.record(1, "registered", lazy)
            audit.record(1, "scene", sample())
            reject(RuntimeError, audit.record, 1, "closed", lazy)
            audit.record(1, "closed", sample())
            reject(RuntimeError, audit.complete)
            for phase in audit.phases:
                audit.record(2, phase, lazy if unresolved else sample())
            assert audit.complete() is (not unresolved)
print("PASS: distinct imports, weak definitions, both factory orders and deferred VTK bindings")
