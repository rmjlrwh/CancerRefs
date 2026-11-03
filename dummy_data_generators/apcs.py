# Minimal dataset definition whose only purpose is to describe the `apcs` table
# so that `ehrql create-dummy-tables` can generate a matching dummy_tables/apcs.csv.
# Not part of the real analysis - see generate_dummy_data.sh in this folder.
#
# Every real column is referenced via .first_for_patient() purely so the dummy
# data generator knows to invent values for it - this does NOT collapse the
# generated apcs.csv to one row per patient (it stays a full multi-row event
# table); it only affects this throwaway script's population/columns, which
# your real dataset_definition file is completely free to sort/filter/select
# from however it likes.

from ehrql import create_dataset
from ehrql.tables.tpp import apcs

dataset = create_dataset()
dataset.define_population(apcs.exists_for_patient())

first = apcs.sort_by(apcs.admission_date).first_for_patient()
dataset.apcs_ident = first.apcs_ident
dataset.admission_date = first.admission_date
dataset.discharge_date = first.discharge_date
dataset.discharge_destination = first.discharge_destination
dataset.discharge_method = first.discharge_method
dataset.spell_core_hrg_sus = first.spell_core_hrg_sus
dataset.admission_method = first.admission_method
dataset.primary_diagnosis = first.primary_diagnosis
dataset.secondary_diagnosis = first.secondary_diagnosis
dataset.all_diagnoses = first.all_diagnoses
dataset.all_procedures = first.all_procedures
dataset.days_in_critical_care = first.days_in_critical_care
dataset.patient_classification = first.patient_classification
