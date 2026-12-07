# Multilevel (binomial GLMM) models of endoscopy within 6 weeks of a
# symptom presentation. One set of 4 nested models (0 baseline, 1
# clinical, 2 demographic, 3 stp) per symptom category, stratified, each
# on that symptom's cohort, PLUS the same 4-stage build-up fit once more
# on the pooled all-symptoms combined cohort (see run_combined_model()
# below) - both produced by descriptive_analysis_modelling_cohorts.R,
# which builds and saves all the cohorts this file loads. See
# docs/analysis-pipeline.md for the full design rationale.
#

install.packages("languageserver")
library(tidyverse)
library(lme4)
library(broom.mixed)

# Load the 4 pre-built per-symptom cohorts plus the combined cohort
# (produced by descriptive_analysis_modelling_cohorts.R)
load("output/modelling_cohorts.RData")

# Sensitivity analysis: flip to TRUE and rerun to fit all 4 symptoms'
# models AND the combined model excluding patients registered at a GP
# practice flagged as having inadequate symptom-coding reliability (see
# gp_reliability_indicator.R - a preliminary analysis on a different,
# broader population than these cohorts). A practice with no row in that
# indicator (no qualifying patients in 2021-2025) is of UNKNOWN
# reliability, not excluded - absence of evidence isn't evidence of a
# problem.
EXCLUDE_LOW_RELIABILITY_PRACTICES <- FALSE

if (EXCLUDE_LOW_RELIABILITY_PRACTICES) {
  gp_reliability <- read_csv("output/gp_reliability_indicator.csv")
  low_reliability_practices <- gp_reliability %>%
    filter(!adequate_symptom_coding) %>%
    pull(practice_pseudo_id)
  modelling_cohorts <- lapply(
    modelling_cohorts,
    function(cohort) filter(cohort, !practice_pseudo_id %in% low_reliability_practices)
  )
  combined_cohort <- filter(combined_cohort, !practice_pseudo_id %in% low_reliability_practices)
}

# The outcome (endoscopy_within_6wk) is written directly into each of the
# 4 models' formulas below, not held in one variable - to switch to a
# different "endoscopy within N weeks" column, update all 4. (The matching
# single-variable switch in descriptive_analysis.R and
# descriptive_analysis_modelling_cohorts.R is unaffected by this.)

