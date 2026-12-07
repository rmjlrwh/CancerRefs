# Import functions from OpenSafely ehrQL
from ehrql import case, codelist_from_csv, create_dataset, maximum_of, show, when, years

# Import dummy data from OpenSafely ehrQL
from ehrql.tables.tpp import (
    patients,
    practice_registrations,
    addresses,
    clinical_events,
    ethnicity_from_sus,
)

# Shared with dataset_definition_gp_reliability.py (the GP symptom-coding
# reliability preliminary analysis) - the population-eligibility window,
# the symptom/endoscopy codelists, and the windowed-existence-check/
# registration-resolution helpers all live there so both analyses stay in
# sync (e.g. the registration tie-break policy only needs changing once).
from ehrql_helpers import (
    study_start,
    THREE_MONTHS_WEEKS,
    aged_18_or_older,
    is_alive,
    is_registered,
    endoscopy_codes,
    dysphagia_codes,
    abdominal_pain_codes,
    nausea_vomiting_codes,
    weight_loss_codes,
    SYMPTOM_CODELISTS,
    all_symptom_codes,
    endoscopy_exists_between,
    urgent_ugi_ref_exists_between,
    category_exists_between,
    forward_window,
    backward_window,
    resolve_registration,
)

# Every column below is a one-row-per-patient (patient-level) value, built by
# reducing each symptom/endoscopy/referral/registration table down with
# first_for_patient()/exists_for_patient()/etc. See docs/analysis-pipeline.md

# year_start/year_end: the window each patient's index presentation(s) must
# fall in - always 2025 (see docs/analysis-pipeline.md for why). study_start
# (used below for the address-as-of-study-start lookup) and the
# population-eligibility checks (2021-2025) come from ehrql_helpers.
year_start = "2025-01-01"
year_end = "2025-12-31"

# Thresholds for "within N weeks" flags depending on gastroscopy definition
THRESHOLDS_WEEKS = (2, 4, 6, 8, 16)

date_of_death = patients.date_of_death
date_aged_18 = patients.date_of_birth + years(18)

# ---- Index presentation: first qualifying presentation of ANY symptom in
# 2025, pooled across all 4 categories - this is Table 1's population
# And will be used for combined model
first_any_symptom_event = (
    clinical_events
    .where(clinical_events.snomedct_code.is_in(all_symptom_codes))
    .where(clinical_events.date.is_on_or_between(year_start, year_end))
)
first_any_symptom_event = first_any_symptom_event.sort_by(
    first_any_symptom_event.date
).first_for_patient()
index_date_any = first_any_symptom_event.date

dataset = create_dataset()
dataset.define_population(
    aged_18_or_older & is_alive & is_registered & index_date_any.is_not_null()
)
# Default dummy population is only 10 patients, so this sets bigger size.
# 3,000 is the largest size that reliably completes within the default
# 4GB, locally and in CI
dataset.configure_dummy_data(population_size=3000, timeout=300)

# Demographic/derived-date columns for the study cohort
dataset.date_aged_18 = date_aged_18
dataset.date_of_death = date_of_death
dataset.sex = patients.sex
dataset.date_of_birth = patients.date_of_birth

# addresses is multi-row-per-patient (patients can move), so for a single
# patient-level column we need one address per patient. for_patient_on() is
# ehrql's own built-in method for this: it picks the most likely correct
# registered address as of the given date (preferring an address with a
# known postcode, then most recent, then longest duration)
address_at_study_start = addresses.for_patient_on(study_start)
dataset.imd_rounded = address_at_study_start.imd_rounded
dataset.rural_urban_classification = address_at_study_start.rural_urban_classification

# Ethnicity, from two separate sources - both labelled using the same
# 16+1(+1) scheme, built once here and shared by both, so gp_ethnicity and
# ethnicity_from_sus are directly comparable downstream without any
# relabelling in the R analysis files.
#
# Categories 1-17 are the official "Ethnic Category Code 2001" 16+1 scheme
# (https://www.opencodelists.org/codelist/opensafely/ethnicity/2020-04-27/);
# 18 ("Missing") is added here, for patients with no usable ethnicity
# information from a given source at all - distinct from 17 ("Not stated"),
# which is a genuine recorded code meaning the patient was asked and
# declined/wasn't recorded as stating one.
ETHNICITY_GROUP_NAMES = {
    1: "White British",
    2: "White Irish",
    3: "Other White",
    4: "White and Caribbean",
    5: "White and African",
    6: "White and Asian",
    7: "Other mixed",
    8: "Indian",
    9: "Pakistani",
    10: "Bangladeshi",
    11: "Other South Asian",
    12: "Caribbean",
    13: "African",
    14: "Other Black",
    15: "Chinese",
    16: "All other ethnic groups",
    17: "Not stated",
}
ETHNICITY_LABELS = {str(n): f"{n} - {name}" for n, name in ETHNICITY_GROUP_NAMES.items()}
ETHNICITY_MISSING_LABEL = "18 - Missing"

