# Minimal dataset definition whose only purpose is to describe the `clinical_events`
# table so that `ehrql create-dummy-tables` can generate a matching
# dummy_tables/clinical_events.csv.
# Not part of the real analysis - see generate_dummy_data.sh in this folder.
#
# Every real column is referenced via .first_for_patient() purely so the dummy
# data generator knows to invent values for it - this does NOT collapse the
# generated clinical_events.csv to one row per patient (it stays a full
# multi-row event table); it only affects this throwaway script's
# population/columns, which your real dataset_definition file is completely
# free to sort/filter/select from however it likes.

from ehrql import create_dataset
from ehrql.tables.tpp import clinical_events

dataset = create_dataset()
dataset.define_population(clinical_events.exists_for_patient())

first = clinical_events.sort_by(clinical_events.date).first_for_patient()
dataset.date = first.date
dataset.snomedct_code = first.snomedct_code
dataset.ctv3_code = first.ctv3_code
dataset.numeric_value = first.numeric_value
dataset.consultation_id = first.consultation_id
