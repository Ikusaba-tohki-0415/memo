#!/bin/bash
# Load MEMO's actual recorder into the standalone selection and network drivers.
swift build --package-path "$root" --disable-automatic-resolution --product MemoEvents
bin=$(swift build --package-path "$root" --show-bin-path)
events=(-I "$bin/Modules" -L "$bin" -lMemoEvents)
if [[ $(uname -s) == Linux ]]; then
  events+=(-I "$root/.build/checkouts/swift-atomics/Sources/_AtomicsShims/include")
fi