# 1. ethnicity_from_sus: a backend table that's already precomputed for us -
# it's the most frequently used national ethnicity code (2001 census 16+1
# categories, A-S) for each patient across SUS's APCS/EC/OPA tables, with
# ties already broken by "order alphabetically, use the last".
# https://docs.opensafely.org/ehrql/reference/schemas/tpp/#ethnicity_from_sus
#
# The letters A-S (skipping I,O,Q,T,U,V,W,X,Y) are the same 16 categories
# above, in the same order (1=White British=A, 2=White Irish=B, ...,
# 16=All other ethnic groups=S). Category 17 ("Not stated") is NOT
# reachable here, structurally: ehrql's own documentation for
# ethnicity_from_sus says codes beginning Z ("Not stated") and 99 ("Not
# known") are excluded before this column is even populated - so unlike
# gp_ethnicity below, there's no "Not stated" case to map, only "Missing"
# for a NULL code.
SUS_LETTER_TO_NUMBER = dict(zip("ABCDEFGHJKLMNPRS", range(1, 17)))
dataset.ethnicity_from_sus = case(
    *[
        when(ethnicity_from_sus.code == letter).then(ETHNICITY_LABELS[str(number)])
        for letter, number in SUS_LETTER_TO_NUMBER.items()
    ],
    otherwise=ETHNICITY_MISSING_LABEL,
)

# 2. gp_ethnicity: the equivalent derived from GP-recorded clinical_events
# using the OpenSAFELY ethnicity SNOMED codelist. Grouping_16 gives the same
# 16 categories as ethnicity_from_sus above (confirmed against the
# codelist's published category labels, and directly checked against the
# actual codelist CSV: only Grouping_16 values 1-16 occur in it - no code
# in this specific codelist maps to 17 ("Not stated"), even though that
# category exists in the general NHS classification scheme, so no patient
# can actually be coded as 17 via this source with the current codelist -
# kept in ETHNICITY_LABELS anyway in case a future codelist version adds
# it), so we use that column rather than Grouping_6.
# https://www.opencodelists.org/codelist/opensafely/ethnicity/2020-04-27/
#
# ehrql has no built-in "most common value" aggregation, so this is built
# manually: count how many of each patient's ethnicity-coded clinical_events
# fall into each of the categories actually present in the codelist, using
# ALL such records ever recorded for the patient in TPP (no date
# restriction, and clinical_events isn't scoped to a specific practice to
# begin with). The category with the highest count wins; ties are broken by
# taking the highest-numbered category (mirroring ethnicity_from_sus's
# "alphabetically last" rule, since the numbering follows the same order as
# the SUS letters).
ethnicity_codes = codelist_from_csv(
    "codelists/opensafely-ethnicity.csv", column="Code", category_column="Grouping_16"
)
ethnicity_categories = sorted(set(ethnicity_codes.values()), key=int)

gp_ethnicity_events = clinical_events.where(
    clinical_events.ctv3_code.is_in(ethnicity_codes)
)
category_counts = {
    category: gp_ethnicity_events.where(
        gp_ethnicity_events.ctv3_code.to_category(ethnicity_codes) == category
    ).count_for_patient()
    for category in ethnicity_categories
}
max_category_count = maximum_of(*category_counts.values())

most_common_category_label = case(
    *[
        when(category_counts[category] == max_category_count).then(
            ETHNICITY_LABELS[category]
        )
        for category in sorted(ethnicity_categories, key=int, reverse=True)
    ]
)
dataset.gp_ethnicity = case(
    when(max_category_count > 0).then(most_common_category_label),
    otherwise=ETHNICITY_MISSING_LABEL,
)

# ---- Table 1's pooled cohort: first presentation of ANY symptom in 2025 ----
# Table 1 itself isn't restricted by the prior-gastroscopy/prior-same-symptom
# flags below (unlike the per-category modelling cohorts) - they're only
# computed here so Table 1 can report how many patients they WOULD exclude.
dataset.symptom_category_any = case(
    when(first_any_symptom_event.snomedct_code.is_in(dysphagia_codes)).then("dysphagia"),
    when(first_any_symptom_event.snomedct_code.is_in(abdominal_pain_codes)).then("abdominal_pain"),
    when(first_any_symptom_event.snomedct_code.is_in(nausea_vomiting_codes)).then("nausea_and_vomiting"),
    when(first_any_symptom_event.snomedct_code.is_in(weight_loss_codes)).then("weight_loss_and_reduced_appetite"),
)
dataset.index_date_any = index_date_any
dataset.age_at_presentation_any = patients.age_on(index_date_any)

