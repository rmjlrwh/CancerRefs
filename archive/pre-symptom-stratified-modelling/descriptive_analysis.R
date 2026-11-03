# Generate descriptive analysis of patient group, GP-level, and region-level variation

# Install packages
install.packages("languageserver")
library(tidyverse)
library(lubridate)


# Load data
load("output/symptoms_events_with_demogs.RData")


# Preparatory variables

# Year
symptoms_events_demogs <- symptoms_events_demogs %>%
  mutate(year = year(date))

# Age at each symptom event (not a single patient-level age, since the same
# patient's age differs across their different symptom events), banded into
# 10-year categories for Table 1.
symptoms_events_demogs <- symptoms_events_demogs %>%
  mutate(
    age_at_presentation = floor(as.numeric(date - date_of_birth) / 365.25),
    age_band = cut(
      age_at_presentation,
      breaks = c(18, 30, 40, 50, 60, 70, 80, Inf),
      labels = c("18-29", "30-39", "40-49", "50-59", "60-69", "70-79", "80+"),
      right = FALSE
    )
  )

# Deprivation (IMD) quintile - created BEFORE any rate summary uses it, per
# https://docs.opensafely.org/legacy/study-def-tricks/#grouping-imd-by-quintile
# Cut points use 32844 (the true number of LSOAs in England), not 32800 (the
# max value imd_rounded can take after rounding to the nearest 100) - that's
# deliberate and matches the official OpenSAFELY approach exactly. Group 1 is
# the most deprived (lowest IMD rank = most deprived), group 5 the least;
# missing imd_rounded (no resolved address) becomes "Unknown" rather than
# being silently dropped.
# rural_urban_classification: labelled with the actual category names (not
# just the 1-8 codes), per ehrql's own TPP schema
# (https://github.com/opensafely-core/ehrql/blob/main/ehrql/tables/tpp.py,
# addresses.rural_urban_classification) - plus explicit "Unknown" for
# missing, same reasoning as imd_quintile below (otherwise it shows as a
# literal "NA" string in Table 1, indistinguishable from a data error).
RURAL_URBAN_LABELS <- c(
  "1" = "1 - Urban major conurbation",
  "2" = "2 - Urban minor conurbation",
  "3" = "3 - Urban city and town",
  "4" = "4 - Urban city and town in a sparse setting",
  "5" = "5 - Rural town and fringe",
  "6" = "6 - Rural town and fringe in a sparse setting",
  "7" = "7 - Rural village and dispersed",
  "8" = "8 - Rural village and dispersed in a sparse setting"
)

symptoms_events_demogs <- symptoms_events_demogs %>%
  mutate(
    rural_urban_classification = if_else(
      is.na(rural_urban_classification),
      "Unknown",
      RURAL_URBAN_LABELS[as.character(rural_urban_classification)]
    ),
    imd_quintile = case_when(
      is.na(imd_rounded) ~ "Unknown",
      imd_rounded < 32844 * 1 / 5 ~ "1 (most deprived)",
      imd_rounded < 32844 * 2 / 5 ~ "2",
      imd_rounded < 32844 * 3 / 5 ~ "3",
      imd_rounded < 32844 * 4 / 5 ~ "4",
      TRUE ~ "5 (least deprived)"
    )
  )

# Outcome window currently in use - change this single line to switch which
# "endoscopy within N weeks" column the whole file uses. Set to 6 weeks for
# now to get bigger counts (less sparse than 2 weeks); likely to move back
# to endoscopy_within_2wk later. The output columns below stay named
# endoscopy_2wk/rate_per_1000 regardless of which window is selected - they
# aren't literally tied to "2 weeks", just generic labels - so nothing else
# needs to change when this line does. Same constant exists in
# modelling_analysis.R - change both together.
outcome_col <- "endoscopy_within_6wk"

