# Run from the project root inside WSL/Linux after `node tests/cases.mjs`.
set -e
swiftc -swift-version 5 -parse-as-library Sources/PisteMaps/Core.swift Sources/PisteMaps/Router.swift tests/check.swift -o /tmp/pistecheck
/tmp/pistecheck
