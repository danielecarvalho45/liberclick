"""Compare the fiscal's last explicit inventory with versioned table declarations."""
from collections import Counter
from pathlib import Path
import re


FOUNDATION = Path(__file__).resolve().parents[1] / "foundation"
CREATE = re.compile(
    r"^\s*create\s+table\s+(?:if\s+not\s+exists\s+)?"
    r"((?:lc_private|public)\.\w+)\s*\(", re.IGNORECASE | re.MULTILINE
)
INVENTORY = re.compile(
    r"expected\s+constant\s+text\[\]\s*:=\s*string_to_array\('([^']+)'\s*,\s*','\)",
    re.IGNORECASE
)
STRUCTURAL_CHANGE = re.compile(
    r"^\s*(?:drop\s+table\b|alter\s+table\b[^;]*\b(?:rename\s+to|set\s+schema)\b)",
    re.IGNORECASE | re.MULTILINE,
)

files = sorted(FOUNDATION.glob("*.sql"))
declared = Counter()
expected = Counter()
for file in files:
    sql = file.read_text()
    if STRUCTURAL_CHANGE.search(sql):
        raise SystemExit(f"Review table identity handling in the inventory check for {file.name}.")
    declared.update(name.lower() for name in CREATE.findall(sql))
    inventories = INVENTORY.findall(sql)
    if inventories:
        expected = Counter(inventories[-1].split(","))

duplicates = sorted(name for name, count in declared.items() if count != 1)
if not expected or duplicates or declared != expected:
    raise SystemExit(f"Missing from fiscal: {dict(declared-expected)}. "
                     f"Unexpected in fiscal: {dict(expected-declared)}. "
                     f"Repeated declarations: {duplicates}.")
print(f"Versioned declarations and fiscal inventory agree for {len(expected)} tables.")
