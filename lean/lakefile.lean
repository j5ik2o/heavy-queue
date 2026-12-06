import Lake
open Lake DSL

require aeneas from "/Users/j5ik2o/lean-pilot-20261206/tools/aeneas/backends/lean"

package «heavyqueue» where
  packagesDir := "/Users/j5ik2o/lean-pilot-20261206/lean/.lake/packages"

@[default_target] lean_lib «HeavyQueue» {}
