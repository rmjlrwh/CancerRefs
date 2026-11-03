# Minimal dataset definition whose only purpose is to describe the `opa_diag` table
# so that `ehrql create-dummy-tables` can generate a matching dummy_tables/opa_diag.csv.
# Not part of the real analysis - see generate_dummy_data.sh in this folder.
#
# Every real column is referenced via .first_for_patient() purely so the dummy
# data generator knows to invent values for it - this does NOT collapse the
# generated opa_diag.csv to one row per patient (it stays a full multi-row event
# table); it only affects this throwaway script's population/columns, which
# your real dataset_definition file is completely free to sort/filter/select
# from however it likes.

from ehrql import create_dataset
from ehrql.tables.tpp import opa_diag

dataset = create_dataset()
dataset.define_population(opa_diag.exists_for_patient())

first = opa_diag.sort_by(opa_diag.appointment_date).first_for_patient()
dataset.opa_ident = first.opa_ident
dataset.primary_diagnosis_code = first.primary_diagnosis_code
dataset.primary_diagnosis_code_read = first.primary_diagnosis_code_read
dataset.secondary_diagnosis_code_1 = first.secondary_diagnosis_code_1
dataset.secondary_diagnosis_code_1_read = first.secondary_diagnosis_code_1_read
dataset.appointment_date = first.appointment_date
dataset.referral_request_received_date = first.referral_request_received_date
