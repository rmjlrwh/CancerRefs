# Multilevel (binomial GLMM) models of endoscopy within 4 weeks of a
# symptom presentation. One set of 4 nested models (0 baseline, 1
# clinical, 2 demographic, 3 stp) per symptom category, stratified, each
# on that symptom's cohort (see descriptive_analysis_modelling_cohorts.R,
# which builds and saves the cohorts this file loads). See
# docs/analysis-pipeline.md for the full design rationale.
#
# Two non-obvious things worth knowing before reading on:
# - No patient-level random intercept: each cohort is already one row per
#   patient, so it would be unidentifiable.
# - symptom_category is never a fixed effect: it's constant within each
#   symptom's own cohort (that's what "stratified" means here).

install.packages("languageserver")
library(tidyverse)
library(lme4)
library(broom.mixed)

# Load the 4 pre-built per-symptom cohorts (produced by
# descriptive_analysis_modelling_cohorts.R) - a named list, one data frame
# per symptom, already with all the predictor columns (month_of_presentation,
# age_at_presentation, sex, the prior_<category>_within_12wk flags,
# imd_quintile, rural_urban_broad, gp_ethnicity_broad) ready to use.
load("output/modelling_cohorts.RData")

# Change this one line (and the matching ones in descriptive_analysis.R
# and descriptive_analysis_modelling_cohorts.R) to switch which
# "endoscopy within N weeks" column everything predicts.
outcome_col <- "endoscopy_within_4wk"

# All 4 symptom categories' prior_<category>_within_12wk flags, used as
# clinical predictors from model 1 onward (see intermediate_tables.R) -
# ALWAYS all 4, in every symptom's models, including that cohort's own
# symptom. That looks odd at first (why ask "did a dysphagia patient have
# prior dysphagia?"), but it's harmless: every cohort already excludes
# anyone with a recent prior SAME-symptom presentation
# (prior_same_symptom_within_12wk, applied when the cohort was built), so
# a cohort's own flag is guaranteed FALSE for every one of its patients -
# a constant predictor, which glmer() just drops silently since these
# flags are kept as plain logical, not factors (a constant-value FACTOR
# predictor would hard-error instead - see the note in
# docs/analysis-pipeline.md). Using the same static list everywhere, rather
# than excluding the 1 matching category per symptom, keeps every model
# below identical except for which cohort's data it's fit on.
PRIOR_SYMPTOM_FLAGS <- paste0("prior_", names(modelling_cohorts), "_within_12wk")

# Runs all 4 nested models for one symptom's cohort. Every model's full
# term list is identical for every symptom (PRIOR_SYMPTOM_FLAGS above is a
# fixed constant, not computed per symptom) - the ONLY thing that varies
# below is which cohort's data each model is fit on. Each model is its own
# complete, standalone tryCatch(glmer(...)) call (no shared fitting
# helper) - more repetition (family/control repeated 4 times), but every
# model's full definition is visible in one place with nothing hidden
# behind a wrapper. Easy to see exactly what's in any one model at a
# glance, and easy to run for just one symptom when developing/debugging,
# e.g. result <- run_models_for_symptom("dysphagia");
# summary(result$models[["2_demographic"]])
#
# Each tryCatch returns NULL (with a message) instead of stopping the
# whole script if a model errors out - a real risk with these small,
# sparse symptom-stratified cohorts. Convergence WARNINGS (not hard
# errors) are left visible, not suppressed.
run_models_for_symptom <- function(symptom) {
  cohort <- modelling_cohorts[[symptom]]

  model_0_baseline <- tryCatch(
    glmer(
      reformulate(
        c("month_of_presentation", "(1 | practice_pseudo_id)"),
        response = outcome_col
      ),
      data = cohort,
      family = binomial,
      control = glmerControl(optimizer = "bobyqa")
    ),
    error = function(e) {
      cat("Model 0_baseline for", symptom, "failed to fit:", conditionMessage(e), "\n")
      NULL
    }
  )

  model_1_clinical <- tryCatch(
    glmer(
      reformulate(
        c(
          "month_of_presentation", "age_at_presentation", "sex",
          PRIOR_SYMPTOM_FLAGS,
          "(1 | practice_pseudo_id)"
        ),
        response = outcome_col
      ),
      data = cohort,
      family = binomial,
      control = glmerControl(optimizer = "bobyqa")
    ),
    error = function(e) {
      cat("Model 1_clinical for", symptom, "failed to fit:", conditionMessage(e), "\n")
      NULL
    }
  )

  model_2_demographic <- tryCatch(
    glmer(
      reformulate(
        c(
          "month_of_presentation", "age_at_presentation", "sex",
          PRIOR_SYMPTOM_FLAGS,
          "imd_quintile", "rural_urban_broad", "gp_ethnicity_broad",
          "(1 | practice_pseudo_id)"
        ),
        response = outcome_col
      ),
      data = cohort,
      family = binomial,
      control = glmerControl(optimizer = "bobyqa")
    ),
    error = function(e) {
      cat("Model 2_demographic for", symptom, "failed to fit:", conditionMessage(e), "\n")
      NULL
    }
  )

  model_3_stp <- tryCatch(
    glmer(
      reformulate(
        c(
          "month_of_presentation", "age_at_presentation", "sex",
          PRIOR_SYMPTOM_FLAGS,
          "imd_quintile", "rural_urban_broad", "gp_ethnicity_broad",
          "(1 | practice_pseudo_id)", "(1 | practice_stp)"
        ),
        response = outcome_col
      ),
      data = cohort,
      family = binomial,
      control = glmerControl(optimizer = "bobyqa")
    ),
    error = function(e) {
      cat("Model 3_stp for", symptom, "failed to fit:", conditionMessage(e), "\n")
      NULL
    }
  )

  list(
    cohort = cohort,
    models = list(
      "0_baseline" = model_0_baseline,
      "1_clinical" = model_1_clinical,
      "2_demographic" = model_2_demographic,
      "3_stp" = model_3_stp
    )
  )
}

