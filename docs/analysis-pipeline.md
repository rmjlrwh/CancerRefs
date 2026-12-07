# Analysis pipeline overview

This project investigates variation in time-to-endoscopy (gastroscopy) following
a primary-care presentation with an upper-GI "red flag" symptom, by GP practice,
STP, and patient demographics. This doc explains what each file does, the order
they run in, and how they fit together - the detailed "why" for specific design
choices lives in comments in the files themselves; this is the map.

The project does not have the `event_level_data` permission, so every ehrQL
column is one-row-per-patient throughout - there is no multi-row-per-patient
event extraction anywhere in this pipeline (see
[Current analysis design, in brief](#current-analysis-design-in-brief) below
for what that means for the design).

## Run order

All 6 steps are `project.yaml` actions, run via the `opensafely` CLI - see
[Running everything, start to finish](#running-everything-start-to-finish)
below for the exact commands.

1. **`generate_dataset`** runs `analysis/dataset_definition_events.py` through
   ehrQL *inside the OpenSAFELY backend*, producing `output/dataset/dataset.csv.gz`
   - one row per patient. This is the only step that touches real patient
   data directly - everything downstream runs locally against that CSV, in
   the `r:v2` Docker image.
2. **`descriptive_table1`** runs `analysis/descriptive_analysis.R`, building
   Table 1 (% of patients with gastroscopy, 2025).
3. **`modelling_cohorts`** runs
   `analysis/descriptive_analysis_modelling_cohorts.R`, building the 4
   per-symptom modelling cohorts, the pooled combined cohort, and a "%
   with endoscopy by predictor" sanity-check table.
4. **`generate_dataset_gp_reliability`** runs
   `analysis/dataset_definition_gp_reliability.py` through ehrQL, producing
   `output/dataset_gp_reliability/dataset.csv.gz` - a *different*
   population from step 1 (see
   [GP symptom-coding reliability indicator](#gp-symptom-coding-reliability-indicator-preliminary-analysis)
   below). Independent of steps 1-3.
5. **`gp_reliability_indicator`** runs `analysis/gp_reliability_indicator.R`,
   building the per-practice reliability indicator from step 4's output.
6. **`modelling_analysis`** runs `analysis/modelling_analysis.R`, which loads
   the cohorts from step 3 and the indicator from step 5, and fits the
   per-symptom multilevel models plus the all-symptoms combined model
   (optionally excluding low-reliability practices - see below).

Steps 2 and 3 both only depend on step 1, so either can run without the
other having run first; step 4 depends on nothing else and step 5 depends
only on step 4; step 6 depends on steps 3 and 5. `opensafely run run_all`
resolves this dependency graph for you - see below.

## File-by-file

### `project.yaml`
Defines the OpenSAFELY pipeline: 6 actions (see [Run order](#run-order)
above for the dependency graph), each declaring its `needs:` (so
`opensafely run run_all` can resolve the order itself) and its outputs.
Every output is currently declared `highly_sensitive` rather than
`moderately_sensitive`, including the R scripts' CSV/`.xls` tables - none
of them have been through disclosure control / redaction review yet, so
none should be treated as safe to release off the backend until that
review happens and the relevant entries are downgraded.

### `analysis/ehrql_helpers.py`
Shared module (plain Python import, not a `project.yaml` action) used by
both ehrQL dataset definitions below: the population-eligibility window
and checks (2021-2025, 18+, alive, registered), the symptom/endoscopy
codelists, and the windowed-existence-check/registration-resolution
helper functions. Kept in one place so e.g. the registration tie-break
policy or a codelist only needs changing once, rather than drifting
between the two dataset definitions.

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
The ehrQL dataset definition - the only file in this project that actually
runs inside the OpenSAFELY backend; everything downstream runs locally
against its CSV output. Defines the study population (aged 18+, alive,
registered, and with at least one qualifying 2025 symptom presentation) and
produces a single `dataset.csv.gz`, one row per patient, containing:
- Patient-level demographics: sex, DOB, IMD, rural-urban classification,
  and a shared ethnicity labelling scheme used consistently across both
  `gp_ethnicity` and `ethnicity_from_sus`.
- One column group suffixed `_any`: the Table 1 cohort - each patient's
  first 2025 presentation of *any* of the 4 symptoms (`index_date_any`,
  `symptom_category_any`), their outcome/practice/STP as of that date.
- Four column groups, one per symptom category, each suffixed
  `_<category>` (e.g. `_dysphagia`): that category's own first 2025
  presentation and everything derived from it (outcome flags, prior-3-month
  exclusion flags, practice/STP as of that date) - computed completely
  independently of the `_any` group, since a patient's first presentation
  of one specific symptom is not necessarily their first presentation of
  any symptom.

Every derived column is a windowed existence/aggregate check anchored on a
single per-patient scalar date (`first_for_patient()`, then
`.where(date.is_on_or_between(...)).exists_for_patient()`) - the documented,
supported ehrQL pattern for this kind of logic without
`add_event_table()`/multi-row extraction. Registration-as-of-a-date
resolves ties (more than one registration active on the index date)
deterministically, by latest `start_date` - a change from the project's
earlier random-allocation approach, which relied on a per-row client-side
RNG that ehrQL doesn't support.

### `dummy_data_generators/` and `dummy_tables/`
Local dummy-data plumbing only - **not** part of the real analysis. Each `.py`
file in `dummy_data_generators/` is a minimal ehrQL definition whose only job
is to tell `ehrql create-dummy-tables` a table's schema, so it can generate a
matching dummy CSV into `dummy_tables/`. Regenerate via
`dummy_data_generators/generate_dummy_data.sh`.

### `analysis/descriptive_analysis.R`
Builds **Table 1**: reads `output/dataset/dataset.csv.gz` directly (no
intermediate R file - everything it needs is already one row per patient)
and reports the % of patients with a gastroscopy within 2, 6, and 12 weeks
of their index presentation (side by side as "super columns": one shared
N, then n/% repeated per period), for the pooled 2025 cohort (`_any`
columns), stacked by symptom, age band, ethnicity (broad ONS 5-group),
deprivation, rural-urban (broad Urban/Rural), and practice/STP rate
quintiles - individual practice/STP rates are never shown. Also reports,
purely for information (Table 1 excludes no one), how many of its patients
WOULD be excluded under the same 3-month rules the modelling cohorts
apply - one row each for prior gastroscopy, prior same-symptom, and each
of the 4 individual symptom categories. Outputs
`output/table1_descriptive.csv` and a styled `.xls` (an HTML file saved
with an `.xls` extension, since `openxlsx`/`writexl` won't install in this
Docker image; Excel still opens it directly).

### `analysis/descriptive_analysis_modelling_cohorts.R`
Also reads `output/dataset/dataset.csv.gz` directly. For each symptom
category, selects that category's own `_<category>`-suffixed columns,
strips the suffix (so names match what `modelling_analysis.R` expects:
`endoscopy_within_6wk`, `prior_<category>_within_12wk`,
`practice_pseudo_id`, etc.), and filters to the modelling cohort (index date
present, excluding anyone with a recent prior gastroscopy or recent prior
same-symptom presentation) - no joins needed, since each category's index
date and every derived flag already live on the same row. Builds the
modelling predictors (month of presentation, age band, broad
ethnicity/rural-urban groupings) on top via the shared
`add_derived_predictors()` helper, then saves the 4 cohorts to
`output/modelling_cohorts.RData` for `modelling_analysis.R` to load directly
rather than rebuilding.

Also builds the **combined cohort** (`build_combined_cohort()`), used for
`modelling_analysis.R`'s all-symptoms combined model: the same pooled `_any`
columns Table 1 uses (first presentation of ANY of the 4 symptoms in 2025),
stripped of their `_any` suffix the same way, filtered only to exclude a
prior gastroscopy - deliberately NOT excluding a recent prior same-symptom
presentation, since with every symptom pooled there's no single "same
symptom" to exclude on (that history becomes a covariate instead - see
`modelling_analysis.R` below). Saved into the same
`output/modelling_cohorts.RData`, plus its own `output/combined_cohort.csv`
for a quick look.

Also produces a second descriptive table from the 4 per-symptom cohorts -
% of patients with an endoscopy, broken down by every predictor the
stratified models use, repeated per symptom cohort - as a
sparsity/separation sanity check (`output/modelling_cohort_descriptives.csv`/`.xls`):
this is how a completely-empty predictor level (e.g. no dysphagia patient
also had a recent weight_loss presentation) gets spotted before it causes a
model to fail.

### `analysis/modelling_analysis.R`
Loads the 4 pre-built per-symptom cohorts plus the combined cohort and fits
**four nested multilevel logistic models (GLMMs) per symptom category**
(16 models total: abdominal_pain, dysphagia, nausea_and_vomiting,
weight_loss_and_reduced_appetite x models 0-3), via
`run_models_for_symptom(symptom)` - each of that function's 4 models has its
full term list written out explicitly and is IDENTICAL for every symptom
(the only thing that varies per call is which cohort's data gets fit), so
it's easy to see what's in any one model at a glance and to run it for just
one symptom when developing, e.g. `run_models_for_symptom("dysphagia")`.
The four models progressively add:

| Model | Adds | Random effects |
|---|---|---|
| 0 baseline | month of presentation | practice intercept |
| 1 clinical | + age, sex, all 4 symptoms' prior-3mo flags | practice intercept |
| 2 demographic | + deprivation, rural-urban (broad), ethnicity (broad) | practice intercept |
| 3 stp | (same fixed effects as 2) | practice intercept + STP intercept |

The point of the sequence is to see how the between-practice variance shrinks
(or doesn't) as case-mix and local-system context are accounted for - that
comparison is the headline **GP practice variance summary table**
(`modelling_random_effects_variance.csv`/`.xls`, see below), rather than a
raw per-model variance dump.
Outputs: `modelling_fixed_effects.csv`, `modelling_random_effects_variance.csv`/`.xls`,
`modelling_summary.csv`, and `modelling_analysis_models.rds` (the fitted models).

Alongside the 16 stratified models, `run_combined_model(cohort)` fits the
same 4-stage build-up once more on the pooled `combined_cohort` (index date
= first presentation of ANY of the 4 symptoms in 2025), stored and reported
under `symptom_category == "combined"` in both `modelling_fixed_effects.csv`
and `modelling_summary.csv`, and as the first row of the GP practice
variance summary table below - it falls out of the same collection/tidying
loop as the 4 stratified symptoms, via `all_cohort_results`, so no separate
output files are needed. Two differences from the stratified models, both
because this cohort pools every symptom rather than being restricted to
one: (1) `symptom_category` (which of the 4 symptoms each patient's index
presentation actually was) is added as a covariate from model 1 onward,
alongside the same `prior_<category>_within_12wk` flags the stratified
models use; (2) the cohort was built with no same-symptom-in-prior-3-months
exclusion (see `build_combined_cohort()` above) - only a prior-gastroscopy
exclusion applies.

**GP practice variance summary** (`modelling_random_effects_variance.csv`,
plus a styled `.xls` with the same 2-row grouped header as Table 1): one
row per cohort (`combined` first, then each symptom category), one column
group per model stage (0-3), each with 4 sub-columns - computed from the
already-fitted `models` list, no refitting:
- `pct_variance_explained` - the standard "proportional change in
  variance" statistic: `(baseline_var - this_model_var) / baseline_var *
  100`, where `baseline_var` is that cohort's own model 0 practice
  variance. Always 0 for `0_baseline` itself.
- `practice_variance` - the raw practice random-intercept variance
  (`VarCorr(model)`, filtered to `grp == "practice_pseudo_id"` - model 3's
  STP variance is deliberately excluded from this table entirely).
- `modelled_prob_p25`/`modelled_prob_p75` - the modelled outcome
  probability (%) for a practice at the 25th/75th percentile of the
  between-practice distribution (assumed `Normal(0, practice_variance)`,
  per `glmer()`'s own modelling assumption), holding the model's reference
  patient profile (its fixed-effect intercept) fixed:
  `plogis(qnorm(percentile) * sqrt(practice_variance) + fixef(model)[["(Intercept)"]])`.
  Same `qnorm(percentile) * sd + intercept`, then `plogis()`, pattern used
  for this before, in
  [`An_2a_models_2.R`](https://github.com/rmjlrwh/DxWaitingTimes2/blob/main/R/An_2a_models_2.R).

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

Also holds the **`EXCLUDE_LOW_RELIABILITY_PRACTICES`** toggle (`FALSE` by
default), right after the cohorts are loaded: flip to `TRUE` and rerun to
fit all 4 stratified symptoms' models AND the combined model excluding
patients registered at a practice the GP reliability indicator below
flagged as inadequate - a single flag applied to every cohort (the 4
stratified ones and `combined_cohort`) before any model is fit. Compare
`modelling_summary.csv` and `modelling_random_effects_variance.csv` between
a `FALSE` and a `TRUE` run for the with-vs-without comparison.

### GP symptom-coding reliability indicator (preliminary analysis)
A different *population* from the rest of the pipeline: anyone with a
gastroscopy (HES APC/OP) in 2021-2025, not just patients with a 2025
red-flag symptom - addressing the concern that GP practices may
under-record symptoms in coded data (no free text is available to check
this directly). Two files, run before `modelling_analysis`:

- **`analysis/dataset_definition_gp_reliability.py`** - for each patient's
  first 2021-2025 gastroscopy, finds the most recent primary-care
  presentation "for any reason" in the 6 weeks before it (any
  `clinical_events` row, regardless of code - there's no dedicated
  consultation/appointment table usable here; the TPP schema's only
  candidate, `appointments`, needs a permission this project doesn't have
  and is documented as not yet reliable), treated as the presentation that
  prompted the referral. Then checks whether a relevant code was recorded
  between 3 months before that presentation and the gastroscopy itself.
  **Placeholder caveat**: the protocol calls for "a symptom (OG cancer
  related or non-specific) or a related diagnosis", but only the 4
  existing red-flag symptom codelists exist in this repo - there's no
  separate "non-specific symptoms"/"related diagnosis" codelist yet, so
  `RELEVANT_CODES` in this file currently just reuses the 4 red-flag
  codelists. Adding a real codelist later is a one-line change (see the
  comment above `RELEVANT_CODES` in the file).
- **`analysis/gp_reliability_indicator.R`** - groups that dataset by
  `practice_pseudo_id` and computes the % of patients with a relevant code
  recorded; practices at or above 50% are flagged
  `adequate_symptom_coding = TRUE`. Outputs
  `output/gp_reliability_indicator.csv`. A practice with zero qualifying
  patients (no row at all) is of unknown reliability, not treated as
  inadequate, when `modelling_analysis.R`'s toggle reads this file.

### `archive/`
Snapshots of earlier versions of the R scripts, kept whenever the modelling
approach changes substantially, in case an older approach needs revisiting.

### `output/`
Generated by the scripts above - never hand-edited, not something to read
history into. Includes the raw ehrQL extract (`output/dataset/dataset.csv.gz`)
and the final CSV/`.xls`/`.RData` tables.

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

All 4 steps are `project.yaml` actions (see [Run order](#run-order) above),
so the whole pipeline runs with one command from the project root:

```sh
opensafely run run_all
```

This runs fine under `opensafely run`'s default 4G per-job memory limit -
deliberately so. `generate_dataset`'s dummy-data generation
(`dataset.configure_dummy_data(population_size=3000, ...)` in
`dataset_definition_events.py`) is sized to fit comfortably within that
default, because CI (see below) always runs with it and has no way to
raise it - a config that only works with a higher `--memory` would pass
locally and then fail in CI.

`opensafely run run_all` resolves the dependency graph itself
(`generate_dataset` -> `descriptive_table1` + `modelling_cohorts` ->
`modelling_analysis`) and skips any action whose inputs haven't changed
since it last ran successfully. To force everything to rerun from scratch
even when nothing's changed (e.g. after only editing a script's comments,
which `opensafely run` won't detect as a reason to rerun):

```sh
opensafely run run_all --force-run
```

To run just one action (and whatever it transitively `needs:` that hasn't
run yet), name it instead of `run_all`, e.g.:

```sh
opensafely run modelling_analysis
```

Useful when iterating on just one script - `opensafely run modelling_cohorts`
reruns `descriptive_analysis_modelling_cohorts.R` without rerunning ehrQL
again if its output is already up to date.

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

- **Modelling outcome**: gastroscopy (via HES APCS/OPA procedure codes)
  within 6 weeks of presentation (`endoscopy_within_6wk`).
- **No multi-row-per-patient extraction**: the project doesn't have the
  `event_level_data` permission `add_event_table()` requires, so every
  column in `dataset.csv.gz` is one row per patient. Every "within N weeks"
  or "prior N weeks" flag is a windowed existence check anchored on a single
  per-patient index date (`first_for_patient()`), not a join across raw
  event rows.
- **Table 1 cohort**: every patient's first 2025 presentation of *any* of
  the 4 symptoms, pooled into one cohort (one row per patient). Outcome
  reported as % of patients with a gastroscopy within 2, 6, and 12 weeks of
  that index (not the model's own 6-week outcome specifically, though it's
  one of the three) - not a rate per presentation, and not stratified by
  year (the cohort is 2025-only by construction).
- **Modelling cohort**: stratified by symptom; one row per patient per
  symptom (their own first 2025 presentation of that symptom - found
  independently of the other 3 symptoms, not derived from Table 1's pooled
  index date), after the two 3-month exclusions above. A patient CAN appear
  in more than one symptom's cohort, with a different index date in each.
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
  model stages produces some small, sparse cohorts (e.g. dysphagia, ~300
  patients with the current `population_size=3000` dummy-data setting -
  see `dataset_definition_events.py`) that can fail to converge or hit
  complete separation on some predictor levels - expected to improve
  substantially on real data with much larger event counts per
  practice/STP.
