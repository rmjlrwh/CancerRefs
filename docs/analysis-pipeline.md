# Analysis pipeline overview

This project investigates variation in time-to-endoscopy (gastroscopy) following
a primary-care presentation with an upper-GI "red flag" symptom, by GP practice,
STP, and patient demographics. This doc explains what each file does, the order
they run in, and how they fit together - the detailed "why" for specific design
choices lives in comments in the files themselves; this is the map.

## Run order

All 5 steps are now `project.yaml` actions, run via the `opensafely` CLI - see
[Running everything, start to finish](#running-everything-start-to-finish)
below for the exact commands.

1. **`generate_dataset`** runs `analysis/dataset_definition_events.py` through
   ehrQL *inside the OpenSAFELY backend*, producing `output/dataset/*.csv.gz`.
   This is the only step that touches real patient data directly - everything
   downstream runs locally against its CSV output, in the `r:v2` Docker image.
2. **`prepare_data`** runs `analysis/intermediate_tables.R`, which reads those
   `.csv.gz` files and builds one enriched event-level table everything else
   depends on.
3. **`descriptive_table1`** runs `analysis/descriptive_analysis.R`, building
   Table 1 (unadjusted descriptive rates).
4. **`modelling_cohorts`** runs
   `analysis/descriptive_analysis_modelling_cohorts.R`, building the 4
   per-symptom modelling cohorts and a "% with endoscopy by predictor"
   sanity-check table.
5. **`modelling_analysis`** runs `analysis/modelling_analysis.R`, which loads
   those cohorts and fits the per-symptom multilevel models.

Steps 3 and 4 both only depend on step 2, so either can run without the
other having run first; step 5 depends on step 4. `opensafely run run_all`
resolves this dependency graph for you - see below.

## File-by-file

### `project.yaml`
Defines the OpenSAFELY pipeline: 5 actions, `generate_dataset` ->
`prepare_data` -> `descriptive_table1` + `modelling_cohorts` ->
`modelling_analysis`, each declaring its `needs:` (so `opensafely run
run_all` can resolve the order itself) and its outputs. Every output is
currently declared `highly_sensitive` rather than `moderately_sensitive`,
including the R scripts' CSV/`.xls` tables - none of them have been through
disclosure control / redaction review yet, so none should be treated as
safe to release off the backend until that review happens and the relevant
entries are downgraded.

### `codelists/`
The SNOMED/OPCS-4 code lists pulled from the official
[OpenCodelists](https://www.opencodelists.org/) repository (via `opensafely
codelists update`) - symptoms and ethnicity. `codelists.json`/`codelists.txt`
are OpenSAFELY's own manifest of exactly these files; CI (see
[`.github/workflows/test_runner.yaml`](../.github/workflows/test_runner.yaml))
runs `opensafely codelists check` on every push, which fails if anything in
this folder doesn't match that manifest - so nothing manually-sourced
should ever go directly in here.

### `local_codelists/`
Manually-sourced codelists that aren't on OpenCodelists, kept in their own
folder specifically so `opensafely codelists check`/`update` never touch
them (they only look at `codelists/`). Currently just
`UGI endoscopy codes_RuthSwann_formatted.csv`, loaded by
`dataset_definition_events.py` the same way as any other codelist, just
from this folder instead.

### `analysis/dataset_definition_events.py`
The ehrQL dataset definition - the only file in this project that actually runs
inside the OpenSAFELY backend; everything downstream runs locally against its
CSV output. Defines the study population (aged 18+, alive, registered,
2021-2025) and produces:
- `dataset.csv.gz` - one row per patient (demographics: sex, DOB, IMD,
  rural-urban classification, and a shared ethnicity labelling scheme used
  consistently across both `gp_ethnicity` and `ethnicity_from_sus`).
- Five event-level tables via `add_event_table()`: `symptoms_events`,
  `urgent_ugi_refs_events`, `apcs_events`, `opa_events`,
  `practice_registrations_events`.

### `dummy_data_generators/` and `dummy_tables/`
Local dummy-data plumbing only - **not** part of the real analysis. Each `.py`
file in `dummy_data_generators/` is a minimal ehrQL definition whose only job
is to tell `ehrql create-dummy-tables` a table's schema, so it can generate a
matching dummy CSV into `dummy_tables/`. Regenerate via
`dummy_data_generators/generate_dummy_data.sh`.

### `analysis/intermediate_tables.R`
Reads the raw ehrQL output and builds the single enriched event-level table
(`output/symptoms_events_with_demogs.RData`) that both analysis scripts below
load. In order: combines `apcs_events`/`opa_events` into one `endoscopy_events`
table; adds forward-looking "time to endoscopy/referral after this symptom"
outcome flags; adds backward-looking "recent prior gastroscopy" /
"recent prior same symptom" exclusion flags (used to build the modelling
cohorts); resolves each symptom event to the GP practice/STP the patient was
registered at on that date (handling overlapping registrations by random
allocation); joins patient demographics.

### `analysis/descriptive_analysis.R`
Builds **Table 1**: unadjusted (crude) rates of endoscopy within 4 weeks of a
symptom presentation, all years (2021-2025) combined, stacked by symptom, age
band, year, ethnicity (fine 16-category and broad ONS 5-group), deprivation,
rural-urban category (fine 8-category and broad Urban/Rural), and practice/STP
rate quintiles - individual practice/STP rates are never shown. Outputs
`output/table1_descriptive.csv` and a styled `.xls` (an HTML file saved with an
`.xls` extension, since `openxlsx`/`writexl` won't install in this Docker
image; Excel still opens it directly).

### `analysis/descriptive_analysis_modelling_cohorts.R`
Builds the modelling predictors (month of presentation, age band, broad
ethnicity/rural-urban groupings) and the **4 per-symptom modelling cohorts**
(that symptom's first 2025 presentation per patient, excluding anyone with a
recent prior gastroscopy or recent prior same-symptom presentation - see
`intermediate_tables.R`'s exclusion flags), saving them to
`output/modelling_cohorts.RData` for `modelling_analysis.R` to load directly
rather than rebuilding. Also produces a second descriptive table from those
same cohorts - % of patients with an endoscopy, broken down by every predictor
the models use, repeated per symptom cohort - as a sparsity/separation sanity
check (`output/modelling_cohort_descriptives.csv`/`.xls`): this is how a
completely-empty predictor level (e.g. no dysphagia patient also had a recent
weight_loss presentation) gets spotted before it causes a model to fail.

### `analysis/modelling_analysis.R`
Loads the 4 pre-built cohorts and fits **four nested multilevel logistic
models (GLMMs) per symptom category** (16 models total: abdominal_pain,
dysphagia, nausea_and_vomiting, weight_loss_and_reduced_appetite x models
0-3), via `run_models_for_symptom(symptom)` - each of that function's 4 models
has its full term list written out explicitly and is IDENTICAL for every
symptom (the only thing that varies per call is which cohort's data gets
fit), so it's easy to see what's in any one model at a glance and to run it
for just one symptom when developing, e.g.
`run_models_for_symptom("dysphagia")`. The four models progressively add:

| Model | Adds | Random effects |
|---|---|---|
| 0 baseline | month of presentation | practice intercept |
| 1 clinical | + age, sex, all 4 symptoms' prior-3mo flags | practice intercept |
| 2 demographic | + deprivation, rural-urban (broad), ethnicity (broad) | practice intercept |
| 3 stp | (same fixed effects as 2) | practice intercept + STP intercept |

The point of the sequence is to see how the between-practice variance shrinks
(or doesn't) as case-mix and local-system context are accounted for - read
that comparison straight off `modelling_random_effects_variance.csv` by
filtering to `group == "practice_pseudo_id"` across the 4 model stages.
Outputs: `modelling_fixed_effects.csv`, `modelling_random_effects_variance.csv`,
`modelling_summary.csv`, and `modelling_analysis_models.rds` (the fitted models).

A gotcha worth knowing if extending this file: every model includes all 4
symptom categories' `prior_<category>_within_12wk` flags, including the
cohort's own symptom - deliberately relied upon, not an oversight. Each
cohort already excludes anyone with a recent prior SAME-symptom
presentation, so a cohort's own flag is guaranteed `FALSE` for every patient
in it; this only works because that constant predictor stays LOGICAL, not a
factor, in the cohort data - a constant-value FACTOR predictor makes
`glmer()` hard-error ("contrasts can be applied only to factors with 2 or
more levels"), while a constant-value LOGICAL predictor is just silently
dropped and the model still fits. Using the same static flag list for every
symptom (rather than excluding the matching one) is what keeps every model
below identical except for which cohort it's fit on.
`descriptive_analysis_modelling_cohorts.R` only factors a throwaway
local copy of these columns for its own display purposes.

### `archive/`
Snapshots of earlier versions of the R scripts, kept whenever the modelling
approach changes substantially, in case an older approach needs revisiting.

### `output/`
Generated by the scripts above - never hand-edited, not something to read
history into. Includes the raw ehrQL extract (`output/dataset/`), the
intermediate `.RData` files, and the final CSV/`.xls` tables.

## VS Code setup

This project is developed in VS Code using the **OpenSAFELY VS Code
extension** (`bennettoxford.opensafely`), which adds the `OpenSAFELY: ...`
commands in the command palette (Ctrl+Shift+P) - most usefully "Debug ehrQL
dataset", which runs `dataset_definition_events.py` (or whichever ehrQL file
is open) against the dummy tables and shows the result without going
through the full pipeline.

Everything actually executes inside Docker, not on the host machine
directly - the OpenSAFELY CLI and `opensafely run` pull and run the
`ehrql:v1` and `r:v2` images themselves, so the only local prerequisites are
Docker Desktop (running) and the `opensafely` CLI (`pip install
opensafely`). No local Python/R installation is required to run the
pipeline, only to get editor features like linting/autocomplete.

`.vscode/settings.json` pins `python-envs.defaultEnvManager` so the Python
extension doesn't try to auto-detect an environment for files like
`dataset_definition_events.py` - these files are never actually run with a
local Python interpreter (ehrQL runs them inside the `ehrql:v1` container),
so this setting only affects editor tooling (linting, go-to-definition),
not execution.

There is one known extension bug worth knowing about:
[`docs/vscode-extension-windows-path-fix.md`](vscode-extension-windows-path-fix.md) -
on native Windows, "Debug ehrQL dataset" can fail with a confusing "file
does not exist" error showing a full absolute Windows path. That doc has
the root cause, the patch, and a no-patch workaround (running the
equivalent `opensafely exec` command directly in a terminal).

## Running everything, start to finish

All 5 steps are `project.yaml` actions (see [Run order](#run-order) above),
so the whole pipeline runs with one command from the project root:

```sh
opensafely run run_all
```

This runs fine under `opensafely run`'s default 4G per-job memory limit -
deliberately so. `generate_dataset`'s dummy-data generation
(`dataset.configure_dummy_data(population_size=20000, ...)` in
`dataset_definition_events.py`) is sized to fit comfortably within that
default, because CI (see below) always runs with it and has no way to
raise it - a config that only works with a higher `--memory` would pass
locally and then fail in CI.

`opensafely run run_all` resolves the dependency graph itself
(`generate_dataset` -> `prepare_data` -> `descriptive_table1` +
`modelling_cohorts` -> `modelling_analysis`) and skips any action whose
inputs haven't changed since it last ran successfully. To force everything
to rerun from scratch even when nothing's changed (e.g. after only editing
a script's comments, which `opensafely run` won't detect as a reason to
rerun):

```sh
opensafely run run_all --force-run
```

To run just one action (and whatever it transitively `needs:` that hasn't
run yet), name it instead of `run_all`, e.g.:

```sh
opensafely run modelling_analysis
```

Useful when iterating on just one script - `opensafely run modelling_cohorts`
reruns `descriptive_analysis_modelling_cohorts.R` without rerunning ehrQL or
`intermediate_tables.R` again if their outputs are already up to date.

All of this runs against **dummy data** by default, unless run from inside
the real secure backend via OpenSAFELY's job server - there is no separate
"switch to real data" step to remember; which data gets used is determined
entirely by where the command is run, not by anything in this repo. Note
this dummy data is ehrQL's own generated data (via
`dataset.configure_dummy_data(...)` in `dataset_definition_events.py`),
**not** the `dummy_tables/` csvs - those are only used by the VS Code
extension's "Debug ehrQL dataset" command (or the equivalent manual `ehrql
debug ... --dummy-tables dummy_tables` call), a separate, faster way to
preview just the ehrQL step without running the whole pipeline.

### CI

[`.github/workflows/test_runner.yaml`](../.github/workflows/test_runner.yaml)
runs the whole pipeline (`opensafely-core/research-action@v2`, which wraps
`opensafely codelists check` and then `opensafely run run_all`) on every
push, against ehrQL's generated dummy data - the same thing `opensafely run
run_all` does locally. It always runs with `opensafely run`'s default 4G
per-job memory limit and has no way to override it, which is exactly why
`generate_dataset`'s dummy-data population size is kept small enough to
fit that default (see above) - a config that needed a higher `--memory`
locally would pass on your machine and then fail in CI.

Outputs land in `output/` as each action completes - check there (or the
terminal output) rather than rerunning speculatively if something looks
wrong partway through.

## Current analysis design, in brief

- **Outcome**: gastroscopy (via HES APCS/OPA procedure codes) within 4 weeks of
  presentation (`endoscopy_within_4wk`).
- **Descriptive cohort** (Table 1): every qualifying symptom presentation,
  2021-2025, one row per event - a patient can contribute many rows.
- **Modelling cohort**: stratified by symptom; one row per patient per symptom
  (their first 2025 presentation of that symptom), after the two 3-month
  exclusions above. A patient CAN appear in more than one symptom's cohort.
- **Why no patient-level random effect in the models**: each modelling cohort
  is already one row per patient, so a patient random intercept would be
  statistically unidentifiable.
- **Ethnicity and rural-urban are both patient-level, non-time-varying
  values** - `gp_ethnicity` is the patient's single most-common ethnicity
  code across their *entire* recorded history (no date anchor at all), and
  `rural_urban_classification`/`imd_rounded` are both a single snapshot as of
  study start (2021-01-01). Both are joined onto every row by `patient_id`
  only, so they're identical whether a patient appears in Table 1 or in any
  symptom's modelling cohort - there's no risk of the same patient getting a
  different ethnicity/rural-urban value in different places. Modelling uses
  broader groupings of both (ONS 5-group ethnicity; Urban/Rural) than Table 1
  does, purely to reduce sparsity in the symptom-stratified cohorts - not
  because the underlying values differ.
- Known limitation with the current dummy data: splitting into 4 symptoms x 4
  model stages produces some small, sparse cohorts (e.g. dysphagia, ~90
  patients with the current `population_size=20000` dummy-data setting -
  see `dataset_definition_events.py`) that can fail to converge or hit
  complete separation on some predictor levels - expected to improve
  substantially on real data with much larger event counts per
  practice/STP.
