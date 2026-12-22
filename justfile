# Every check hazy runs, in one place. The pre-push hook and CI call these
# recipes rather than repeating the commands. `just` with no arguments lists
# them.

set shell := ["bash", "-euo", "pipefail", "-c"]

default:
    @just --list

# Formatting, then the -Werror build and tests: what runs before every push.
pre-push: lint test

# Formatting only; checks and never rewrites.
lint:
    fourmolu --mode check src test

# The -Werror build of the library and tests, then the suite.
test:
    cabal test all --test-show-details=direct
