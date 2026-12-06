import Lake
-- lean/vendor/ links to an Aeneas installation: run scripts/setup-lean.sh first.
open Lake DSL

require aeneas from "vendor/aeneas"

package «heavyqueue» where
  packagesDir := "vendor/packages"

@[default_target] lean_lib «HeavyQueue» {}
