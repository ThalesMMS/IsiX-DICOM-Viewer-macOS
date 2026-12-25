"""Compare the signed input's dynamic VTK imports with the loaded pointer slots."""
from collections import Counter
import json
import subprocess


def manifest(tables, imports):
    wanted = {name for name in imports if name.startswith("__Z") and "vtk" in name}
    allowed = {
        "bind": {("__DATA_CONST", "__const"), ("__DATA_CONST", "__got")},
        "lazy-bind": {("__DATA", "__la_symbol_ptr")},
        "weak-bind": {("__DATA_CONST", "__got")},
    }
    result = {}
    for kind, locations in allowed.items():
        for line in tables[kind]:
            fields = line.split()
            if not fields or not fields[-1].startswith("__Z") or "vtk" not in fields[-1]:
                continue
            segment, section, address, *attributes, symbol = fields
            weak = kind == "weak-bind"
            expected = [] if kind == "lazy-bind" else ["pointer", "0"]
            if not weak:
                expected.append("flat-namespace")
            location = int(address, 16)
            if ((segment, section) not in locations or attributes != expected or location % 8
                    or location in result or (weak and symbol in wanted)):
                raise ValueError("Unexpected or duplicate VTK fixup")
            result[location] = dict(section=section, address=location, symbol=symbol, weak=weak)
    if not wanted or {s["symbol"] for s in result.values() if not s["weak"]} != wanted:
        raise ValueError("Incomplete VTK import coverage")
    return list(result.values())


class Audit:
    phases = ("registered", "scene", "closed")

    def __init__(self, directory, executable, imports):
        # Keep coalesced definitions separate from ordinary and lazy imports.
        tables = {kind: subprocess.check_output(
            ["xcrun", "llvm-objdump", "--macho", "--arch=arm64", "--" + kind, executable],
            text=True).splitlines() for kind in ("bind", "lazy-bind", "weak-bind")}
        slots = manifest(tables, imports)
        self.counts = Counter(slot["section"] for slot in slots if not slot["weak"])
        self.weak = sum(slot["weak"] for slot in slots)
        self.symbols = len({slot["symbol"] for slot in slots if not slot["weak"]})
        self.lazy = sorted(slot["symbol"] for slot in slots if slot["section"] == "__la_symbol_ptr")
        self.directory = directory
        directory.mkdir()
        (directory / "slots.json").write_text(json.dumps(slots))
        self.samples = {}

    def record(self, pid, phase, response):
        try:
            snapshot = json.loads(response)
        except json.JSONDecodeError as exc:
            raise RuntimeError(f"Binding check failed at {phase}: {response[:250]}") from exc
        samples = self.samples.setdefault(pid, [])
        if len(samples) >= len(self.phases) or phase != self.phases[len(samples)]:
            raise RuntimeError("Unexpected binding sample order")
        pending = snapshot["pending"]
        previous = samples[-1] if samples else self.lazy
        if (snapshot.get("factory_orders") != ["native-first", "legacy-first"]
                or snapshot["slots"] != self.counts or snapshot["symbols"] != self.symbols
                or snapshot["weak_client"] + snapshot["weak_provider"] != self.weak
                or not Counter(pending) <= Counter(previous)):
            raise RuntimeError(f"Missing or reverted bindings at {phase}")
        samples.append(pending)
        (self.directory / f"{pid}-{phase}.json").write_text(json.dumps(snapshot, indent=2))
        print(f"VTK {phase}: {self.symbols} symbols, {self.counts.total()} slots, "
              f"{len(pending)} of {len(self.lazy)} lazy slots still pending", flush=True)

    def complete(self):
        if len(self.samples) != 2 or any(len(samples) != len(self.phases) for samples in self.samples.values()):
            raise RuntimeError("Missing binding measurements")
        return all(not samples[-1] for samples in self.samples.values())
