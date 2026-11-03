# Minimal dataset definition whose only purpose is to describe the `patients` table
# so that `ehrql create-dummy-tables` can generate a matching dummy_tables/patients.csv.
# Not part of the real analysis - see generate_dummy_data.sh in this folder.
#
# `patients` already has exactly one row per patient, so no .first_for_patient()
# aggregation is needed here (unlike the multi-row event tables) - columns can
# be referenced directly.

from ehrql import create_dataset
from ehrql.tables.tpp import patients

dataset = create_dataset()
dataset.define_population(patients.exists_for_patient())

dataset.date_of_birth = patients.date_of_birth
dataset.sex = patients.sex
dataset.date_of_death = patients.date_of_death
