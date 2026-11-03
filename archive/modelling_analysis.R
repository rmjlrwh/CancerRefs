# Multilevel (mixed-effects) model of whether a symptom presentation was
# followed by an endoscopy within some number of weeks (currently 6 - see
# the outcome_col switch further down).
#
# A few framing points worth reading before the model itself:
#
# - Outcome: each row is one symptom event with a 0/1 "got an endoscopy
#   within N weeks" result. A mixed model's row-level outcome has to be
#   that binary value, not "rate per 1,000" directly - so this is a
#   mixed-effects LOGISTIC regression (binomial GLMM). A model-predicted
#   rate per 1,000 (in the same units as the descriptive table) is
#   computed separately below, from the model's fitted probabilities.
#
# - Age at presentation (not age at study start): age at presentation
#   varies across a patient's different symptom events and is the
#   clinically relevant age for whether THAT presentation got escalated
#   quickly; age at study start would be one fixed value per patient and
#   wouldn't belong as an event-level effect.
#
# - Patient / GP practice / STP random effects are specified as three
#   separate CROSSED random intercepts, not nested. A patient isn't
#   reliably "inside" one practice across all their events - the
#   overlapping-registration logic in intermediate_tables.R can allocate
#   different events for the same patient to different practices - so this
#   isn't a clean 3-level hierarchy. `(1|a) + (1|b) + (1|c)` is the correct
#   lme4 specification for that; it also still works correctly if the real
#   structure happens to be properly nested, since practice_pseudo_id and
#   patient_id are globally unique identifiers.
#
# - year of presentation is deferred ("[Later]" in the spec) - the variable
#   is created below so it's ready, but not included in the model formula
#   yet.

install.packages("languageserver")
library(tidyverse)
library(lubridate)
library(lme4)
library(broom.mixed)
library(performance)

# Load data (produced by intermediate_tables.R)
load("output/symptoms_events_with_demogs.RData")

symptoms_events_demogs <- symptoms_events_demogs %>%
  mutate(
    year = year(date), # not in the model yet - see note above
    age_at_presentation = floor(as.numeric(date - date_of_birth) / 365.25)
  )

# Deprivation (IMD) quintile - same cut points as descriptive_analysis.R /
# https://docs.opensafely.org/legacy/study-def-tricks/#grouping-imd-by-quintile
# Recomputed here rather than shared, since this is a separate script/
# session loading the same saved .RData independently (imd_quintile itself
# isn't saved in the .RData - only the raw imd_rounded column is).
symptoms_events_demogs <- symptoms_events_demogs %>%
  mutate(
    imd_quintile = case_when(
      is.na(imd_rounded) ~ "Unknown",
      imd_rounded < 32844 * 1 / 5 ~ "1 (most deprived)",
      imd_rounded < 32844 * 2 / 5 ~ "2",
      imd_rounded < 32844 * 3 / 5 ~ "3",
      imd_rounded < 32844 * 4 / 5 ~ "4",
      TRUE ~ "5 (least deprived)"
    )
  )

# Set up predictors as factors with sensible reference categories (lowest
# code = reference: gp_ethnicity 1 = "White British", rural_urban_classification
# 1 = "Urban major conurbation" - see the TPP schema for the full category lists).
#
# rural_urban_classification gets an explicit "Unknown" category for
# missing values here (glmer() does complete-case analysis by default,
# silently dropping any row with a missing value in ANY predictor, which
# previously cut the model down to only 3,106 of 9,499 events - giving
# missingness its own category means those rows stay in the model instead
# of disappearing). gp_ethnicity's missing-value handling ("18 - Missing")
# is now done upstream in dataset_definition_events.py instead, at the
# patient level, so every analysis file sees the same labels - it already
# arrives as a full label like "1 - White British" (never NA) by the time
# it gets here, so no if_else() is needed for it, just setting a sensible
# factor level order with "1 - White British" as the reference.
gp_ethnicity_levels <- c(
  "1 - White British", "2 - White Irish", "3 - Other White",
  "4 - White and Caribbean", "5 - White and African", "6 - White and Asian",
  "7 - Other mixed", "8 - Indian", "9 - Pakistani", "10 - Bangladeshi",
  "11 - Other South Asian", "12 - Caribbean", "13 - African",
  "14 - Other Black", "15 - Chinese", "16 - All other ethnic groups",
  "17 - Not stated", "18 - Missing"
)

