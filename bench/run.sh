#!/bin/bash
# macOS on Apple Silicon, SwiftPM with release .o files in --show-bin-path.
# Pass the repository path and a git revision. Does not edit the checkout.
set -euo pipefail
repo=$(cd "$1" && pwd)
rev=${2:-HEAD}
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
git -C "$repo" archive "$rev" | tar xf -
swift build -c release --product messwift
deps=$(swift build -c release --show-bin-path)
cp "$here"/*.py .
cp -R Sources/MesswiftCore core
clang -O3 -mmacosx-version-min=13.0 -c "$here"/meter.c "$here"/sink.c
clang -O3 "$here"/capacity.c -o capacity
clang -O3 "$here"/chip.c meter.o sink.o -o chip
build() {
    swiftc -swift-version 6 -O -whole-module-optimization -module-name MesswiftCore \
      -target arm64-apple-macosx13.0 -I "$deps" -I .build/checkouts/swift-syntax/Sources/_SwiftSyntaxCShims/include \
      $(find core -name '*.swift') "$here/$1/main.swift" meter.o sink.o "$deps"/Swift*.o "$deps"/_SwiftSyntaxCShims.o -o "$1"
}
build within
python3 - <<'PY'
from pathlib import Path
for k,suffix in [('chain','.step()'),('read','.next')]:
    for n in [128,256,512,1024,2048]:
        d=Path(k+str(n)); d.mkdir()
        text='struct Maker {\n    func build(_ b: Builder) {\n        print(b'+n*('\n        '+suffix)+'\n        )\n    }\n}\n'
        (d/'Chain.swift').write_text(text)
p=Path('core/Engine/ParallelFileParser.swift')
s=p.read_text()
for before,after in [('ProcessInfo.processInfo.activeProcessorCount','PoolConfig.workers'), ('source.flatMap { SourceParser.parse(source: $0, path: path) }','source.flatMap { PoolConfig.mode == "poolActual" ? SourceParser.parse(source: $0, path: path) : PoolConfig.reference($0, path) }')]:
    assert s.count(before)==1
    s=s.replace(before,after)
p.write_text(s)
PY
build pool
if [[ ${CLI:-0} == 1 ]]; then
    for fixture in chain1024 read1024; do
        /usr/bin/time -l "$deps/messwift" "$fixture" text design,unusedcode,codesize || test $? = 2
    done
fi
if [[ ${SMOKE:-0} == 1 ]]; then
    python3 within.py within 6 2 chain1024 read1024
    python3 many.py pool 1 16 chain1024 read1024
else
    ./chip
    ./capacity
    python3 within.py within 120 50 chain1024 read1024
    python3 many.py pool 6 384 chain1024 read1024
    ./capacity
    if [[ ${LONG:-0} == 1 ]]; then
        python3 scale8.py pool 12 384 chain1024 read1024
        ./capacity
    fi
    python3 within.py within 24 30 chain128 chain256 chain512 chain2048 read128 read256 read512 read2048
fi
