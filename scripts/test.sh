#!/usr/bin/env bash
# Runs the test suite with the project-local toolchain (see scripts/setup_test_env.sh).
#
#   scripts/test.sh               run the specs (what CI runs)
#   scripts/test.sh --all         luacheck, then the specs
#
# Anything else is passed to busted, e.g.:
#   scripts/test.sh spec/lib_spec.lua
#   scripts/test.sh --filter="validate"
#
# PLUGIN_ROOT=<dir> tests another copy of the plugin, such as an extracted release zip.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

run_luacheck=0
if [[ "${1:-}" == "--all" ]]; then
    run_luacheck=1
    shift
fi

if [[ ! -x .lua_env/bin/busted ]]; then
    echo "Test environment missing. Run scripts/setup_test_env.sh first." >&2
    exit 2
fi

# luacheck runs before the Lua environment is activated, so it keeps its own interpreter and paths.
if [[ "$run_luacheck" == 1 ]]; then
    command -v luacheck >/dev/null 2>&1 || {
        echo "error: luacheck not found on PATH" >&2
        exit 1
    }
    luacheck . --config .luacheckrc
fi

export PATH="$ROOT/.lua_env/bin:$PATH"
eval "$(luarocks path --no-bin)"

exec busted "$@"
