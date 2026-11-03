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

# IMD quintile cut points use 32844 (true number of LSOAs in England, per
# https://docs.opensafely.org/legacy/study-def-tricks/#grouping-imd-by-quintile),
# not 32800 (imd_rounded's max after rounding to the nearest 100). Group 1
# = most deprived. Both rural-urban and ethnicity use the same BROAD
# groupings as modelling_analysis.R (Urban [codes 1-4] vs Rural [5-8];
# ONS 5-group ethnicity classification) rather than the finer-grained
# categories ehrql/the codelist provide, so Table 1 and the model outputs
# report on directly comparable categories. Both get an explicit
# "Unknown"/"Missing" for missing, rather than showing as a literal "NA".
RURAL_URBAN_BROAD_LOOKUP <- c(
  "1" = "Urban", "2" = "Urban", "3" = "Urban", "4" = "Urban",
  "5" = "Rural", "6" = "Rural", "7" = "Rural", "8" = "Rural"
)
ETHNICITY_BROAD_LOOKUP <- c(
  "1 - White British" = "1 - White",
  "2 - White Irish" = "1 - White",
  "3 - Other White" = "1 - White",
  "4 - White and Caribbean" = "2 - Mixed",
  "5 - White and African" = "2 - Mixed",
  "6 - White and Asian" = "2 - Mixed",
  "7 - Other mixed" = "2 - Mixed",
  "8 - Indian" = "3 - Asian or Asian British",
  "9 - Pakistani" = "3 - Asian or Asian British",
  "10 - Bangladeshi" = "3 - Asian or Asian British",
  "11 - Other South Asian" = "3 - Asian or Asian British",
  "12 - Caribbean" = "4 - Black or Black British",
  "13 - African" = "4 - Black or Black British",
  "14 - Other Black" = "4 - Black or Black British",
  "15 - Chinese" = "5 - Other ethnic group",
  "16 - All other ethnic groups" = "5 - Other ethnic group",
  "17 - Not stated" = "6 - Missing",
  "18 - Missing" = "6 - Missing"
)

symptoms_events_demogs <- symptoms_events_demogs %>%
  mutate(
    rural_urban_classification = if_else(
      is.na(rural_urban_classification),
      "Unknown",
      RURAL_URBAN_BROAD_LOOKUP[as.character(rural_urban_classification)]
    ),
    gp_ethnicity = ETHNICITY_BROAD_LOOKUP[gp_ethnicity],
    imd_quintile = case_when(
      is.na(imd_rounded) ~ "Unknown",
      imd_rounded < 32844 * 1 / 5 ~ "1 (most deprived)",
      imd_rounded < 32844 * 2 / 5 ~ "2",
      imd_rounded < 32844 * 3 / 5 ~ "3",
      imd_rounded < 32844 * 4 / 5 ~ "4",
      TRUE ~ "5 (least deprived)"
    )
  )

# Change this one line (and the matching one in modelling_analysis.R) to
# switch which "endoscopy within N weeks" column the whole file uses.
# Output columns stay named endoscopy_2wk/rate_per_1000 regardless.
outcome_col <- "endoscopy_within_4wk"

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

# Practice/STP all-years rates, used below to build Table 1's quintile
# groupings - individual practice/STP rates are never shown, per instruction.
practice_allyrs <- calculate_rate(symptoms_events_demogs, c("practice_pseudo_id"))
stp_allyrs <- calculate_rate(symptoms_events_demogs, c("practice_stp"))

# Rank practices into quintiles by their own crude rate (1 = lowest 20%).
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

# Same idea, one level up: STPs into quintiles by their own crude rate.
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
# See docs/analysis-pipeline.md for the table's design (why Practice/STP
# are quintiles, not individual rows, etc).

# Helper: a calculate_rate() output -> one Table 1 section, rate columns
# optionally blanked (NA).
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

# Rate shown is the quintile's AGGREGATE rate (total events / total
# presentations), not the mean of individual practice rates - so a
# high-volume practice isn't weighted the same as a low-volume one.
practice_quintile_rows <- practice_quintiles_allyrs %>%
  transmute(
    section = "Practice",
    variable = "Practice rate quintile",
    category = paste0("Quintile ", practice_rate_quintile, " (", n_practices, " practices)"),
    N = total_presentations,
    n = total_endoscopy_2wk,
    rate_per_1000 = round(total_endoscopy_2wk / total_presentations * 1000, 1)
  )

# Same approach, one level up, for STP.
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

# Styled HTML saved as .xls (Excel opens it directly) - openxlsx/writexl
# won't install in this Docker image, so this needs no package at all.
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
