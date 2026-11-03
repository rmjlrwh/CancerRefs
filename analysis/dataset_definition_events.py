# Import functions from OpenSafely ehrQL
from ehrql import case, claim_permissions, codelist_from_csv, create_dataset, maximum_of, show, when, years

# Import dummy data from OpenSafely ehrQL
from ehrql.tables.tpp import (
    patients,
    practice_registrations,
    addresses,
    apcs,
    opa_proc,
    clinical_events,
    ethnicity_from_sus,
)

# add_event_table() (used below) is a restricted, experimental ehrQL feature -
# see https://docs.opensafely.org/ehrql/explanation/event-level-data/
# claim_permissions() only unlocks it for LOCAL DUMMY DATA. It will NOT work
# against real patient data unless OpenSAFELY has actually granted your
# project the "event_level_data" permission.
claim_permissions("event_level_data")

study_start = "2021-01-01"
study_end = "2025-12-31"

# Study cohort: patients registered with a TPP practice, aged 18+ and alive,
# at study start
aged_18_or_older = patients.age_on(study_start) >= 18
is_alive = patients.is_alive_on(study_start)
date_of_death = patients.date_of_death
date_aged_18 = patients.date_of_birth + years(18)

# Keep registrations where all criteria are met:
# start_date is before study_end date
# patient is alive at start_date
# end_date is NOT before study_start date
# (age 18+ is checked at the patient level via aged_18_or_older above, not
# per-registration - a per-registration age_on(start_date) >= 18 check was
# tried here but made ehrQL's dummy data generators unable to produce any
# matching patients at all, regardless of population size; it would work
# fine against real data, but blocks all local dummy-data testing)
is_registered = (
    practice_registrations
    .where(practice_registrations.start_date <= study_end)
    .where(patients.is_alive_on(practice_registrations.start_date))
    .except_where(practice_registrations.end_date < study_start)
    .exists_for_patient()
)

dataset = create_dataset()
dataset.define_population(aged_18_or_older & is_alive & is_registered)
# Default dummy population is only 10 patients. Bigger sizes (1,000,000,
# then 100,000) were tried but ran out of memory under opensafely run's
# default 4GB per-job limit - raising the limit (`opensafely run --memory
# 8G`) works locally, but CI (.github/workflows/test_runner.yaml, via
# opensafely-core/research-action) always runs with the default 4GB and
# has no way to override it, so a population size that needs more than
# that will pass locally and then fail in CI. 20,000 is the largest size
# that reliably completes within the default 4GB, locally and in CI, so
# that's what's set here - that gives small but non-empty per-symptom
# modelling cohorts (dysphagia's is the smallest, ~90 patients with dummy
# data); see the "Known limitation" note in docs/analysis-pipeline.md.
dataset.configure_dummy_data(population_size=20000, timeout=300)

# Demographic/derived-date columns for the study cohort
dataset.date_aged_18 = date_aged_18
dataset.date_of_death = date_of_death
# sex and date_of_birth - needed for the age/sex direct-standardization
# comparisons in analysis/adjusted_analysis.R (age is computed per symptom
# event, not as a single patient-level value, since the same patient's age
# differs across their different symptom events).
dataset.sex = patients.sex
dataset.date_of_birth = patients.date_of_birth

# addresses is multi-row-per-patient (patients can move), so for a single
# patient-level column we need one address per patient. for_patient_on() is
# ehrql's own built-in method for this: it picks the most likely correct
# registered address as of the given date (preferring an address with a
# known postcode, then most recent, then longest duration) rather than us
# writing ad hoc sort_by/first_for_patient logic ourselves.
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

# UGI endoscopy codelist - manually curated (not from OpenCodelists), so it
# lives in local_codelists/ rather than codelists/ - keeping it out of
# codelists/ is what stops `opensafely codelists check`/`update` (which
# only know about codelists/codelists.txt-tracked files) from treating it
# as an unexpected addition or clobbering it.
# Codes are stored without the dot (e.g. "G141" not "G14.1"), matching the
# format apcs.all_procedures and opa_proc's procedure codes actually use.
endoscopy_codes = codelist_from_csv(
    "local_codelists/UGI endoscopy codes_RuthSwann_formatted.csv", column="Code"
)

# All apcs events falling within the study period that also involved a UGI
# endoscopy procedure. apcs.all_procedures packs multiple OPCS-4 codes into
# one string field, so membership must be checked with .contains_any_of()
# rather than .is_in() (ehrql raises a TypeError if you try .is_in() on it).
# Because this is built from `apcs` (not aggregated with e.g.
# .first_for_patient()), every matching row for every patient is kept - this
# is genuinely multi-row-per-patient output.
apcs_in_period = apcs.where(
    apcs.admission_date.is_on_or_between(study_start, study_end)
    & apcs.all_procedures.contains_any_of(endoscopy_codes)
)

# add_event_table() automatically restricts these events to patients in
# dataset's population (the 18+/alive cohort defined above) - you don't need
# to filter apcs_in_period by patient again.
dataset.add_event_table(
    "apcs_events",
    admission_date=apcs_in_period.admission_date,
    discharge_date=apcs_in_period.discharge_date,
    admission_method=apcs_in_period.admission_method,
    discharge_destination=apcs_in_period.discharge_destination,
    primary_diagnosis=apcs_in_period.primary_diagnosis,
    secondary_diagnosis=apcs_in_period.secondary_diagnosis,
    all_procedures=apcs_in_period.all_procedures,
)
# Add further columns the same way if you need them, e.g.:
# dataset.apcs_events.all_diagnoses = apcs_in_period.all_diagnoses