# Reusable rate function
calculate_rate <- function(data, grouping_vars) {

  data %>%
    group_by(across(all_of(grouping_vars))) %>%
    summarise(
      presentations = n(),
      endoscopy_2wk = sum(.data[[outcome_col]], na.rm = TRUE),
      rate_per_1000 = endoscopy_2wk / presentations * 1000,
      .groups = "drop"
    )
}

total_presentations_overall <- nrow(symptoms_events_demogs)

# ---- Components needed for Table 1 ----

# Event characteristics
symptom_allyrs <- calculate_rate(symptoms_events_demogs, c("symptom_category"))
age_band_allyrs <- calculate_rate(symptoms_events_demogs, c("age_band"))
year_unadjusted <- calculate_rate(symptoms_events_demogs, c("year"))

# Patient characteristics
ethnicity_allyrs <- calculate_rate(symptoms_events_demogs, c("gp_ethnicity"))
deprivation_allyrs <- calculate_rate(symptoms_events_demogs, c("imd_quintile"))
ruralurban_allyrs <- calculate_rate(symptoms_events_demogs, c("rural_urban_classification"))

# Practice and STP all-years rates, used below to build the quintile
# groupings shown in Table 1 - no individual practice/STP rates are ever
# shown, per instruction.
practice_allyrs <- calculate_rate(symptoms_events_demogs, c("practice_pseudo_id"))
stp_allyrs <- calculate_rate(symptoms_events_demogs, c("practice_stp"))

# Between-practice variation: rank practices into quintiles by their own
# crude rate (lowest-rate 20% of practices = quintile 1, highest-rate 20% =
# quintile 5), then summarise the spread across practices within each
# quintile - individual practice rates are never shown directly.
practice_quintiles_allyrs <- practice_allyrs %>%
  mutate(practice_rate_quintile = ntile(rate_per_1000, 5)) %>%
  group_by(practice_rate_quintile) %>%
  summarise(
    n_practices = n(),
    total_presentations = sum(presentations),
    total_endoscopy_2wk = sum(endoscopy_2wk),
    min_rate_per_1000 = min(rate_per_1000),
    mean_rate_per_1000 = mean(rate_per_1000),
    max_rate_per_1000 = max(rate_per_1000),
    .groups = "drop"
  )

# Same idea, one level up: rank STPs into quintiles by their own crude
# rate, rather than listing all 100 individually.
stp_quintiles_allyrs <- stp_allyrs %>%
  mutate(stp_rate_quintile = ntile(rate_per_1000, 5)) %>%
  group_by(stp_rate_quintile) %>%
  summarise(
    n_stps = n(),
    total_presentations = sum(presentations),
    total_endoscopy_2wk = sum(endoscopy_2wk),
    min_rate_per_1000 = min(rate_per_1000),
    mean_rate_per_1000 = mean(rate_per_1000),
    max_rate_per_1000 = max(rate_per_1000),
    .groups = "drop"
  )

# ---- Table 1: baseline/descriptive characteristics, all years combined ----
#
# One stacked table, in the requested order. Columns: N (presentations), n
# (endoscopy events), rate_per_1000 (n per 1,000 presentations) - same scale
# calculate_rate() uses. No pct column.
#
# STP has too many levels to list individually (100 of them) - shown here,
# like Practice, as 5 crude-rate quintile groups rather than a per-STP row,
# each with its own (aggregate) rate, same as every other row.

# Helper for the common shape: a calculate_rate() output, optionally with
# its rate columns included or left blank (NA).
rate_table_to_table1_rows <- function(data, section, variable, category_col, show_rate) {
  data %>%
    rename(category = all_of(category_col)) %>%
    transmute(
      section = section,
      variable = variable,
      category = as.character(category),
      N = presentations,
      n = if (show_rate) endoscopy_2wk else NA_integer_,
      rate_per_1000 = if (show_rate) round(rate_per_1000, 1) else NA_real_
    )
}

