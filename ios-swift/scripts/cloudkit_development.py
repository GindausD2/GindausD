"""Add missing Max types to a fresh development schema without touching records."""
import argparse
from pathlib import Path
import re
import subprocess
import tempfile

SCHEMA = Path(__file__).resolve().parents[1] / "CloudKit" / "Max.ckdb"
TARGET = ["--team-id", "56ZT72AZ82", "--container-id", "iCloud.com.gindausd.max",
          "--environment", "development"]
TYPE = re.compile(r'\bRECORD\s+TYPE\s+"?(\w+)"?\s*\(([^()]*)\)\s*;', re.I)
NAMES = {"MaxThought", "MaxThoughtAccount", "MaxMacPresence", "MaxSkillExchange",
         "MaxPadSnapshot", "MaxWatchRequest"}


def types(text):
    # Inspect only the simple record declarations produced by cktool.
    clean = re.sub(r'//[^\n]*|--[^\n]*|/\*.*?\*/', '', text, flags=re.S)
    records = list(TYPE.finditer(clean))
    if (len(re.findall(r'\bDEFINE\s+SCHEMA\b', clean, re.I)) != 1 or
            len(records) != len(re.findall(r'\bRECORD\s+TYPE\b', clean, re.I)) or
            len({m[1].lower() for m in records}) != len(records)):
        raise ValueError("Unrecognized or duplicate CloudKit definitions. Review the export.")
    return {m[1]: m for m in records}


def fields(record):
    result = {}
    for clause in record[2].split(","):
        tokens = clause.strip().split()
        if len(tokens) < 2 or tokens[0].upper() == "GRANT":
            raise ValueError(f"Review permissions or declaration for {record[1]}.")
        key = tokens[0].strip('"')
        if key in result:
            raise ValueError(f"Duplicate field {record[1]}.{key}")
        result[key] = " ".join(tokens[1:]).upper()
    return result


def prepare(export):
    current = types(export)
    if "Users" not in current:
        raise ValueError("Expected the existing Users record type. Check the container.")
    desired = types(SCHEMA.read_text())
    if set(desired) != NAMES:
        raise ValueError("Unexpected types in Max.ckdb.")
    missing = []
    for name, definition in desired.items():
        expected = fields(definition)
        if name not in current:
            if name.lower() in {key.lower() for key in current}:
                raise ValueError(f"Conflicting capitalization for {name}.")
            missing.append(definition[0])
            continue
        present = fields(current[name])
        for key, value in expected.items():
            if present.get(key) != value:
                raise ValueError(f"Review {name}.{key}. Expected {value}. No replacement attempted.")
    return export + "".join("\n" + item + "\n" for item in missing)


def fetch(path):
    subprocess.run(["xcrun", "cktool", "export-schema", *TARGET, "--output-file", str(path)], check=True)
    return path.read_text()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apply", action="store_true", help="Import missing development types only")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as folder:
        root = Path(folder)
        original = fetch(root / "before.ckdb")
        revised = prepare(original)
        if original != revised:
            print("Proposed development additions", revised[len(original):])
            if not args.apply:
                print("Preview only. Use --apply to import into development.")
                return
            path = root / "merged.ckdb"
            path.write_text(revised)
            if fetch(root / "latest.ckdb") != original:
                raise ValueError("Development schema changed during preparation. Review a new preview.")
            subprocess.run(["xcrun", "cktool", "import-schema", *TARGET, "--file", str(path)], check=True)
            after = fetch(root / "after.ckdb")
            if prepare(after) != after:
                raise ValueError("Development schema is still missing required types.")
        print("Verified all six Max development record types and required fields.")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.CalledProcessError) as exc:
        raise SystemExit(str(exc))