# Each model from 1 onward lists all 4 symptom categories' own
# prior_<category>_within_12wk flags (not just the other 3) - a cohort's
# own flag is always FALSE for its patients (recent same-symptom
# presentations were already excluded when the cohort was built), so
# glmer() just drops it as a constant predictor.
#
# Can run for just one symptom when developing/debugging,
# e.g. result <- run_models_for_symptom("dysphagia");
# summary(result$models[["2_demographic"]])
#
# Each tryCatch returns NULL (with a message) instead of stopping the
# whole script if a model errors out
run_models_for_symptom <- function(symptom) {
  cohort <- modelling_cohorts[[symptom]]

  model_0_baseline <- tryCatch(
    glmer(
      endoscopy_within_6wk ~ month_of_presentation + (1 | practice_pseudo_id),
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
      endoscopy_within_6wk ~ month_of_presentation + age_at_presentation + sex +
        prior_abdominal_pain_within_12wk + prior_dysphagia_within_12wk +
        prior_nausea_and_vomiting_within_12wk +
        prior_weight_loss_and_reduced_appetite_within_12wk +
        (1 | practice_pseudo_id),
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
      endoscopy_within_6wk ~ month_of_presentation + age_at_presentation + sex +
        prior_abdominal_pain_within_12wk + prior_dysphagia_within_12wk +
        prior_nausea_and_vomiting_within_12wk +
        prior_weight_loss_and_reduced_appetite_within_12wk +
        imd_quintile + rural_urban_broad + gp_ethnicity_broad +
        (1 | practice_pseudo_id),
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
      endoscopy_within_6wk ~ month_of_presentation + age_at_presentation + sex +
        prior_abdominal_pain_within_12wk + prior_dysphagia_within_12wk +
        prior_nausea_and_vomiting_within_12wk +
        prior_weight_loss_and_reduced_appetite_within_12wk +
        imd_quintile + rural_urban_broad + gp_ethnicity_broad +
        (1 | practice_pseudo_id) + (1 | practice_stp),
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

# All-symptoms combined model: same 4-stage build-up as
# run_models_for_symptom() above, fit once on the pooled combined_cohort
# instead of once per symptom category. Two differences from the
# stratified models, both reflecting that this cohort pools every symptom
# rather than being restricted to one:
#   - symptom_category (which of the 4 symptoms this patient's index
#     presentation actually was) is added as a covariate from model 1
#     onward, alongside the same prior_<category>_within_12wk flags the
#     stratified models use.
#   - combined_cohort was NOT filtered on a same-symptom-in-prior-3-months
#     exclusion (see build_combined_cohort() in
#     descriptive_analysis_modelling_cohorts.R) - only prior gastroscopy.
run_combined_model <- function(cohort) {
  model_0_baseline <- tryCatch(
    glmer(
      endoscopy_within_6wk ~ month_of_presentation + (1 | practice_pseudo_id),
      data = cohort,
      family = binomial,
      control = glmerControl(optimizer = "bobyqa")
    ),
    error = function(e) {
      cat("Model 0_baseline for combined failed to fit:", conditionMessage(e), "\n")
      NULL
    }
  )

  model_1_clinical <- tryCatch(
    glmer(
      endoscopy_within_6wk ~ month_of_presentation + age_at_presentation + sex +
        symptom_category +
        prior_abdominal_pain_within_12wk + prior_dysphagia_within_12wk +
        prior_nausea_and_vomiting_within_12wk +
        prior_weight_loss_and_reduced_appetite_within_12wk +
        (1 | practice_pseudo_id),
      data = cohort,
      family = binomial,
      control = glmerControl(optimizer = "bobyqa")
    ),
    error = function(e) {
      cat("Model 1_clinical for combined failed to fit:", conditionMessage(e), "\n")
      NULL
    }
  )

  model_2_demographic <- tryCatch(
    glmer(
      endoscopy_within_6wk ~ month_of_presentation + age_at_presentation + sex +
        symptom_category +
        prior_abdominal_pain_within_12wk + prior_dysphagia_within_12wk +
        prior_nausea_and_vomiting_within_12wk +
        prior_weight_loss_and_reduced_appetite_within_12wk +
        imd_quintile + rural_urban_broad + gp_ethnicity_broad +
        (1 | practice_pseudo_id),
      data = cohort,
      family = binomial,
      control = glmerControl(optimizer = "bobyqa")
    ),
    error = function(e) {
      cat("Model 2_demographic for combined failed to fit:", conditionMessage(e), "\n")
      NULL
    }
  )

  model_3_stp <- tryCatch(
    glmer(
      endoscopy_within_6wk ~ month_of_presentation + age_at_presentation + sex +
        symptom_category +
        prior_abdominal_pain_within_12wk + prior_dysphagia_within_12wk +
        prior_nausea_and_vomiting_within_12wk +
        prior_weight_loss_and_reduced_appetite_within_12wk +
        imd_quintile + rural_urban_broad + gp_ethnicity_broad +
        (1 | practice_pseudo_id) + (1 | practice_stp),
      data = cohort,
      family = binomial,
      control = glmerControl(optimizer = "bobyqa")
    ),
    error = function(e) {
      cat("Model 3_stp for combined failed to fit:", conditionMessage(e), "\n")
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
# One list per output table, keyed "<symptom> <model_label>", filled in as
# we go and bound into one tibble each after the loop.
fixed_effects_list <- list()
model_summary_list <- list()
models <- list()

# Loop over each symptom's cohort (named list from modelling_cohorts),
# plus "combined" (the pooled all-symptoms cohort/model), fit each one's 4
# models, then loop over those models to tidy/store each one. Keying the
# combined entry this way means it falls out of the rest of the loop
# below for free, with no special-casing beyond the dispatch here.
all_cohort_results <- c(
  setNames(lapply(names(modelling_cohorts), run_models_for_symptom), names(modelling_cohorts)),
  list(combined = run_combined_model(combined_cohort))
)

for (symptom in names(all_cohort_results)) {
  result <- all_cohort_results[[symptom]]
  cohort <- result$cohort

  # Quick manual check of predictor sparsity for this cohort when running
  # interactively (not shown in a plain script run).
  if (interactive()) {
    View(cohort %>% count(sex, imd_quintile, rural_urban_broad, gp_ethnicity_broad))
  }

  for (model_label in names(result$models)) {
    cat("\n==================== ", symptom, " - ", model_label, " ====================\n")

    model <- result$models[[model_label]]
    if (is.null(model)) {
      next # this model failed to fit (see run_models_for_symptom) - skip it
    }

    models[[paste(symptom, model_label, sep = "__")]] <- model

    cat("=== Model summary:", symptom, "-", model_label, "===\n")
    print(summary(model))

    # lme4 reports convergence problems as warnings, not errors, so they
    # don't trigger the tryCatch above - print them out explicitly instead.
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

# Collapse each symptom/model's list entries into one tibble per table.
fixed_effects <- bind_rows(fixed_effects_list)
model_summary <- bind_rows(model_summary_list)

if (interactive()) {
  View(fixed_effects)
  View(model_summary)
}

# ---- GP practice variance summary: the headline result ----
# For each cohort (combined, then each symptom category) and each of
# models 0-3, reports 3 things about the GP-practice random intercept
# (STP, model 3's second random effect, isn't part of this table - only
# ever practice-level variance below):
#   1. pct_variance_explained - the standard "proportional change in
#      variance" statistic for nested multilevel models: how much of
#      model 0's (baseline) between-practice variance has been accounted
#      for by this model's extra covariates. Always 0 for 0_baseline
#      itself, since it IS the reference.
#   2. practice_variance - the raw variance (tau^2) of the practice
#      random intercept.
#   3. modelled_prob_p25/p75 - the modelled outcome probability for a
#      practice at the 25th/75th percentile of the (assumed Normal(0,
#      practice_variance), per glmer's own modelling assumption)
#      between-practice distribution, i.e. the probability spread across
#      the middle 50% of practices, holding the model's reference patient
#      profile (its fixed-effect intercept) fixed. Same
#      qnorm(percentile)*sd + intercept, then plogis(), pattern used for
#      this before (https://github.com/rmjlrwh/DxWaitingTimes2/blob/main/R/An_2a_models_2.R).
MODEL_STAGES <- c("0_baseline", "1_clinical", "2_demographic", "3_stp")

practice_variance_rows <- list()
for (symptom in names(all_cohort_results)) {
  baseline_model <- models[[paste(symptom, "0_baseline", sep = "__")]]
  baseline_var <- if (is.null(baseline_model)) {
    NA_real_
  } else {
    as_tibble(VarCorr(baseline_model)) %>%
      filter(grp == "practice_pseudo_id") %>%
      pull(vcov)
  }

  for (model_stage in MODEL_STAGES) {
    model <- models[[paste(symptom, model_stage, sep = "__")]]
    if (is.null(model)) {
      next # this model failed to fit (see run_models_for_symptom) - skip it
    }

    practice_var <- as_tibble(VarCorr(model)) %>%
      filter(grp == "practice_pseudo_id") %>%
      pull(vcov)
    practice_sd <- sqrt(practice_var)
    mean_logit <- fixef(model)[["(Intercept)"]]

    practice_variance_rows[[paste(symptom, model_stage)]] <- tibble(
      symptom_category = symptom,
      model_stage = model_stage,
      pct_variance_explained = if (is.na(baseline_var) || baseline_var == 0) {
        NA_real_
      } else {
        round((baseline_var - practice_var) / baseline_var * 100, 1)
      },
      practice_variance = round(practice_var, 4),
      modelled_prob_p25 = round(plogis(qnorm(0.25) * practice_sd + mean_logit) * 100, 1),
      modelled_prob_p75 = round(plogis(qnorm(0.75) * practice_sd + mean_logit) * 100, 1)
    )
  }
}

# Wide: one row per cohort, columns grouped by model stage (each stage's
# 4 metrics as its own "super column" group, like Table 1's follow-up
# periods) - row order starts with "combined", then each symptom category
# in the same order as everywhere else (names(modelling_cohorts)).
practice_variance_summary <- bind_rows(practice_variance_rows) %>%
  mutate(symptom_category = factor(symptom_category, levels = c("combined", names(modelling_cohorts)))) %>%
  pivot_wider(
    id_cols = symptom_category,
    names_from = model_stage,
    values_from = c(pct_variance_explained, practice_variance, modelled_prob_p25, modelled_prob_p75),
    names_glue = "{model_stage}_{.value}"
  ) %>%
  arrange(symptom_category) %>%
  mutate(symptom_category = as.character(symptom_category)) %>%
  select(
    symptom_category,
    all_of(unlist(lapply(
      MODEL_STAGES,
      function(m) paste0(m, "_", c("pct_variance_explained", "practice_variance", "modelled_prob_p25", "modelled_prob_p75"))
    )))
  )

if (interactive()) {
  View(practice_variance_summary)
}

# Save - models as one named list (keyed "<symptom>__<model>"), plus the
# tidied tables, so later scripts can use them without refitting.
saveRDS(models, "output/modelling_analysis_models.rds")
write_csv(fixed_effects, "output/modelling_fixed_effects.csv")
write_csv(practice_variance_summary, "output/modelling_random_effects_variance.csv")
write_csv(model_summary, "output/modelling_summary.csv")

# Styled HTML saved as .xls (Excel opens it directly), same 2-row grouped
# header style as Table 1 (descriptive_analysis.R) - openxlsx/writexl
# won't install in this Docker image, so this needs no package at all.
grouped_table_to_html <- function(title, data, id_cols, groups, sub_labels) {
  header_row1 <- paste0(
    paste0("<th rowspan='2'>", id_cols, "</th>", collapse = ""),
    paste0(
      mapply(
        function(label, cols) paste0("<th colspan='", length(cols), "'>", label, "</th>"),
        names(groups), groups
      ),
      collapse = ""
    )
  )
  header_row2 <- paste(rep(paste0("<th>", sub_labels, "</th>", collapse = ""), length(groups)), collapse = "")
  col_order <- c(id_cols, unlist(groups))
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

MODEL_STAGE_LABELS <- c(
  "0_baseline" = "Model 0: baseline",
  "1_clinical" = "Model 1: + clinical",
  "2_demographic" = "Model 2: + demographic",
  "3_stp" = "Model 3: + STP"
)

html <- paste0(
  "<html><head><meta charset='utf-8'>",
  "<style>table { border-collapse: collapse; } td, th { padding: 4px 8px; }</style>",
  "</head><body>",
  grouped_table_to_html(
    "GP practice variance: % explained vs baseline, raw variance, and modelled probability range (25th-75th percentile practice), by model",
    practice_variance_summary,
    id_cols = "symptom_category",
    groups = setNames(
      lapply(MODEL_STAGES, function(m) paste0(m, "_", c("pct_variance_explained", "practice_variance", "modelled_prob_p25", "modelled_prob_p75"))),
      MODEL_STAGE_LABELS[MODEL_STAGES]
    ),
    sub_labels = c("% variance explained", "Practice variance", "Modelled prob. (25th %ile)", "Modelled prob. (75th %ile)")
  ),
  "</body></html>"
)
writeLines(html, "output/modelling_random_effects_variance.xls")
