# Second descriptive analysis: runs between intermediate_tables.R and
# modelling_analysis.R. Two jobs:
#
# 1. Build the predictor variables and the 4 per-symptom modelling
#    cohorts (same cohort rules as before: that symptom's first 2025
#    presentation per patient, minus the two 3-month exclusions), and
#    save them to output/modelling_cohorts.RData - modelling_analysis.R
#    loads this directly rather than rebuilding the same prep itself.
# 2. Using those same cohorts, produce a descriptive table of exactly what
#    is going into the models: for each symptom cohort, % of patients
#    with an endoscopy within 4 weeks, broken down by every predictor the
#    models use - a sparsity/separation sanity check (e.g. this is how we
#    noticed the weight_loss flag was all-FALSE within the dysphagia
#    cohort). Same layout as Table 1 (section/variable/category), but a
#    "% of patients" outcome rather than "rate per 1,000 presentations" -
#    appropriate here since each row is already one patient (the cohorts
#    are one row per patient, unlike Table 1's event-level data), and
#    repeated once per symptom cohort (an extra symptom_cohort column).

install.packages("languageserver")
library(tidyverse)
library(lubridate)

load("output/symptoms_events_with_demogs.RData")

# Change this one line (and the matching ones in descriptive_analysis.R
# and modelling_analysis.R) to switch which "endoscopy within N weeks"
# column everything predicts/reports on.
outcome_col <- "endoscopy_within_4wk"

symptom_categories <- c(
  "abdominal_pain", "dysphagia", "nausea_and_vomiting",
  "weight_loss_and_reduced_appetite"
)

