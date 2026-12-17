#!/usr/bin/env bash

# Kept for bindings made to this script: the projects menu.
exec "$(dirname "$0")/projects.sh" "${1-}" "${2-}" "${3-}"