# ---- Run for every symptom, collecting results into combined tables ----
fixed_effects_list <- list()
random_effects_variance_list <- list()
model_summary_list <- list()
models <- list()

for (symptom in names(modelling_cohorts)) {
  result <- run_models_for_symptom(symptom)
  cohort <- result$cohort

  if (interactive()) {
    View(cohort %>% count(sex, imd_quintile, rural_urban_broad, gp_ethnicity_broad))
  }

  for (model_label in names(result$models)) {
    cat("\n==================== ", symptom, " - ", model_label, " ====================\n")

    model <- result$models[[model_label]]
    if (is.null(model)) {
      next
    }

    models[[paste(symptom, model_label, sep = "__")]] <- model

    cat("=== Model summary:", symptom, "-", model_label, "===\n")
    print(summary(model))

    if (!is.null(model@optinfo$conv$lme4$messages)) {
      cat("\n=== Convergence messages:", symptom, "-", model_label, "===\n")
      print(model@optinfo$conv$lme4$messages)
    }

    # Fixed effects as odds ratios with 95% CIs.
    fixed_effects_list[[paste(symptom, model_label)]] <- tidy(
      model,
      effects = "fixed",
      conf.int = TRUE,
      exponentiate = TRUE
    ) %>%
      rename(odds_ratio = estimate, conf_low = conf.low, conf_high = conf.high) %>%
      mutate(symptom_category = symptom, model_stage = model_label, .before = 1)

    # Random effect variance - practice, and from model 3 onward STP.
    random_effects_variance_list[[paste(symptom, model_label)]] <- as_tibble(VarCorr(model)) %>%
      select(group = grp, variance = vcov, sd = sdcor) %>%
      mutate(symptom_category = symptom, model_stage = model_label, .before = 1)

    # n_patients should equal n_observations (sanity check: one row per
    # patient within this symptom's cohort).
    model_summary_list[[paste(symptom, model_label)]] <- tibble(
      symptom_category = symptom,
      model_stage = model_label,
      n_observations = nobs(model),
      n_patients = n_distinct(cohort$patient_id),
      n_practices = n_distinct(cohort$practice_pseudo_id),
      n_stps = n_distinct(cohort$practice_stp)
    )
  }
}

fixed_effects <- bind_rows(fixed_effects_list)
random_effects_variance <- bind_rows(random_effects_variance_list)
model_summary <- bind_rows(model_summary_list)

if (interactive()) {
  View(fixed_effects)
  View(random_effects_variance)
  View(model_summary)
}

# Save - models as one named list (keyed "<symptom>__<model>"), plus the
# tidied tables, so later scripts can use them without refitting. The
# practice-level variance comparison across model stages (the headline
# result) can be read straight off random_effects_variance by filtering
# to group == "practice_pseudo_id" - not worth a separate redundant file.
saveRDS(models, "output/modelling_analysis_models.rds")
write_csv(fixed_effects, "output/modelling_fixed_effects.csv")
write_csv(random_effects_variance, "output/modelling_random_effects_variance.csv")
write_csv(model_summary, "output/modelling_summary.csv")
