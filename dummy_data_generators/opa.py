# Minimal dataset definition whose only purpose is to describe the `opa` table
# so that `ehrql create-dummy-tables` can generate a matching dummy_tables/opa.csv.
# Not part of the real analysis - see generate_dummy_data.sh in this folder.
#
# Every real column is referenced via .first_for_patient() purely so the dummy
# data generator knows to invent values for it - this does NOT collapse the
# generated opa.csv to one row per patient (it stays a full multi-row event
# table); it only affects this throwaway script's population/columns, which
# your real dataset_definition file is completely free to sort/filter/select
# from however it likes.

from ehrql import create_dataset
from ehrql.tables.tpp import opa

dataset = create_dataset()
dataset.define_population(opa.exists_for_patient())

first = opa.sort_by(opa.appointment_date).first_for_patient()
dataset.opa_ident = first.opa_ident
dataset.appointment_date = first.appointment_date
dataset.attendance_status = first.attendance_status
dataset.consultation_medium_used = first.consultation_medium_used
dataset.first_attendance = first.first_attendance
dataset.hrg_code = first.hrg_code
dataset.outcome_of_attendance = first.outcome_of_attendance
dataset.referral_request_received_date = first.referral_request_received_date
dataset.treatment_function_code = first.treatment_function_code
