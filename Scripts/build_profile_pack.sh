#!/bin/bash
# Compiles the AutoEq ParametricEQ catalogue into a single SpectraEQ profile pack.
#
# Shipping ~9000 individual .txt files would cost tens of megabytes in filesystem block overhead and
# thousands of reads at launch. The pack keeps the original AutoEq text verbatim, one record per
# profile, so the app still parses it with the same reader used for user imports.
#
# Usage: build_profile_pack.sh <autoeq-checkout> <output.speqpack>
set -euo pipefail

SOURCE_ROOT="${1:?usage: build_profile_pack.sh <autoeq-checkout> <output.speqpack>}"
OUTPUT="${2:?usage: build_profile_pack.sh <autoeq-checkout> <output.speqpack>}"

if [[ ! -d "$SOURCE_ROOT/results" ]]; then
    echo "error: $SOURCE_ROOT does not contain a results/ directory" >&2
    exit 1
fi

COMMIT="unknown"
if git -C "$SOURCE_ROOT" rev-parse HEAD >/dev/null 2>&1; then
    COMMIT="$(git -C "$SOURCE_ROOT" rev-parse HEAD)"
fi

mkdir -p "$(dirname "$OUTPUT")"

python3 -I - "$SOURCE_ROOT" "$OUTPUT" "$COMMIT" <<'PYTHON'
import os
import sys

source_root, output, commit = sys.argv[1], sys.argv[2], sys.argv[3]
results = os.path.join(source_root, "results")

records = []
for dirpath, _dirnames, filenames in os.walk(results):
    for filename in filenames:
        if not filename.endswith("ParametricEQ.txt"):
            continue
        path = os.path.join(dirpath, filename)
        model_dir = os.path.dirname(path)
        rig_dir = os.path.dirname(model_dir)
        source_dir = os.path.dirname(rig_dir)

        measurer = os.path.basename(source_dir)
        rig = os.path.basename(rig_dir)
        model = os.path.basename(model_dir)
        if not measurer or not rig or not model:
            continue

        with open(path, "r", encoding="utf-8", errors="replace") as handle:
            body = handle.read().strip()
        if not body:
            continue

        # Tabs and newlines are the record delimiters, so they must not appear in metadata.
        category = f"{measurer} - {rig}".replace("\t", " ").replace("\n", " ")
        name = model.replace("\t", " ").replace("\n", " ")
        records.append((category, name, body))

records.sort(key=lambda record: (record[0].lower(), record[1].lower()))

with open(output, "w", encoding="utf-8", newline="\n") as handle:
    handle.write("#SPECTRAEQ-PROFILE-PACK v1\n")
    handle.write("#source\thttps://github.com/jaakkopasanen/AutoEq\n")
    handle.write(f"#commit\t{commit}\n")
    handle.write(f"#count\t{len(records)}\n")
    for category, name, body in records:
        handle.write(f"@profile\t{category}\t{name}\n")
        handle.write(body)
        handle.write("\n")

print(f"wrote {len(records)} profiles to {output}")
PYTHON

ls -lh "$OUTPUT" | awk '{print "pack size: " $5}'
