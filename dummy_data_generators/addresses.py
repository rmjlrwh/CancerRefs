# Minimal dataset definition whose only purpose is to describe the `addresses` table
# so that `ehrql create-dummy-tables` can generate a matching dummy_tables/addresses.csv.
# Not part of the real analysis - see generate_dummy_data.sh in this folder.
#
# Every real column is referenced via .first_for_patient() purely so the dummy
# data generator knows to invent values for it - this does NOT collapse the
# generated addresses.csv to one row per patient (it stays a full multi-row
# event table); it only affects this throwaway script's population/columns,
# which your real dataset_definition file is completely free to sort/filter/
# select from however it likes.

from ehrql import create_dataset
from ehrql.tables.tpp import addresses

dataset = create_dataset()
dataset.define_population(addresses.exists_for_patient())

first = addresses.sort_by(addresses.start_date).first_for_patient()
dataset.address_id = first.address_id
dataset.start_date = first.start_date
dataset.end_date = first.end_date
dataset.address_type = first.address_type
dataset.rural_urban_classification = first.rural_urban_classification
dataset.imd_rounded = first.imd_rounded
dataset.msoa_code = first.msoa_code
dataset.has_postcode = first.has_postcode
dataset.care_home_is_potential_match = first.care_home_is_potential_match
dataset.care_home_requires_nursing = first.care_home_requires_nursing
dataset.care_home_does_not_require_nursing = first.care_home_does_not_require_nursing