model_data <- symptoms_events_demogs %>%
  mutate(
    symptom_category = factor(symptom_category),
    sex = factor(sex),
    imd_quintile = factor(
      imd_quintile,
      levels = c("1 (most deprived)", "2", "3", "4", "5 (least deprived)", "Unknown")
    ),
    rural_urban_classification = factor(
      if_else(is.na(rural_urban_classification), "Unknown", as.character(rural_urban_classification)),
      levels = c(as.character(1:8), "Unknown")
    ),
    gp_ethnicity = factor(gp_ethnicity, levels = gp_ethnicity_levels)
  )

# NB: gp_ethnicity categories with zero endoscopy events are deliberately
# NOT collapsed into "Unknown" (or anywhere else) - a real, known ethnicity
# stays as its own category even if that causes the model to fail with
# complete separation. "Unknown" is only for genuinely missing ethnicity
# (handled upstream in intermediate_tables.R). A separation failure here is
# a signal to look at that category specifically, not something to paper
# over by merging it away.

if (interactive()) {
  View(model_data %>% count(symptom_category, sex, imd_quintile, rural_urban_classification, gp_ethnicity))
}

# Outcome window currently in use - change this single line to switch which
# "endoscopy within N weeks" column the model predicts. Set to 6 weeks for
# now to get bigger counts (less sparse than 2 weeks, which is what was
# causing some of the separation/convergence issues seen earlier); likely
# to move back to endoscopy_within_2wk later. Same constant exists in
# descriptive_analysis.R - change both together. reformulate() builds the
# model formula with this as the response, since glmer() needs an actual
# formula object, not a string.
outcome_col <- "endoscopy_within_6wk"

# The model. bobyqa is lme4's recommended optimizer for better convergence
# with multiple random effects - still worth checking the convergence
# warnings below given how sparse dummy data is (few events per
# practice/STP, as seen throughout the earlier descriptive analysis) - this
# is much more likely to converge cleanly against real data with fuller
# coverage per group.
model <- glmer(
  reformulate(
    c(
      "symptom_category", "age_at_presentation", "sex", "imd_quintile",
      "rural_urban_classification", "gp_ethnicity",
      "(1 | patient_id)", "(1 | practice_pseudo_id)", "(1 | practice_stp)"
    ),
    response = outcome_col
  ),
  data = model_data,
  family = binomial,
  control = glmerControl(optimizer = "bobyqa")
)

cat("=== Model summary ===\n")
print(summary(model))

if (!is.null(model@optinfo$conv$lme4$messages)) {
  cat("\n=== Convergence messages ===\n")
  print(model@optinfo$conv$lme4$messages)
}

# Fixed effects as odds ratios with 95% CIs.
fixed_effects <- tidy(
  model,
  effects = "fixed",
  conf.int = TRUE,
  exponentiate = TRUE
) %>%
  rename(odds_ratio = estimate, conf_low = conf.low, conf_high = conf.high)

# Random effect variance components - how much outcome variation sits at
# the patient, practice, and STP levels.
random_effects_variance <- as_tibble(VarCorr(model)) %>%
  select(group = grp, variance = vcov, sd = sdcor)

# Intraclass correlation per grouping level (what proportion of the total
# variance each level - patient/practice/STP - accounts for).
icc_by_group <- icc(model, by_group = TRUE)

# Model-predicted rate per 1,000, for comparison with the unadjusted rate
# table elsewhere - the average of the model's fitted probabilities across
# all observations, scaled to the same units.
predicted_rate_per_1000 <- mean(predict(model, type = "response"), na.rm = TRUE) * 1000

model_summary <- tibble(
  n_observations = nobs(model),
  n_patients = n_distinct(model_data$patient_id),
  n_practices = n_distinct(model_data$practice_pseudo_id),
  n_stps = n_distinct(model_data$practice_stp),
  predicted_rate_per_1000 = predicted_rate_per_1000
)

if (interactive()) {
  View(fixed_effects)
  View(random_effects_variance)
  View(model_summary)
}

# Save - the fitted model object itself, plus the tidied tables so later
# scripts can use them without refitting the model.
saveRDS(model, "output/modelling_analysis_model.rds")
write_csv(fixed_effects, "output/modelling_fixed_effects.csv")
write_csv(random_effects_variance, "output/modelling_random_effects_variance.csv")
write_csv(model_summary, "output/modelling_summary.csv")
