# Generate intermediate tables for analysis

# Install packages
install.packages("languageserver")

library(tidyverse)

# Read the endoscopy event tables produced by dataset_definition_events.py
# (see project.yaml's generate_dataset action for how these are produced).
# col_types is specified explicitly rather than left to readr's guessing: with
# dummy data, some of these tables can come back with zero rows (e.g.
# urgent_ugi_refs_events below, given how few dummy events match its very
# specific codelist), and readr can't infer a column's type from no data at
# all, so patient_id/dates would silently come back as character instead of
# double/Date - which then breaks the joins further down.
apcs_events <- read_csv(
  "output/dataset/apcs_events.csv.gz",
  col_types = cols(
    patient_id = col_double(),
    admission_date = col_date(),
    discharge_date = col_date(),
    .default = col_character()
  )
)
opa_events <- read_csv(
  "output/dataset/opa_events.csv.gz",
  col_types = cols(
    patient_id = col_double(),
    appointment_date = col_date(),
    .default = col_character()
  )
)

# Combine all endoscopy events (apcs admissions and opa appointments) into
# one table. apcs and opa have different column layouts - apcs is a hospital
# admission with an admission_date and a single all_procedures string that
# may contain multiple OPCS-4 codes; opa is an outpatient appointment with
# an appointment_date and up to two discrete procedure codes (either slot
# may be the one that actually matched the endoscopy codelist, and the
# other can be blank, so both are kept) - so each is reshaped to a common
# minimal schema before combining: patient_id, source, event_date,
# procedure_codes.
apcs_endoscopy <- apcs_events %>%
  transmute(
    patient_id,
    source = "apcs",
    event_date = admission_date,
    procedure_codes = all_procedures
  )

opa_endoscopy <- opa_events %>%
  rowwise() %>%
  mutate(
    procedure_codes = paste(
      na.omit(c(primary_procedure_code, procedure_code_2)),
      collapse = ","
    )
  ) %>%
  ungroup() %>%
  transmute(
    patient_id,
    source = "opa",
    event_date = appointment_date,
    procedure_codes
  )

endoscopy_events <- bind_rows(apcs_endoscopy, opa_endoscopy) %>%
  arrange(patient_id, event_date)

write_csv(endoscopy_events, "output/endoscopy_events.csv")

# For each symptom event, find the date of the first later event of another
# kind (endoscopy, urgent UGI referral) for the same patient, then flag
# whether that gap was under each of several week thresholds. Both steps
# below follow this same pattern, so it's written once as a helper:
#  - the join uses dplyr's `closest()` rolling-join helper: for each row in
#    `symptoms_events`, among all rows in the other table for the same
#    patient with a date strictly after the symptom date, it keeps only the
#    closest (i.e. earliest) one - exactly "the first X occurring after".
#    Patients/symptoms with no qualifying later event get NA, not dropped,
#    since this is a left_join.
#  - the weeks-to-event and each "within N weeks" flag are then derived from
#    that joined date.
add_first_event_after_flags <- function(symptoms,
                                         other_events,
                                         prefix,
                                         thresholds_weeks = c(2, 4, 6, 8, 16)) {
  event_date_col <- paste0(prefix, "_date")
  weeks_col <- paste0(prefix, "_weeks")

  symptoms <- symptoms %>%
    left_join(
      other_events %>% rename(!!event_date_col := event_date),
      by = join_by(patient_id, closest(date < !!sym(event_date_col)))
    ) %>%
    mutate(!!weeks_col := as.numeric(.data[[event_date_col]] - date) / 7)

  for (wk in thresholds_weeks) {
    flag_col <- paste0(prefix, "_within_", wk, "wk")
    symptoms <- symptoms %>%
      mutate(!!flag_col := !is.na(.data[[weeks_col]]) & .data[[weeks_col]] < wk)
  }
  symptoms
}

symptoms_events <- read_csv(
  "output/dataset/symptoms_events.csv.gz",
  col_types = cols(
    patient_id = col_double(),
    date = col_date(),
    snomedct_code = col_double(),
    .default = col_character()
  )
)
urgent_ugi_refs_events <- read_csv(
  "output/dataset/urgent_ugi_refs_events.csv.gz",
  col_types = cols(
    patient_id = col_double(),
    date = col_date(),
    snomedct_code = col_double(),
    .default = col_character()
  )
)

