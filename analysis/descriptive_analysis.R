# Table 1: % of patients with a gastroscopy within 2/6/12 weeks of their
# index presentation - each patient's first 2025 presentation of ANY of
# the 4 symptoms, pooled into one combined cohort (not 4 separate
# per-symptom tables). 2025 only, so there's no "year of presentation"
# row any more. Also reports, purely for information (Table 1 itself
# excludes no one), how many of these patients would be excluded under
# the same 3-month rules the modelling cohorts apply (see
# descriptive_analysis_modelling_cohorts.R). Reads
# output/dataset/dataset.csv.gz directly (built by
# dataset_definition_events.py) - see docs/analysis-pipeline.md for why
# this replaced the original event-level ("rate per 1,000 presentations",
# all years) design.

install.packages("languageserver")
library(tidyverse)

# guess_max = Inf: scan every row (not just readr's default first 1000)
# before guessing each column's type - the dataset is one row per patient
# (tens of thousands of rows), so this is cheap, and it's what actually
# avoids a boolean/date column being misguessed from a small sample
# (rather than hand-writing col_types for the ~100 columns here).
dataset <- read_csv("output/dataset/dataset.csv.gz", guess_max = Inf)

# The 3 follow-up periods Table 1 reports side by side as "super columns"
# (N once, then n/% repeated per period) - change this one vector to add
# or drop a period. The model's own primary outcome (currently 6 weeks -
# see modelling_analysis.R) is reported separately in the modelling
# output, independently of this list, even though it happens to be one of
# these periods too.
FOLLOW_UP_PERIODS <- c("2wk", "6wk", "12wk")

# define_population() in dataset_definition_events.py already guarantees
# every patient in the dataset has a non-missing index_date_any, so this
# filter is just making that explicit, not excluding anyone.
table1_cohort <- dataset %>%
  filter(!is.na(index_date_any))

# Same broad groupings as descriptive_analysis_modelling_cohorts.R (ONS
# 5-group ethnicity; Urban [codes 1-4] vs Rural [5-8]) - built separately
# here rather than shared, since the two files run as independent,
# parallel actions in project.yaml.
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

# age_at_presentation_any comes straight from the dataset (ehrql's own
# age_on(), computed against index_date_any) - only age_band is derived
# here, for a readable Table 1 breakdown.
table1_cohort <- table1_cohort %>%
  mutate(
    age_band = cut(
      age_at_presentation_any,
      breaks = c(18, 30, 40, 50, 60, 70, 80, Inf),
      labels = c("18-29", "30-39", "40-49", "50-59", "60-69", "70-79", "80+"),
      right = FALSE
    ),
    rural_urban_broad = if_else(
      is.na(rural_urban_classification),
      "Unknown",
      RURAL_URBAN_BROAD_LOOKUP[as.character(rural_urban_classification)]
    ),
    gp_ethnicity_broad = ETHNICITY_BROAD_LOOKUP[gp_ethnicity],
    imd_quintile = case_when(
      is.na(imd_rounded) ~ "Unknown",
      # 32844 = true number of LSOAs in England, per
      # https://docs.opensafely.org/legacy/study-def-tricks/#grouping-imd-by-quintile
      # (not 32800, imd_rounded's max after rounding to the nearest 100).
      # Group 1 = most deprived.
      imd_rounded < 32844 * 1 / 5 ~ "1 (most deprived)",
      imd_rounded < 32844 * 2 / 5 ~ "2",
      imd_rounded < 32844 * 3 / 5 ~ "3",
      imd_rounded < 32844 * 4 / 5 ~ "4",
      TRUE ~ "5 (least deprived)"
    )
  )

# ---- Table 1 ----
# Helper: % of patients with the given outcome column, by category, with
# an explicit section label. Called once per follow-up period below
# (outcome_col varies; everything else about a row stays the same).
pct_table_rows <- function(data, section, variable, category_col, outcome_col) {
  data %>%
    group_by(category = .data[[category_col]]) %>%
    summarise(
      N = n(),
      n = sum(.data[[outcome_col]], na.rm = TRUE),
      .groups = "drop"
    ) %>%
    transmute(
      section = section,
      variable = variable,
      category = as.character(category),
      N, n,
      pct = round(n / N * 100, 1)
    )
}

# Rank practices (or STPs) into quintiles by their own % of patients with
# the outcome - individual practice/STP rates are never shown, only the
# quintile group. The % shown per quintile is the AGGREGATE (total
# gastroscopies / total patients across all units in that quintile), not
# the mean of individual units' %s.
pct_quintile_rows <- function(data, section, variable, unit_col, unit_label, outcome_col) {
  per_unit <- data %>%
    group_by(unit = .data[[unit_col]]) %>%
    summarise(N = n(), n = sum(.data[[outcome_col]], na.rm = TRUE), .groups = "drop") %>%
    mutate(unit_pct = n / N * 100, quintile = ntile(unit_pct, 5))

  per_unit %>%
    group_by(quintile) %>%
    summarise(n_units = n(), N = sum(N), n = sum(n), .groups = "drop") %>%
    transmute(
      section = section,
      variable = variable,
      category = paste0("Quintile ", quintile, " (", n_units, " ", unit_label, ")"),
      N, n,
      pct = round(n / N * 100, 1)
    )
}