# Practice rate quintiles, labelled with how many practices are in each
# quintile (never showing individual practice rates). The rate shown here
# is the quintile's AGGREGATE rate (total endoscopy events / total
# presentations across all practices in that quintile) - the same basis
# every other row in this table uses - not practice_quintiles_allyrs'
# mean-of-individual-practice-rates (mean_rate_per_1000), which would
# weight every practice equally regardless of how many presentations it
# actually had.
practice_quintile_rows <- practice_quintiles_allyrs %>%
  transmute(
    section = "Practice",
    variable = "Practice rate quintile",
    category = paste0("Quintile ", practice_rate_quintile, " (", n_practices, " practices)"),
    N = total_presentations,
    n = total_endoscopy_2wk,
    rate_per_1000 = round(total_endoscopy_2wk / total_presentations * 1000, 1)
  )

# STP rate quintiles, same approach as practice quintiles above: 100 STPs
# is too many to list individually, so they're ranked into quintiles by
# their own crude rate instead, with each quintile's aggregate rate shown
# (total endoscopy events / total presentations across all STPs in that
# quintile) - the same basis every other row in this table uses.
stp_quintile_rows <- stp_quintiles_allyrs %>%
  transmute(
    section = "STP",
    variable = "STP rate quintile",
    category = paste0("Quintile ", stp_rate_quintile, " (", n_stps, " STPs)"),
    N = total_presentations,
    n = total_endoscopy_2wk,
    rate_per_1000 = round(total_endoscopy_2wk / total_presentations * 1000, 1)
  )

table1 <- bind_rows(
  # Event characteristics
  rate_table_to_table1_rows(symptom_allyrs, "Event characteristics", "Symptom", "symptom_category", show_rate = TRUE),
  rate_table_to_table1_rows(age_band_allyrs, "Event characteristics", "Age at presentation", "age_band", show_rate = TRUE),
  rate_table_to_table1_rows(year_unadjusted, "Event characteristics", "Year of presentation", "year", show_rate = TRUE),
  # Patient characteristics
  rate_table_to_table1_rows(ethnicity_allyrs, "Patient characteristics", "Ethnicity", "gp_ethnicity", show_rate = TRUE),
  rate_table_to_table1_rows(deprivation_allyrs, "Patient characteristics", "Deprivation", "imd_quintile", show_rate = TRUE),
  rate_table_to_table1_rows(ruralurban_allyrs, "Patient characteristics", "Rural-urban category", "rural_urban_classification", show_rate = TRUE),
  # Practice
  practice_quintile_rows,
  # STP
  stp_quintile_rows
)

if (interactive()) {
  View(table1)
}

write_csv(table1, "output/table1_descriptive.csv")

# Styled HTML version, saved as .xls so Excel opens it directly - openxlsx/
# writexl both fail to install in this environment (install.packages() hits
# a persistent SSL error fetching their binaries from this image's
# secondary CDN mirror, rspm-sync.rstudio.com), so this writes plain HTML
# instead, which needs no package at all (just base R).
table_to_html <- function(title, data) {
  header_cells <- paste0("<th>", names(data), "</th>", collapse = "")
  row_to_html <- function(row) {
    paste0("<tr>", paste0("<td>", ifelse(is.na(row), "", row), "</td>", collapse = ""), "</tr>")
  }
  body_rows <- apply(data, 1, row_to_html)
  paste0(
    "<h2>", title, "</h2>",
    "<table border='1' cellspacing='0' cellpadding='4'>",
    "<tr style='background-color:#D9E1F2; font-weight:bold; text-align:center;'>",
    header_cells,
    "</tr>",
    paste(body_rows, collapse = ""),
    "</table><br><br>"
  )
}

html <- paste0(
  "<html><head><meta charset='utf-8'>",
  "<style>table { border-collapse: collapse; } td, th { padding: 4px 8px; }</style>",
  "</head><body>",
  table_to_html("Table 1: Descriptive characteristics (all years combined)", table1),
  "</body></html>"
)
writeLines(html, "output/table1_descriptive.xls")
