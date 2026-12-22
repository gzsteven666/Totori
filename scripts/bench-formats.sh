#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation

for exts in [["jpg","PNG","heic"], ["xlsx","docx","ppt"], ["mp4","mp3"], ["zip","tar.gz"]] {
    let urls = (0..<1000).map { URL(fileURLWithPath: "/tmp/file-\($0).\(exts[$0 % exts.count])", isDirectory: false) }
    let kind = FormatCatalog.kind(of: urls[0])
    let expected = FormatCatalog.formats(for: kind, sources: urls)
    var samples = [Double]()
    for _ in 0..<11 {
        let start = DispatchTime.now().uptimeNanoseconds
        let result = FormatCatalog.formats(for: kind, sources: urls)
        samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
        precondition(result == expected)
    }
    print(kind, samples.sorted()[5], "ms", expected.map(\.ext))
}
SWIFT
if [[ $# -gt 0 ]]; then
    git show "$1:Sources/Formats.swift" > "$tmp/Formats.swift"
else
    cp Sources/Formats.swift "$tmp/"
fi
swiftc -O "$tmp/Formats.swift" "$tmp/main.swift" -o "$tmp/bench"
"$tmp/bench"
