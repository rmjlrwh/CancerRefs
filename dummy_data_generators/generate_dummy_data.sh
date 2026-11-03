#!/usr/bin/env bash
# Regenerates dummy_tables/*.csv for every table needed beyond the default
# core set (patients, practice_registrations, medications, clinical_events,
# ons_deaths - these come from `opensafely exec ehrql:v1 dump-example-data`
# instead, since ehrql ships ready-made example data for them).
#
# Each *.py file in this folder is a minimal ehrql dataset definition whose
# only job is to reference a table so `ehrql create-dummy-tables` knows its
# schema and can generate matching dummy CSVs. None of these files are part
# of the real analysis - don't import from them.
#
# Open Git Bash Terminal, run from the project root:
#   bash dummy_data_generators/generate_dummy_data.sh
#
# To add dummy data for another table (e.g. opa_proc), add a new .py file
# here following the same pattern as opa.py, then re-run this script.

set -euo pipefail

cd "$(dirname "$0")/.."

for definition in dummy_data_generators/*.py; do
    echo "Generating dummy tables for $definition ..."
    opensafely exec ehrql:v1 create-dummy-tables "$definition" dummy_tables
done
