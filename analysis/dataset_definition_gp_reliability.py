# Preliminary analysis: a per-GP-practice "symptom-coding reliability"
# indicator, used to optionally exclude low-reliability practices from the
# main modelling as a sensitivity analysis (see the
# EXCLUDE_LOW_RELIABILITY_PRACTICES toggle in modelling_analysis.R). See
# docs/analysis-pipeline.md for the full design rationale.
#
# A different POPULATION from dataset_definition_events.py: anyone with a
# gastroscopy in 2021-2025, not just patients with a 2025 red-flag symptom
# - so this is its own ehrQL dataset definition/project.yaml action, not
# extra columns bolted onto the main dataset.
#
# One row per patient (no add_event_table() - same constraint as
# dataset_definition_events.py): for a patient's FIRST gastroscopy in
# 2021-2025, find the most recent primary-care presentation "for any
# reason" (any clinical_events row, no code filter - the closest proxy
# available; see docs/analysis-pipeline.md for why there's no dedicated
# consultation/appointment table usable here) in the 6 weeks before it,
# then check whether a relevant symptom/diagnosis code was recorded
# between 3 months before that presentation and the gastroscopy itself.

from ehrql import create_dataset, minimum_of, show

from ehrql.tables.tpp import apcs, opa_proc, clinical_events

from ehrql_helpers import (
    study_start,
    study_end,
    THREE_MONTHS_WEEKS,
    aged_18_or_older,
    is_alive,
    is_registered,
    endoscopy_codes,
    all_symptom_codes,
    backward_window,
    category_exists_between,
    resolve_registration,
)

SIX_WEEKS = 6

# First gastroscopy in 2021-2025 - the earlier of (first apcs endoscopy
# admission, first opa_proc endoscopy appointment); minimum_of() skips
# nulls, so a patient with only one of the two sources still gets a date.
first_apcs_endoscopy = apcs.where(
    apcs.admission_date.is_on_or_between(study_start, study_end)
    & apcs.all_procedures.contains_any_of(endoscopy_codes)
)
first_apcs_endoscopy_date = first_apcs_endoscopy.sort_by(
    first_apcs_endoscopy.admission_date
).first_for_patient().admission_date

first_opa_endoscopy = opa_proc.where(
    opa_proc.appointment_date.is_on_or_between(study_start, study_end)
    & (
        opa_proc.primary_procedure_code.is_in(endoscopy_codes)
        | opa_proc.procedure_code_2.is_in(endoscopy_codes)
    )
)
first_opa_endoscopy_date = first_opa_endoscopy.sort_by(
    first_opa_endoscopy.appointment_date
).first_for_patient().appointment_date

first_gastroscopy_date = minimum_of(first_apcs_endoscopy_date, first_opa_endoscopy_date)

# Most recent primary-care presentation "for any reason" (any clinical_events
# row, regardless of code) in the 6 weeks before the gastroscopy - presumed
# to be the presentation that prompted the referral.
six_weeks_before_start, six_weeks_before_end = backward_window(first_gastroscopy_date, SIX_WEEKS)
presentations_before_gastroscopy = clinical_events.where(
    clinical_events.date.is_on_or_between(six_weeks_before_start, six_weeks_before_end)
)
index_presentation_date = presentations_before_gastroscopy.sort_by(
    presentations_before_gastroscopy.date
).last_for_patient().date

dataset = create_dataset()
dataset.define_population(
    aged_18_or_older
    & is_alive
    & is_registered
    & first_gastroscopy_date.is_not_null()
    & index_presentation_date.is_not_null()
)
# Tuned empirically the same way as dataset_definition_events.py's - start
# small and raise only as far as fits opensafely run's default 4GB per-job
# limit (CI always runs with that default and has no way to override it).
dataset.configure_dummy_data(population_size=3000, timeout=300)

dataset.first_gastroscopy_date = first_gastroscopy_date
dataset.index_presentation_date = index_presentation_date

# PLACEHOLDER: the protocol calls for "a symptom (OG cancer related or
# non-specific) or a related diagnosis", but no codelist for "non-specific
# symptoms" or "related diagnosis" exists in this repo yet - only the 4
# red-flag symptom codelists (imported as all_symptom_codes). Using those
# alone for now; once a non-specific-symptoms/diagnosis codelist is added,
# union it into RELEVANT_CODES below (the one line below is the only
# change needed).
RELEVANT_CODES = all_symptom_codes
prior_start, _ = backward_window(index_presentation_date, THREE_MONTHS_WEEKS)
dataset.has_relevant_code = category_exists_between(RELEVANT_CODES, prior_start, first_gastroscopy_date)

registration, overlapping = resolve_registration(index_presentation_date)
dataset.practice_pseudo_id = registration.practice_pseudo_id
dataset.practice_stp = registration.practice_stp
dataset.overlapping_registration = overlapping

# Preview the dataset in the ehrQL debugger
show(dataset)
