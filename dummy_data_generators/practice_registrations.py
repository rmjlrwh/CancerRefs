# Minimal dataset definition whose only purpose is to describe the
# `practice_registrations` table so that `ehrql create-dummy-tables` can generate
# a matching dummy_tables/practice_registrations.csv.
# Not part of the real analysis - see generate_dummy_data.sh in this folder.
#
# Every real column is referenced via .first_for_patient() purely so the dummy
# data generator knows to invent values for it - this does NOT collapse the
# generated practice_registrations.csv to one row per patient (it stays a full
# multi-row event table); it only affects this throwaway script's
# population/columns, which your real dataset_definition file is completely
# free to sort/filter/select from however it likes.

from ehrql import create_dataset
from ehrql.tables.tpp import practice_registrations

dataset = create_dataset()
dataset.define_population(practice_registrations.exists_for_patient())

first = practice_registrations.sort_by(practice_registrations.start_date).first_for_patient()
dataset.start_date = first.start_date
dataset.end_date = first.end_date
dataset.practice_pseudo_id = first.practice_pseudo_id
dataset.practice_stp = first.practice_stp
dataset.practice_nuts1_region_name = first.practice_nuts1_region_name
