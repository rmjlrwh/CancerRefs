# Minimal dataset definition whose only purpose is to describe the `ons_deaths` table
# so that `ehrql create-dummy-tables` can generate a matching dummy_tables/ons_deaths.csv.
# Not part of the real analysis - see generate_dummy_data.sh in this folder.
#
# `ons_deaths` already has exactly one row per patient, so no .first_for_patient()
# aggregation is needed here (unlike the multi-row event tables) - columns can
# be referenced directly.

from ehrql import create_dataset
from ehrql.tables.tpp import ons_deaths

dataset = create_dataset()
dataset.define_population(ons_deaths.exists_for_patient())

dataset.date = ons_deaths.date
dataset.place = ons_deaths.place
dataset.underlying_cause_of_death = ons_deaths.underlying_cause_of_death
dataset.cause_of_death_01 = ons_deaths.cause_of_death_01
dataset.cause_of_death_02 = ons_deaths.cause_of_death_02
dataset.cause_of_death_03 = ons_deaths.cause_of_death_03
dataset.cause_of_death_04 = ons_deaths.cause_of_death_04
dataset.cause_of_death_05 = ons_deaths.cause_of_death_05
dataset.cause_of_death_06 = ons_deaths.cause_of_death_06
dataset.cause_of_death_07 = ons_deaths.cause_of_death_07
dataset.cause_of_death_08 = ons_deaths.cause_of_death_08
dataset.cause_of_death_09 = ons_deaths.cause_of_death_09
dataset.cause_of_death_10 = ons_deaths.cause_of_death_10
dataset.cause_of_death_11 = ons_deaths.cause_of_death_11
dataset.cause_of_death_12 = ons_deaths.cause_of_death_12
dataset.cause_of_death_13 = ons_deaths.cause_of_death_13
dataset.cause_of_death_14 = ons_deaths.cause_of_death_14
dataset.cause_of_death_15 = ons_deaths.cause_of_death_15
