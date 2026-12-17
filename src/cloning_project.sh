#!/usr/bin/env bash

# Kept for bindings made to this script: the projects menu, started on its "clone" action.
exec "$(dirname "$0")/projects.sh" "${1-}" "${2-}" "${3-}" clone