# ---- Predictor variables used by the models ----
# Same broad groupings as modelling_analysis.R (ONS 5-group ethnicity;
# Urban [codes 1-4] vs Rural [5-8]) - built once here and saved as part of
# each cohort below, rather than rebuilt in modelling_analysis.R too.
RURAL_URBAN_BROAD_LOOKUP <- c(
  "1" = "Urban", "2" = "Urban", "3" = "Urban", "4" = "Urban",
  "5" = "Rural", "6" = "Rural", "7" = "Rural", "8" = "Rural"
)
GP_ETHNICITY_BROAD_LOOKUP <- c(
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
gp_ethnicity_broad_levels <- c(
  "1 - White", "2 - Mixed", "3 - Asian or Asian British",
  "4 - Black or Black British", "5 - Other ethnic group", "6 - Missing"
)

symptoms_events_demogs <- symptoms_events_demogs %>%
  mutate(
    year = year(date),
    month_of_presentation = factor(month(date), levels = 1:12),
    age_at_presentation = floor(as.numeric(date - date_of_birth) / 365.25),
    # Banded for this descriptive breakdown (readability) - the model
    # itself uses the continuous age_at_presentation above, kept alongside.
    age_band = cut(
      age_at_presentation,
      breaks = c(18, 30, 40, 50, 60, 70, 80, Inf),
      labels = c("18-29", "30-39", "40-49", "50-59", "60-69", "70-79", "80+"),
      right = FALSE
    ),
    sex = factor(sex),
    imd_quintile = factor(
      case_when(
        is.na(imd_rounded) ~ "Unknown",
        imd_rounded < 32844 * 1 / 5 ~ "1 (most deprived)",
        imd_rounded < 32844 * 2 / 5 ~ "2",
        imd_rounded < 32844 * 3 / 5 ~ "3",
        imd_rounded < 32844 * 4 / 5 ~ "4",
        TRUE ~ "5 (least deprived)"
      ),
      levels = c("1 (most deprived)", "2", "3", "4", "5 (least deprived)", "Unknown")
    ),
    rural_urban_broad = factor(
      if_else(
        is.na(rural_urban_classification),
        "Unknown",
        RURAL_URBAN_BROAD_LOOKUP[as.character(rural_urban_classification)]
      ),
      levels = c("Urban", "Rural", "Unknown")
    ),
    gp_ethnicity_broad = factor(
      GP_ETHNICITY_BROAD_LOOKUP[gp_ethnicity],
      levels = gp_ethnicity_broad_levels
    )
  )

# NB: the 4 co-occurring-symptom flags (prior_<category>_within_12wk) stay
# LOGICAL here, not factors - modelling_cohorts below is also what
# modelling_analysis.R fits models on, and a constant-value FACTOR
# predictor (even with 2 defined levels) makes glmer() hard-error
# ("contrasts can be applied only to factors with 2 or more levels"),
# whereas a constant-value LOGICAL predictor is just silently dropped as
# redundant and the model still fits - confirmed by testing both. The
# descriptive table below factors a throwaway LOCAL copy of these columns
# instead, just for its own "show the 0-patient row" display trick.

# ---- Build each symptom's modelling cohort ----
# Same rule as before: that symptom's 2025 presentations, each patient's
# first one that year, minus the two 3-month exclusions (see
# docs/analysis-pipeline.md).
build_symptom_cohort <- function(data, symptom) {
  data %>%
    filter(symptom_category == symptom, year == 2025) %>%
    arrange(patient_id, date) %>%
    distinct(patient_id, .keep_all = TRUE) %>%
    filter(!prior_gastroscopy_within_12wk, !prior_same_symptom_within_12wk)
}

modelling_cohorts <- setNames(
  lapply(symptom_categories, function(s) build_symptom_cohort(symptoms_events_demogs, s)),
  symptom_categories
)

save(modelling_cohorts, file = "output/modelling_cohorts.RData")

# ---- Descriptive breakdown: % with endoscopy, by predictor, per cohort ----
# group_by(..., .drop = FALSE) on these factor columns forces a row for
# every defined level, even ones with zero patients in this cohort.
pct_table_rows <- function(cohort, variable, category_col) {
  cohort %>%
    group_by(category = .data[[category_col]], .drop = FALSE) %>%
    summarise(
      N = n(),
      n = sum(.data[[outcome_col]], na.rm = TRUE),
      .groups = "drop"
    ) %>%
    transmute(
      variable = variable,
      category = as.character(category),
      N, n,
      pct = if_else(N > 0, round(n / N * 100, 1), NA_real_)
    )
}

# Same idea as Table 1's practice/STP rate quintiles (descriptive_analysis.R)
# - rank practices (or STPs) within this cohort into quintiles by their own
# % with endoscopy, never showing individual practice/STP rates. The %
# shown per quintile is the AGGREGATE (total endoscopies / total patients
# across all units in that quintile), not the mean of individual unit %s.
# Unlike Table 1, the category label is just "Quintile 1".."Quintile 5"
# (no practice/STP count) - each cohort has a different number of
# practices/STPs, and this table's rows need to align across cohorts once
# pivoted wide below, which an embedded, cohort-specific count would break.
pct_quintile_rows <- function(cohort, variable, unit_col) {
  per_unit <- cohort %>%
    group_by(unit = .data[[unit_col]]) %>%
    summarise(N = n(), n = sum(.data[[outcome_col]], na.rm = TRUE), .groups = "drop") %>%
    mutate(unit_pct = n / N * 100, quintile = ntile(unit_pct, 5))

  per_unit %>%
    group_by(quintile) %>%
    summarise(N = sum(N), n = sum(n), .groups = "drop") %>%
    transmute(
      variable = variable,
      category = paste0("Quintile ", quintile),
      N, n,
      pct = round(n / N * 100, 1)
    )
}

cohort_descriptives <- bind_rows(lapply(symptom_categories, function(symptom) {
  cohort <- modelling_cohorts[[symptom]]
  other_symptoms <- setdiff(symptom_categories, symptom)

  other_symptom_rows <- bind_rows(lapply(other_symptoms, function(other) {
    flag_col <- paste0("prior_", other, "_within_12wk")
    # Factored on a throwaway LOCAL copy only (see note above modelling_cohorts'
    # save() call) - this cohort object is never saved or passed to glmer().
    cohort_with_flag_factor <- cohort %>%
      mutate(!!flag_col := factor(.data[[flag_col]], levels = c(FALSE, TRUE)))
    pct_table_rows(cohort_with_flag_factor, paste0("Prior ", other, " (3mo)"), flag_col) %>%
      mutate(category = if_else(category == "TRUE", "Yes", "No"))
  }))

  bind_rows(
    pct_table_rows(cohort, "Month of presentation", "month_of_presentation"),
    pct_table_rows(cohort, "Age at presentation", "age_band"),
    pct_table_rows(cohort, "Sex", "sex"),
    other_symptom_rows,
    pct_table_rows(cohort, "Deprivation", "imd_quintile"),
    pct_table_rows(cohort, "Rural-urban (broad)", "rural_urban_broad"),
    pct_table_rows(cohort, "Ethnicity (broad)", "gp_ethnicity_broad"),
    pct_quintile_rows(cohort, "Practice rate quintile", "practice_pseudo_id"),
    pct_quintile_rows(cohort, "STP rate quintile", "practice_stp")
  ) %>%
    mutate(symptom_cohort = symptom, .before = 1)
}))

# ---- Reshape wide: one column group (N/n/pct) per symptom cohort ----
# Long format repeats every variable/category row once per cohort, which
# gets long fast (4 cohorts x ~30 rows). Pivoting wide instead gives one
# row per variable/category, with each cohort's N/n/pct as its own column
# group - e.g. a cohort's own symptom never gets a "Prior <itself> (3mo)"
# row (that predictor doesn't apply to patients already in that cohort),
# so those cells are blank for that cohort's columns, not missing rows.
variable_order <- c(
  "Month of presentation", "Age at presentation", "Sex",
  paste0("Prior ", symptom_categories, " (3mo)"),
  "Deprivation", "Rural-urban (broad)", "Ethnicity (broad)",
  "Practice rate quintile", "STP rate quintile"
)

cohort_descriptives_wide <- cohort_descriptives %>%
  mutate(variable = factor(variable, levels = variable_order)) %>%
  pivot_wider(
    id_cols = c(variable, category),
    names_from = symptom_cohort,
    values_from = c(N, n, pct),
    names_glue = "{symptom_cohort}_{.value}"
  ) %>%
  arrange(variable) %>%
  mutate(variable = as.character(variable)) %>%
  select(
    variable, category,
    all_of(unlist(lapply(symptom_categories, function(s) paste0(s, "_", c("N", "n", "pct")))))
  )

if (interactive()) {
  View(cohort_descriptives_wide)
}

write_csv(cohort_descriptives_wide, "output/modelling_cohort_descriptives.csv")

# Grouped 2-row header (each symptom cohort spanning its own N/n/pct
# sub-columns) so the "super column" grouping is visible in Excel too,
# not just implied by the flat column names in the CSV.
wide_table_to_html <- function(title, data, cohorts, sub_cols = c("N", "n", "pct")) {
  id_cols <- c("variable", "category")
  header_row1 <- paste0(
    paste0("<th rowspan='2'>", id_cols, "</th>", collapse = ""),
    paste0("<th colspan='", length(sub_cols), "'>", cohorts, "</th>", collapse = "")
  )
  header_row2 <- paste(rep(paste0("<th>", sub_cols, "</th>", collapse = ""), length(cohorts)), collapse = "")
  row_to_html <- function(row) {
    paste0("<tr>", paste0("<td>", ifelse(is.na(row), "", row), "</td>", collapse = ""), "</tr>")
  }
  body_rows <- apply(data, 1, row_to_html)
  paste0(
    "<h2>", title, "</h2>",
    "<table border='1' cellspacing='0' cellpadding='4'>",
    "<tr style='background-color:#D9E1F2; font-weight:bold; text-align:center;'>", header_row1, "</tr>",
    "<tr style='background-color:#D9E1F2; font-weight:bold; text-align:center;'>", header_row2, "</tr>",
    paste(body_rows, collapse = ""),
    "</table><br><br>"
  )
}

html <- paste0(
  "<html><head><meta charset='utf-8'>",
  "<style>table { border-collapse: collapse; } td, th { padding: 4px 8px; }</style>",
  "</head><body>",
  wide_table_to_html(
    "Modelling cohorts: % with endoscopy within 4 weeks, by predictor",
    cohort_descriptives_wide,
    cohorts = symptom_categories
  ),
  "</body></html>"
)
writeLines(html, "output/modelling_cohort_descriptives.xls")
