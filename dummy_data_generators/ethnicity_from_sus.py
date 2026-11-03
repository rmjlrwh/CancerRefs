# Minimal dataset definition whose only purpose is to describe the
# `ethnicity_from_sus` table so that `ehrql create-dummy-tables` can generate
# a matching dummy_tables/ethnicity_from_sus.csv.
# Not part of the real analysis - see generate_dummy_data.sh in this folder.
#
# `ethnicity_from_sus` already has exactly one row per patient, so no
# .first_for_patient() aggregation is needed here (unlike the multi-row
# event tables) - the column can be referenced directly.

from ehrql import create_dataset
from ehrql.tables.tpp import ethnicity_from_sus

dataset = create_dataset()
dataset.define_population(ethnicity_from_sus.exists_for_patient())

dataset.code = ethnicity_from_sus.code