for wk in THRESHOLDS_WEEKS:
    start, end = forward_window(index_date_any, wk)
    setattr(dataset, f"endoscopy_within_{wk}wk_any", endoscopy_exists_between(start, end))

# Table 1 also reports a 12-week follow-up, which isn't one of
# THRESHOLDS_WEEKS used everywhere else - added as a standalone column
# rather than extending THRESHOLDS_WEEKS, so the per-category modelling
# columns below aren't affected.
start_12wk_any, end_12wk_any = forward_window(index_date_any, 12)
dataset.endoscopy_within_12wk_any = endoscopy_exists_between(start_12wk_any, end_12wk_any)

# Informational only - Table 1 doesn't exclude anyone, but it does report
# how many of its patients WOULD be excluded under the same 3-month rules
# the modelling cohorts apply (see the per-category loop below), anchored
# on index_date_any and, for the same-symptom check, whichever category
# symptom_category_any actually matched.
prior_start_any, prior_end_any = backward_window(index_date_any, THREE_MONTHS_WEEKS)
dataset.prior_gastroscopy_within_12wk_any = endoscopy_exists_between(prior_start_any, prior_end_any)
dataset.prior_same_symptom_within_12wk_any = case(
    when(first_any_symptom_event.snomedct_code.is_in(dysphagia_codes)).then(
        category_exists_between(dysphagia_codes, prior_start_any, prior_end_any)
    ),
    when(first_any_symptom_event.snomedct_code.is_in(abdominal_pain_codes)).then(
        category_exists_between(abdominal_pain_codes, prior_start_any, prior_end_any)
    ),
    when(first_any_symptom_event.snomedct_code.is_in(nausea_vomiting_codes)).then(
        category_exists_between(nausea_vomiting_codes, prior_start_any, prior_end_any)
    ),
    when(first_any_symptom_event.snomedct_code.is_in(weight_loss_codes)).then(
        category_exists_between(weight_loss_codes, prior_start_any, prior_end_any)
    ),
)
# Same informational idea, broken out by category rather than collapsed to
# "same symptom" - did this patient have a prior presentation of THIS
# specific category (regardless of which category their index presentation
# itself was) in the 12 weeks before index_date_any.
for category, category_codes in SYMPTOM_CODELISTS.items():
    setattr(
        dataset,
        f"prior_{category}_within_12wk_any",
        category_exists_between(category_codes, prior_start_any, prior_end_any),
    )

registration_any, overlapping_any = resolve_registration(index_date_any)
dataset.practice_pseudo_id_any = registration_any.practice_pseudo_id
dataset.practice_stp_any = registration_any.practice_stp
dataset.practice_nuts1_region_name_any = registration_any.practice_nuts1_region_name
dataset.overlapping_registration_any = overlapping_any

# ---- Modelling cohorts: one independent index date PER symptom cohort ----
# Each category's index date is that category's OWN first 2025
for category, category_codes in SYMPTOM_CODELISTS.items():
    category_events_2025 = clinical_events.where(
        clinical_events.snomedct_code.is_in(category_codes)
        & clinical_events.date.is_on_or_between(year_start, year_end)
    )
    index_date = category_events_2025.sort_by(category_events_2025.date).first_for_patient().date
    setattr(dataset, f"index_date_{category}", index_date)
    setattr(dataset, f"age_at_presentation_{category}", patients.age_on(index_date))

    for wk in THRESHOLDS_WEEKS:
        start, end = forward_window(index_date, wk)
        setattr(dataset, f"endoscopy_within_{wk}wk_{category}", endoscopy_exists_between(start, end))
        setattr(dataset, f"urgent_ugi_ref_within_{wk}wk_{category}", urgent_ugi_ref_exists_between(start, end))

    prior_start, prior_end = backward_window(index_date, THREE_MONTHS_WEEKS)
    setattr(
        dataset,
        f"prior_gastroscopy_within_12wk_{category}",
        endoscopy_exists_between(prior_start, prior_end),
    )
    # All 4 categories' own prior_<category>_within_12wk flags, INCLUDING
    # this category's own (see modelling_analysis.R for why that's
    # deliberate, not an oversight).
    for other_category, other_codes in SYMPTOM_CODELISTS.items():
        setattr(
            dataset,
            f"prior_{other_category}_within_12wk_{category}",
            category_exists_between(other_codes, prior_start, prior_end),
        )

    registration, overlapping = resolve_registration(index_date)
    setattr(dataset, f"practice_pseudo_id_{category}", registration.practice_pseudo_id)
    setattr(dataset, f"practice_stp_{category}", registration.practice_stp)
    setattr(dataset, f"practice_nuts1_region_name_{category}", registration.practice_nuts1_region_name)
    setattr(dataset, f"overlapping_registration_{category}", overlapping)

# Preview the dataset in the ehrQL debugger
show(dataset)