symptoms_events <- symptoms_events %>%
  add_first_event_after_flags(
    endoscopy_events %>% select(patient_id, event_date),
    prefix = "endoscopy"
  ) %>%
  add_first_event_after_flags(
    urgent_ugi_refs_events %>% transmute(patient_id, event_date = date),
    prefix = "urgent_ugi_ref"
  )

write_csv(symptoms_events, "output/symptoms_events_with_timing.csv")

# View (guarded: View() errors when the script runs non-interactively, e.g.
# via `opensafely run` or `Rscript` - it only works in a live session)
# if (interactive()) {
#   View(read_csv("output/symptoms_events_with_timing.csv"))
# }

# # view the practice-level registrations table
# if (interactive()) {
#   View(read_csv("output/dataset/practice_registrations_events.csv.gz"))
# }

# Read in practice registrations table
# (fixed: the real output is gzipped, and its date columns are named
# start_date/end_date, not registration_date/deregistration_date - see the
# add_event_table("practice_registrations_events", ...) call in
# dataset_definition_events.py for the actual column names)
practice_registrations_events <- read_csv(
  "output/dataset/practice_registrations_events.csv.gz",
  col_types = cols(
    patient_id = col_double(),
    start_date = col_date(),
    end_date = col_date(),
    .default = col_character()
  )
)


# Check whether there are any patients with multiple registrations
# Currently there are not multiple registrations because of the background dummy_data generation,
# when run via project.yaml
multiple_registrations <- practice_registrations_events %>%
  group_by(patient_id) %>%
  summarise(registration_count = n()) %>%
  filter(registration_count > 1)

# if (interactive()) {
#  View(multiple_registrations)
# }

# =====================================================================
# TEMPORARY TEST DATA - delete or comment out once done testing.
# Overrides symptoms_events/practice_registrations_events with a small
# hand-crafted example covering the cases the join below needs to handle:
#   patient 1: two OVERLAPPING registrations (100: 2020-01-01 to 2021-12-31,
#     200: 2021-01-01 onward) - symptom date 2021-06-15 falls in the overlap,
#     so should get overlapping_registration = TRUE and a random practice.
#   patient 2: two SEQUENTIAL, non-overlapping registrations - symptom date
#     2016-06-01 falls only within the first, so a single clean match.
#   patient 3: one ONGOING registration (NA end_date) - symptom date
#     2023-01-01 falls within it; checks NA end_date is preserved correctly.
#   patient 4: registration ends 2018-12-31, symptom date 2019-06-01 is
#     after that with no new registration - a GAP, so zero matches.
# symptoms_events <- tribble(
#   ~patient_id, ~date,
#   1,           as.Date("2021-06-15"),
#   2,           as.Date("2016-06-01"),
#   3,           as.Date("2023-01-01"),
#   4,           as.Date("2019-06-01")
# )

# practice_registrations_events <- tribble(
#   ~patient_id, ~practice_pseudo_id, ~start_date,           ~end_date,             ~practice_stp, ~practice_nuts1_region_name,
#   1,           100,                 as.Date("2020-01-01"), as.Date("2021-12-31"), "E54000001",   "London",
#   1,           200,                 as.Date("2021-01-01"), NA,                    "E54000002",   "South East",
#   2,           300,                 as.Date("2015-01-01"), as.Date("2018-12-31"), "E54000003",   "North West",
#   2,           400,                 as.Date("2019-01-01"), NA,                    "E54000004",   "North East",
#   3,           500,                 as.Date("2022-01-01"), NA,                    "E54000005",   "East Midlands",
#   4,           600,                 as.Date("2015-01-01"), as.Date("2018-12-31"), "E54000006",   "West Midlands"
# )
# END TEMPORARY TEST DATA
# =====================================================================

# For each symptom event, find which GP practice(s) the patient was
# registered at on that date (assuming, once ehrQL's dummy data limitation
# above is no longer an issue, that there can genuinely be more than one
# registration per patient). This is a fan-out join: an event can match zero
# registrations (a gap in registration), exactly one (the normal case), or
# more than one if the patient had overlapping registrations at multiple
# practices at once - a "which practice" question with no single correct
# answer, so it's flagged rather than silently resolved, then allocated to
# one of the overlapping practices at random.
#
# A registration's NA end_date means "still ongoing" - it's temporarily
# replaced with a far-future sentinel date purely so a single inequality
# (end_date_for_join >= date) can express "covers this date, including
# still-ongoing registrations"; the real (possibly NA) end_date is what
# actually gets kept in the output below.
symptoms_events <- symptoms_events %>%
  mutate(symptom_event_id = row_number())