# All opa (outpatient appointment) events with a UGI endoscopy procedure,
# falling within the study period. `opa` itself has no procedure code column,
# so this now comes from `opa_proc` instead - each row there records up to
# two discrete OPCS-4 codes (primary_procedure_code, procedure_code_2), so
# both are checked with .is_in() (a plain single-code column, unlike
# apcs.all_procedures above). Same multi-row-per-patient pattern as
# apcs_events, automatically restricted to the dataset's population.
opa_proc_in_period = opa_proc.where(
    opa_proc.appointment_date.is_on_or_between(study_start, study_end)
    & (
        opa_proc.primary_procedure_code.is_in(endoscopy_codes)
        | opa_proc.procedure_code_2.is_in(endoscopy_codes)
    )
)

dataset.add_event_table(
    "opa_events",
    appointment_date=opa_proc_in_period.appointment_date,
    primary_procedure_code=opa_proc_in_period.primary_procedure_code,
    procedure_code_2=opa_proc_in_period.procedure_code_2,
)
# Add further columns the same way if you need them, e.g.:
# dataset.opa_events.referral_request_received_date = opa_proc_in_period.referral_request_received_date

# Symptom codelists - see codelists/codelists.txt for the source URLs
dysphagia_codes = codelist_from_csv(
    "codelists/nhsd-primary-care-domain-refsets-dysphag_cod.csv", column="code"
)
abdominal_pain_codes = codelist_from_csv(
    "codelists/opensafely-symptoms-abdominal-pain.csv", column="code"
)
nausea_vomiting_codes = codelist_from_csv(
    "codelists/opensafely-symptoms-nausea-and-vomiting.csv", column="code"
)
weight_loss_codes = codelist_from_csv(
    "codelists/opensafely-symptoms-weight-loss-and-reduced-appetite.csv", column="code"
)
symptom_codes = (
    set(dysphagia_codes)
    | set(abdominal_pain_codes)
    | set(nausea_vomiting_codes)
    | set(weight_loss_codes)
)

# All clinical_events matching any of the above symptom codelists, falling
# within the study period, same pattern as apcs_events/opa_events above -
# full multi-row-per-patient output, automatically restricted to the
# dataset's population.
symptoms_in_period = clinical_events.where(
    clinical_events.snomedct_code.is_in(symptom_codes)
    & clinical_events.date.is_on_or_between(study_start, study_end)
)

dataset.add_event_table(
    "symptoms_events",
    date=symptoms_in_period.date,
    snomedct_code=symptoms_in_period.snomedct_code,
    symptom_category=case(
        when(symptoms_in_period.snomedct_code.is_in(dysphagia_codes)).then("dysphagia"),
        when(symptoms_in_period.snomedct_code.is_in(abdominal_pain_codes)).then("abdominal_pain"),
        when(symptoms_in_period.snomedct_code.is_in(nausea_vomiting_codes)).then("nausea_and_vomiting"),
        when(symptoms_in_period.snomedct_code.is_in(weight_loss_codes)).then("weight_loss_and_reduced_appetite"),
    ),
)

# Urgent (fast-track/2-week-wait) suspected cancer referrals. The upstream
# codelist covers fast-track referrals for ALL cancer types (skin,
# gynaecological, breast, colorectal, lung, etc.) - only one of its 14 codes
# is specific to upper GI cancer, so rather than editing the tracked
# codelist file itself, filter it down here by its term text.
fast_track_cancer_referral_codes = codelist_from_csv(
    "codelists/nhsd-primary-care-domain-refsets-ftcanref_cod.csv",
    column="code",
    category_column="term",
)
urgent_ugi_referral_codes = [
    code
    for code, term in fast_track_cancer_referral_codes.items()
    if "upper gastrointestinal" in term.lower()
]

# All urgent UGI cancer referral events falling within the study period,
# same pattern as symptoms_events above - full multi-row-per-patient output,
# automatically restricted to the dataset's population.
urgent_ugi_refs_in_period = clinical_events.where(
    clinical_events.snomedct_code.is_in(urgent_ugi_referral_codes)
    & clinical_events.date.is_on_or_between(study_start, study_end)
)

dataset.add_event_table(
    "urgent_ugi_refs_events",
    date=urgent_ugi_refs_in_period.date,
    snomedct_code=urgent_ugi_refs_in_period.snomedct_code,
)

# All practice registrations for patients in the dataset - no date/code
# filtering, just the raw registration history (unlike is_registered above,
# which only checks existence for the population definition, this keeps
# every registration row and its actual details). Same multi-row-per-patient
# pattern as the other event tables, automatically restricted to the
# dataset's population.
dataset.add_event_table(
    "practice_registrations_events",
    practice_pseudo_id=practice_registrations.practice_pseudo_id,
    start_date=practice_registrations.start_date,
    end_date=practice_registrations.end_date,
    practice_stp=practice_registrations.practice_stp,
    practice_nuts1_region_name=practice_registrations.practice_nuts1_region_name,
)

# Preview all outputs in the ehrQL debugger
show(dataset)
show(dataset.apcs_events)
show(dataset.opa_events)
show(dataset.symptoms_events)
show(dataset.urgent_ugi_refs_events)
show(dataset.practice_registrations_events)
