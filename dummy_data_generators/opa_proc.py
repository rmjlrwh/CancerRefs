# Minimal dataset definition whose only purpose is to describe the `opa_proc` table
# so that `ehrql create-dummy-tables` can generate a matching dummy_tables/opa_proc.csv.
# Not part of the real analysis - see generate_dummy_data.sh in this folder.
#
# Every real column is referenced via .first_for_patient() purely so the dummy
# data generator knows to invent values for it - this does NOT collapse the
# generated opa_proc.csv to one row per patient (it stays a full multi-row event
# table); it only affects this throwaway script's population/columns, which
# your real dataset_definition file is completely free to sort/filter/select
# from however it likes.

from ehrql import create_dataset
from ehrql.tables.tpp import opa_proc

dataset = create_dataset()
dataset.define_population(opa_proc.exists_for_patient())

first = opa_proc.sort_by(opa_proc.appointment_date).first_for_patient()
dataset.opa_ident = first.opa_ident
dataset.primary_procedure_code = first.primary_procedure_code
dataset.primary_procedure_code_read = first.primary_procedure_code_read
dataset.procedure_code_2 = first.procedure_code_2
dataset.procedure_code_2_read = first.procedure_code_2_read
dataset.appointment_date = first.appointment_date
dataset.referral_request_received_date = first.referral_request_received_date
