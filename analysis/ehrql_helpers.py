# Shared ehrQL codelists and helper functions, used by both
# dataset_definition_events.py (the main red-flag-symptom analysis) and
# dataset_definition_gp_reliability.py (the GP symptom-coding reliability
# preliminary analysis) - kept in one place so e.g. the registration
# tie-break policy or a codelist only needs changing once. ehrQL runs each
# dataset definition as a standalone script, so this relies on plain
# Python import resolution (the script's own directory, where this file
# also lives, is on sys.path) rather than any package structure.
from ehrql import codelist_from_csv, days
from ehrql.tables.tpp import apcs, opa_proc, clinical_events, patients, practice_registrations

# study_start/study_end: the population-eligibility window shared by both
# analyses (2021-2025).
study_start = "2021-01-01"
study_end = "2025-12-31"

# "3 months" exclusion/lookback window, used throughout both analyses.
THREE_MONTHS_WEEKS = 12

# Study cohort: patients registered with a TPP practice, aged 18+ and alive,
# at study start
aged_18_or_older = patients.age_on(study_start) >= 18
is_alive = patients.is_alive_on(study_start)

# Keep registrations where all criteria are met:
# start_date is before study_end date
# patient is alive at start_date
# end_date is NOT before study_start date
is_registered = (
    practice_registrations
    .where(practice_registrations.start_date <= study_end)
    .where(patients.is_alive_on(practice_registrations.start_date))
    .except_where(practice_registrations.end_date < study_start)
    .exists_for_patient()
)

# ---- Codelists ----
# UGI endoscopy codelist - manually curated (not from OpenCodelists), so it
# lives in local_codelists/ rather than codelists/
# Codes are stored without the dot (e.g. "G141" not "G14.1"), matching the
# format apcs.all_procedures and opa_proc's procedure codes actually use.
endoscopy_codes = codelist_from_csv(
    "local_codelists/UGI endoscopy codes_RuthSwann_formatted.csv", column="Code"
)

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

# Symptom code lists also used for naming columns later
SYMPTOM_CODELISTS = {
    "abdominal_pain": abdominal_pain_codes,
    "dysphagia": dysphagia_codes,
    "nausea_and_vomiting": nausea_vomiting_codes,
    "weight_loss_and_reduced_appetite": weight_loss_codes,
}
all_symptom_codes = set().union(*SYMPTOM_CODELISTS.values())

# Urgent (fast-track/2-week-wait) suspected cancer referrals. The upstream
# codelist covers fast-track referrals for ALL cancer types, so filtering
# here to just upper GI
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

# ---- Helpers: windowed existence checks, patient-level y/n ----
# Every "within N weeks" flag is built from one of these three - each only
# ever returns exists_for_patient() (a single TRUE/FALSE per patient).
# "< N weeks" (not <= N weeks) is expressed as a window N*7-1 days wide.
def endoscopy_exists_between(start, end):
    apcs_match = apcs.where(
        apcs.admission_date.is_on_or_between(start, end)
        & apcs.all_procedures.contains_any_of(endoscopy_codes)
    ).exists_for_patient()
    opa_match = opa_proc.where(
        opa_proc.appointment_date.is_on_or_between(start, end)
        & (
            opa_proc.primary_procedure_code.is_in(endoscopy_codes)
            | opa_proc.procedure_code_2.is_in(endoscopy_codes)
        )
    ).exists_for_patient()
    return apcs_match | opa_match


def urgent_ugi_ref_exists_between(start, end):
    return clinical_events.where(
        clinical_events.snomedct_code.is_in(urgent_ugi_referral_codes)
        & clinical_events.date.is_on_or_between(start, end)
    ).exists_for_patient()


def category_exists_between(category_codes, start, end):
    return clinical_events.where(
        clinical_events.snomedct_code.is_in(category_codes)
        & clinical_events.date.is_on_or_between(start, end)
    ).exists_for_patient()


def forward_window(index_date, weeks_n):
    return index_date, index_date + days(7 * weeks_n - 1)


def backward_window(index_date, weeks_n):
    return index_date - days(7 * weeks_n - 1), index_date - days(1)


# Registration active on index_date, tie-broken deterministically by
# latest start_date where more than one is active
# (coded this way to work with ehrql's one-row-per-patient requirement)
def resolve_registration(index_date):
    active = (
        practice_registrations
        .where(practice_registrations.start_date <= index_date)
        .where(
            practice_registrations.end_date.is_after(index_date)
            | practice_registrations.end_date.is_null()
        )
    )
    chosen = active.sort_by(practice_registrations.start_date).last_for_patient()
    overlapping = active.count_for_patient() > 1
    return chosen, overlapping