practice_registrations_for_join <- practice_registrations_events %>%
  mutate(end_date_for_join = coalesce(end_date, as.Date("9999-12-31")))

symptom_practice_matches <- symptoms_events %>%
  select(symptom_event_id, patient_id, date) %>%
  left_join(
    practice_registrations_for_join,
    by = join_by(patient_id, date >= start_date, date <= end_date_for_join)
  ) %>%
  select(-end_date_for_join)

# Flag events where more than one registration was active at once - an
# actual overlap, as opposed to zero matches, which just means no recorded
# registration covered that date.
overlap_flags <- symptom_practice_matches %>%
  group_by(symptom_event_id) %>%
  summarise(
    overlapping_registration = sum(!is.na(practice_pseudo_id)) > 1,
    .groups = "drop"
  )

# Where more than one registration was active, allocate the event to one of
# them at random. slice_sample(n = 1) also correctly handles the other two
# cases: it just returns the single match when there's only one, or the one
# NA placeholder row (from the left_join) when there are zero.
set.seed(20260915) # fixed seed so the random allocation is reproducible
allocated_practice <- symptom_practice_matches %>%
  group_by(symptom_event_id) %>%
  slice_sample(n = 1) %>%
  ungroup() %>%
  select(
    symptom_event_id,
    practice_pseudo_id,
    registration_start_date = start_date,
    registration_end_date = end_date,
    practice_stp,
    practice_nuts1_region_name
  )

symptoms_events <- symptoms_events %>%
  left_join(overlap_flags, by = "symptom_event_id") %>%
  left_join(allocated_practice, by = "symptom_event_id") %>%
  select(-symptom_event_id)

save(symptoms_events, file = "output/symptoms_events_with_timing.RData")
write_csv(symptoms_events, "output/symptoms_events_with_timing.csv")

# Read in patient table
if (interactive()) {
  View(read_csv("output/dataset/dataset.csv.gz"))
}

patient_demogs <- read_csv("output/dataset/dataset.csv.gz",
    col_types = cols(
    patient_id = col_double(),
    date_aged_18 = col_date(),
    date_of_death = col_date(),
    date_of_birth = col_date(),
    imd_rounded = col_double(),
    rural_urban_classification = col_double(),
    ethnicity_from_sus = col_character(),
    gp_ethnicity = col_character(),
    sex = col_character(),
    .default = col_character()
  )
)

# gp_ethnicity and ethnicity_from_sus now arrive already labelled (e.g.
# "1 - White British") and with missingness already resolved to
# "18 - Missing" - both done in dataset_definition_events.py, using the same
# shared label scheme for both columns, so there's nothing left to recode
# here. (Collapsing specific zero-event categories together to deal with
# model separation is a modelling-specific concern and stays in
# modelling_analysis.R, not here.)

# Add patient demographics to the symptoms_events table, for later descriptive analysis
symptoms_events_demogs <- symptoms_events |>
  left_join(patient_demogs, by = "patient_id")

if (interactive()) {
  View(symptoms_events_demogs)
}

# Save - event-level (one row per symptom presentation, patients can
# recur), used by descriptive_analysis.R.
save(symptoms_events_demogs, file = "output/symptoms_events_with_demogs.RData")

# ---- Patient-level dataset for modelling ----
# modelling_analysis.R now needs one row per patient - each patient's FIRST
# relevant symptom/diagnosis presentation - rather than one row per event,
# so that the model is a clean patient/practice/STP hierarchy instead of a
# cross-classified one (a patient can't recur, so there's no need to
# account for the same patient appearing under different practices across
# multiple events). All the per-event enrichment above (endoscopy timing
# flags, practice allocation, demographics) is already done by this point,
# so this is just picking one row per patient_id - the earliest by date.
# Exact same-day ties across different symptom types are broken
# arbitrarily but reproducibly (by row order after the date sort).
first_presentation_demogs <- symptoms_events_demogs %>%
  arrange(patient_id, date) %>%
  distinct(patient_id, .keep_all = TRUE)

if (interactive()) {
  View(first_presentation_demogs)
}

save(first_presentation_demogs, file = "output/first_presentation_with_demogs.RData")
