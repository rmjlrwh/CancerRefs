# Preliminary analysis: builds the per-GP-practice "symptom-coding
# reliability" indicator from output/dataset_gp_reliability/dataset.csv.gz
# (built by dataset_definition_gp_reliability.py). For each practice, % of
# patients (among those with a 2021-2025 gastroscopy preceded within 6
# weeks by a primary-care presentation) who had a relevant symptom/
# diagnosis code recorded in the window the dataset definition computed.
# Practices with >=50% are marked "adequate" - this flag is read by
# modelling_analysis.R's EXCLUDE_LOW_RELIABILITY_PRACTICES toggle. See
# docs/analysis-pipeline.md for the full design rationale, including why
# this is a PLACEHOLDER indicator (it currently only checks the 4 existing
# red-flag symptom codelists, not a separate "non-specific symptoms/
# diagnosis" codelist, which doesn't exist in this repo yet).

install.packages("languageserver")
library(tidyverse)

# guess_max = Inf: scan every row before guessing each column's type -
# same reasoning as the other R scripts reading an ehrQL dataset directly.
dataset <- read_csv("output/dataset_gp_reliability/dataset.csv.gz", guess_max = Inf)

ADEQUATE_THRESHOLD_PCT <- 50

gp_reliability_indicator <- dataset %>%
  group_by(practice_pseudo_id) %>%
  summarise(
    n_patients = n(),
    n_with_relevant_code = sum(has_relevant_code, na.rm = TRUE),
    .groups = "drop"
  ) %>%
  mutate(
    pct_with_relevant_code = round(n_with_relevant_code / n_patients * 100, 1),
    adequate_symptom_coding = pct_with_relevant_code >= ADEQUATE_THRESHOLD_PCT
  )

if (interactive()) {
  View(gp_reliability_indicator)
}

write_csv(gp_reliability_indicator, "output/gp_reliability_indicator.csv")
