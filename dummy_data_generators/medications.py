# Minimal dataset definition whose only purpose is to describe the `medications` table
# so that `ehrql create-dummy-tables` can generate a matching dummy_tables/medications.csv.
# Not part of the real analysis - see generate_dummy_data.sh in this folder.
#
# Every real column is referenced via .first_for_patient() purely so the dummy
# data generator knows to invent values for it - this does NOT collapse the
# generated medications.csv to one row per patient (it stays a full multi-row
# event table); it only affects this throwaway script's population/columns,
# which your real dataset_definition file is completely free to sort/filter/
# select from however it likes.

from ehrql import create_dataset
from ehrql.tables.tpp import medications

dataset = create_dataset()
dataset.define_population(medications.exists_for_patient())

first = medications.sort_by(medications.date).first_for_patient()
dataset.date = first.date
dataset.dmd_code = first.dmd_code
dataset.consultation_id = first.consultation_id