build_table1_rows <- function(outcome_col) {
  bind_rows(
    # Event characteristics
    pct_table_rows(table1_cohort, "Event characteristics", "Symptom", "symptom_category_any", outcome_col),
    pct_table_rows(table1_cohort, "Event characteristics", "Age at presentation", "age_band", outcome_col),
    # Patient characteristics
    pct_table_rows(table1_cohort, "Patient characteristics", "Ethnicity (broad)", "gp_ethnicity_broad", outcome_col),
    pct_table_rows(table1_cohort, "Patient characteristics", "Deprivation", "imd_quintile", outcome_col),
    pct_table_rows(table1_cohort, "Patient characteristics", "Rural-urban (broad)", "rural_urban_broad", outcome_col),
    # Practice/STP
    pct_quintile_rows(table1_cohort, "Practice", "Practice rate quintile", "practice_pseudo_id_any", "practices", outcome_col),
    pct_quintile_rows(table1_cohort, "STP", "STP rate quintile", "practice_stp_any", "STPs", outcome_col)
  )
}

# One full set of Table 1 rows per follow-up period, then stitched back
# together side by side (N kept once - it's the same regardless of
# period, only n/pct differ - then n/pct from each period joined on as
# n_<period>/pct_<period>).
table1_by_period <- setNames(
  lapply(FOLLOW_UP_PERIODS, function(period) build_table1_rows(paste0("endoscopy_within_", period, "_any"))),
  FOLLOW_UP_PERIODS
)

table1_outcome <- table1_by_period[[1]] %>% select(section, variable, category, N)
for (period in FOLLOW_UP_PERIODS) {
  table1_outcome <- table1_outcome %>%
    left_join(
      table1_by_period[[period]] %>%
        transmute(section, variable, category, !!paste0("n_", period) := n, !!paste0("pct_", period) := pct),
      by = c("section", "variable", "category")
    )
}

# ---- Informational: how many patients would be excluded under the
# modelling cohorts' 3-month rules (see
# descriptive_analysis_modelling_cohorts.R) - NOT applied to Table 1
# itself, just reported so the reader can see how much of the pooled
# cohort the modelling cohorts end up dropping.
exclusion_row <- function(variable, flag_col) {
  table1_cohort %>%
    summarise(N = n(), n_excluded = sum(.data[[flag_col]], na.rm = TRUE)) %>%
    transmute(
      section = "Exclusion criteria (informational only - not applied to Table 1)",
      variable = variable,
      category = "Yes",
      N, n_excluded,
      pct_excluded = round(n_excluded / N * 100, 1)
    )
}

SYMPTOM_CATEGORIES <- c(
  "abdominal_pain", "dysphagia", "nausea_and_vomiting",
  "weight_loss_and_reduced_appetite"
)

exclusion_rows <- bind_rows(
  exclusion_row("Prior gastroscopy (12wk)", "prior_gastroscopy_within_12wk_any"),
  exclusion_row("Prior same symptom (12wk)", "prior_same_symptom_within_12wk_any"),
  # Same idea broken out by category - did the patient have a prior
  # presentation of THIS specific symptom (regardless of which symptom
  # their index presentation itself was); "same symptom" above is just
  # whichever of these 4 matches the patient's own index category.
  bind_rows(lapply(SYMPTOM_CATEGORIES, function(category) {
    exclusion_row(paste0("Prior ", category, " (12wk)"), paste0("prior_", category, "_within_12wk_any"))
  }))
)

# bind_rows fills in NA for whichever columns don't apply to a given row
# set (n_2wk etc. for the exclusion rows; n_excluded/pct_excluded for the
# outcome rows) - no manual NA-filling needed.
table1 <- bind_rows(table1_outcome, exclusion_rows)

if (interactive()) {
  View(table1)
}

write_csv(table1, "output/table1_descriptive.csv")

# Styled HTML saved as .xls (Excel opens it directly) - openxlsx/writexl
# won't install in this Docker image, so this needs no package at all.
# 2-row header: id_cols/single_cols span both header rows; each entry in
# `groups` gets its own "super column" (e.g. "Within 2 weeks") spanning
# n/% sub-columns underneath, labelled generically by the n_/pct_ prefix
# of its column name.
grouped_table_to_html <- function(title, data, id_cols, single_cols, groups) {
  header_row1 <- paste0(
    paste0("<th rowspan='2'>", id_cols, "</th>", collapse = ""),
    paste0("<th rowspan='2'>", single_cols, "</th>", collapse = ""),
    paste0(
      mapply(
        function(label, cols) paste0("<th colspan='", length(cols), "'>", label, "</th>"),
        names(groups), groups
      ),
      collapse = ""
    )
  )
  sub_labels <- c(n = "n", pct = "%")
  header_row2 <- paste0(
    unlist(lapply(groups, function(cols) {
      paste0("<th>", sub_labels[sub("_.*", "", cols)], "</th>", collapse = "")
    })),
    collapse = ""
  )
  col_order <- c(id_cols, single_cols, unlist(groups))
  row_to_html <- function(row) {
    paste0("<tr>", paste0("<td>", ifelse(is.na(row), "", row), "</td>", collapse = ""), "</tr>")
  }
  body_rows <- apply(data[col_order], 1, row_to_html)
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
  grouped_table_to_html(
    "Table 1: % of patients with gastroscopy, by follow-up period, from index presentation (2025)",
    table1,
    id_cols = c("section", "variable", "category"),
    single_cols = "N",
    groups = list(
      "Within 2 weeks" = c("n_2wk", "pct_2wk"),
      "Within 6 weeks" = c("n_6wk", "pct_6wk"),
      "Within 12 weeks" = c("n_12wk", "pct_12wk"),
      "Excluded (informational)" = c("n_excluded", "pct_excluded")
    )
  ),
  "</body></html>"
)
writeLines(html, "output/table1_descriptive.xls")
