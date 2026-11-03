# Generate intermediate tables for analysis

# Install packages
install.packages("languageserver")

library(tidyverse)

# Read the endoscopy event tables produced by dataset_definition_events.py.
# col_types is explicit (not left to readr's guessing): with dummy data,
# some tables come back with zero rows, and readr can't infer a column's
# type from no data at all - patient_id/dates would silently come back as
# character instead of double/Date, breaking the joins further down.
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

# Combine apcs admissions and opa appointments into one endoscopy_events
# table. They have different column layouts, so each is reshaped to a
# common schema (patient_id, source, event_date, procedure_codes) first -
# opa's two procedure-code slots are both kept since either may be the one
# that matched the endoscopy codelist.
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

# For each symptom event, find the FIRST LATER event of another kind
# (endoscopy, urgent UGI referral) for the same patient, via dplyr's
# `closest()` rolling join (keeps only the nearest match satisfying the
# inequality - here, the earliest date after the symptom; a left_join, so
# no qualifying event just gives NA, not a dropped row), then derive
# weeks-to-event and "within N weeks" flags from that joined date.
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

# Mirror image, looking BACKWARDS: finds the most recent PRIOR event
# instead. Used for modelling_analysis.R's cohort exclusion criteria.
add_closest_event_before_flags <- function(symptoms,
                                            other_events,
                                            prefix,
                                            thresholds_weeks) {
  event_date_col <- paste0(prefix, "_date")
  weeks_col <- paste0(prefix, "_weeks")

  symptoms <- symptoms %>%
    left_join(
      other_events %>% rename(!!event_date_col := event_date),
      by = join_by(patient_id, closest(date > !!sym(event_date_col)))
    ) %>%
    mutate(!!weeks_col := as.numeric(date - .data[[event_date_col]]) / 7)

  for (wk in thresholds_weeks) {
    flag_col <- paste0(prefix, "_within_", wk, "wk")
    symptoms <- symptoms %>%
      mutate(!!flag_col := !is.na(.data[[weeks_col]]) & .data[[weeks_col]] < wk)
  }
  symptoms
}

# "3 months" operationalised as 12 weeks (4 weeks x 3), not the ~13 weeks
# a strict 91-day/7 conversion would give - simpler and the more common
# convention for this kind of exclusion window.
THREE_MONTHS_WEEKS <- 12

SYMPTOM_CATEGORIES <- c(
  "abdominal_pain", "dysphagia", "nausea_and_vomiting",
  "weight_loss_and_reduced_appetite"
)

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

# These two calls are independent: each only looks at its own
# other_events table against the original symptoms_events dates, so the
# endoscopy flags are the first endoscopy after the symptom regardless of
# whether/when a UGI referral happened, and vice versa for the UGI
# referral flags - neither call's match depends on the other's.
symptoms_events <- symptoms_events %>%
  add_first_event_after_flags(
    endoscopy_events %>% select(patient_id, event_date),
    prefix = "endoscopy"
  ) %>%
  add_first_event_after_flags(
    urgent_ugi_refs_events %>% transmute(patient_id, event_date = date),
    prefix = "urgent_ugi_ref"
  )

# Modelling cohort exclusion flags (see modelling_analysis.R): a recent
# prior gastroscopy, and a recent prior record of the SAME symptom.
symptoms_events <- symptoms_events %>%
  add_closest_event_before_flags(
    endoscopy_events %>% select(patient_id, event_date),
    prefix = "prior_gastroscopy",
    thresholds_weeks = THREE_MONTHS_WEEKS
  )

# Self-join on (patient_id, symptom_category): finds each event's own
# most recent EARLIER record of the same symptom. The strict `date >`
# inequality excludes a row matching itself.
same_symptom_events <- symptoms_events %>%
  select(patient_id, symptom_category, prior_same_symptom_date = date)

symptoms_events <- symptoms_events %>%
  left_join(
    same_symptom_events,
    by = join_by(patient_id, symptom_category, closest(date > prior_same_symptom_date))
  ) %>%
  mutate(
    prior_same_symptom_weeks = as.numeric(date - prior_same_symptom_date) / 7,
    prior_same_symptom_within_12wk = !is.na(prior_same_symptom_weeks) & prior_same_symptom_weeks < THREE_MONTHS_WEEKS
  )

# Co-occurring OTHER symptoms in the prior 3 months: one flag per symptom
# category (did the same patient have a presentation of THAT category in
# the 12 weeks before this event, regardless of this event's own
# category?) - used in modelling_analysis.R as clinical predictors, e.g.
# in the dysphagia cohort, did the patient also have weight_loss in the
# prior 3 months. For a row whose own category matches the category being
# checked, this duplicates prior_same_symptom_within_12wk above - harmless,
# and modelling_analysis.R only ever uses the 3 OTHER categories' flags.
for (category in SYMPTOM_CATEGORIES) {
  category_events <- symptoms_events %>%
    filter(symptom_category == category) %>%
    select(patient_id, category_date = date)

  date_col <- paste0("prior_", category, "_date")
  flag_col <- paste0("prior_", category, "_within_", THREE_MONTHS_WEEKS, "wk")

  symptoms_events <- symptoms_events %>%
    left_join(
      category_events %>% rename(!!date_col := category_date),
      by = join_by(patient_id, closest(date > !!sym(date_col)))
    ) %>%
    mutate(
      !!flag_col := !is.na(.data[[date_col]]) & as.numeric(date - .data[[date_col]]) / 7 < THREE_MONTHS_WEEKS
    ) %>%
    select(-all_of(date_col))
}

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

# Practice registrations - date columns are start_date/end_date (see the
# add_event_table("practice_registrations_events", ...) call in
# dataset_definition_events.py).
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

# For each symptom event, find which GP practice the patient was
# registered at on that date. A fan-out join: an event can match zero
# registrations (a gap), one (normal), or more than one (overlapping
# registrations) - flagged rather than silently resolved, then allocated
# to one of the overlapping practices at random (see set.seed() below).
#
# A registration with no end_date is still ongoing. The join needs
# "date <= end_date", but a join comparison against NA never matches, so
# an ongoing registration's NA end_date would wrongly look like a gap.
# end_date_for_join works around this: NA is replaced with a far-future
# placeholder (9999-12-31), so "date <= end_date_for_join" is just TRUE
# for any real symptom date - one plain comparison now covers both "ended
# on time" and "still ongoing", with no OR/CASE WHEN needed. The real
# (possibly NA) end_date, not the placeholder, is what's kept below.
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

# gp_ethnicity/ethnicity_from_sus already arrive labelled (e.g. "1 - White
# British") with missingness resolved to "18 - Missing", both done
# upstream in dataset_definition_events.py - nothing left to recode here.

# Add patient demographics to the symptoms_events table
symptoms_events_demogs <- symptoms_events |>
  left_join(patient_demogs, by = "patient_id")

if (interactive()) {
  View(symptoms_events_demogs)
}

# Save - event-level (one row per symptom presentation, patients can
# recur). Used directly by descriptive_analysis.R, and as the source
# modelling_analysis.R builds its own per-symptom cohorts from - see
# docs/analysis-pipeline.md for why no patient-level table is prepared here.
save(symptoms_events_demogs, file = "output/symptoms_events_with_demogs.RData")
