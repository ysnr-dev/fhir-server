# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_07_110000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

  create_table "access_tokens", force: :cascade do |t|
    t.string "token_digest", null: false
    t.string "oauth_client_id", null: false
    t.string "scopes", null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "revoked_at"
    t.bigint "user_id"
    t.string "patient_id"
    t.bigint "authorization_code_id"
    t.string "practitioner_id"
    t.string "encounter_id"
    t.index ["authorization_code_id"], name: "index_access_tokens_on_authorization_code_id"
    t.index ["expires_at"], name: "index_access_tokens_on_expires_at"
    t.index ["oauth_client_id"], name: "index_access_tokens_on_oauth_client_id"
    t.index ["token_digest"], name: "index_access_tokens_on_token_digest", unique: true
    t.index ["user_id"], name: "index_access_tokens_on_user_id"
  end

  create_table "allergy_intolerances", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "clinical_status"
    t.string "verification_status"
    t.string "type_code"
    t.string "category_code"
    t.string "criticality"
    t.string "code_value"
    t.string "code_text"
    t.string "patient_reference"
    t.datetime "recorded_time"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "onset_time"
    t.index ["category_code"], name: "index_allergy_intolerances_on_category_code"
    t.index ["clinical_status"], name: "index_allergy_intolerances_on_clinical_status"
    t.index ["code_value"], name: "index_allergy_intolerances_on_code_value"
    t.index ["content"], name: "index_allergy_intolerances_on_content", using: :gin
    t.index ["criticality"], name: "index_allergy_intolerances_on_criticality"
    t.index ["deleted"], name: "index_allergy_intolerances_on_deleted"
    t.index ["last_updated"], name: "index_allergy_intolerances_on_last_updated"
    t.index ["onset_time"], name: "index_allergy_intolerances_on_onset_time"
    t.index ["patient_reference"], name: "index_allergy_intolerances_on_patient_reference"
    t.index ["recorded_time"], name: "index_allergy_intolerances_on_recorded_time"
  end

  create_table "appointments", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "status"
    t.string "appointment_type"
    t.string "patient_reference"
    t.datetime "start_time"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["appointment_type"], name: "index_appointments_on_appointment_type"
    t.index ["content"], name: "index_appointments_on_content", using: :gin
    t.index ["deleted"], name: "index_appointments_on_deleted"
    t.index ["last_updated"], name: "index_appointments_on_last_updated"
    t.index ["patient_reference"], name: "index_appointments_on_patient_reference"
    t.index ["start_time"], name: "index_appointments_on_start_time"
    t.index ["status"], name: "index_appointments_on_status"
  end

  create_table "audit_events", id: :string, force: :cascade do |t|
    t.datetime "occurred_at", null: false
    t.string "client_id"
    t.string "client_name"
    t.string "action", null: false
    t.string "interaction"
    t.string "resource_type"
    t.string "resource_id"
    t.string "request_method", null: false
    t.string "request_path", null: false
    t.integer "response_status", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "agent_who_reference"
    t.index ["client_id"], name: "index_audit_events_on_client_id"
    t.index ["occurred_at"], name: "index_audit_events_on_occurred_at"
    t.index ["resource_type", "resource_id"], name: "index_audit_events_on_resource_type_and_resource_id"
  end

  create_table "authorization_codes", force: :cascade do |t|
    t.string "code_digest", null: false
    t.string "oauth_client_id", null: false
    t.bigint "user_id"
    t.string "patient_id", null: false
    t.string "scopes", null: false
    t.string "redirect_uri", null: false
    t.string "code_challenge", null: false
    t.string "code_challenge_method", default: "S256", null: false
    t.datetime "expires_at", null: false
    t.datetime "used_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "nonce"
    t.string "practitioner_id"
    t.string "encounter_id"
    t.bigint "launch_context_id"
    t.index ["code_digest"], name: "index_authorization_codes_on_code_digest", unique: true
    t.index ["expires_at"], name: "index_authorization_codes_on_expires_at"
    t.index ["launch_context_id"], name: "index_authorization_codes_on_launch_context_id"
    t.index ["oauth_client_id"], name: "index_authorization_codes_on_oauth_client_id"
    t.index ["user_id"], name: "index_authorization_codes_on_user_id"
  end

  create_table "binaries", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "content_type"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["deleted"], name: "index_binaries_on_deleted"
    t.index ["last_updated"], name: "index_binaries_on_last_updated"
  end

  create_table "bulk_export_files", id: :string, force: :cascade do |t|
    t.string "bulk_export_id", null: false
    t.string "resource_type", null: false
    t.integer "sequence", default: 1, null: false
    t.text "content", null: false
    t.integer "resource_count", null: false
    t.integer "byte_size", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["bulk_export_id"], name: "index_bulk_export_files_on_bulk_export_id"
  end

  create_table "bulk_exports", id: :string, force: :cascade do |t|
    t.string "kind", null: false
    t.string "status", default: "in_progress", null: false
    t.jsonb "types"
    t.datetime "since"
    t.string "output_format", null: false
    t.datetime "transaction_time"
    t.string "request_url", null: false
    t.string "oauth_client_id"
    t.text "error_message"
    t.string "group_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_at"], name: "index_bulk_exports_on_created_at"
    t.index ["oauth_client_id"], name: "index_bulk_exports_on_oauth_client_id"
    t.index ["status"], name: "index_bulk_exports_on_status"
  end

  create_table "care_plans", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "status"
    t.string "intent"
    t.string "subject_reference"
    t.string "encounter_reference"
    t.datetime "period_start"
    t.datetime "period_end"
    t.string "instantiates_canonical"
    t.string "instantiates_uri"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["content"], name: "index_care_plans_on_content", using: :gin
    t.index ["deleted"], name: "index_care_plans_on_deleted"
    t.index ["encounter_reference"], name: "index_care_plans_on_encounter_reference"
    t.index ["instantiates_canonical"], name: "index_care_plans_on_instantiates_canonical"
    t.index ["instantiates_uri"], name: "index_care_plans_on_instantiates_uri"
    t.index ["intent"], name: "index_care_plans_on_intent"
    t.index ["last_updated"], name: "index_care_plans_on_last_updated"
    t.index ["period_start"], name: "index_care_plans_on_period_start"
    t.index ["status"], name: "index_care_plans_on_status"
    t.index ["subject_reference"], name: "index_care_plans_on_subject_reference"
  end

  create_table "care_teams", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "status"
    t.string "category_code"
    t.string "name"
    t.string "subject_reference"
    t.string "encounter_reference"
    t.string "managing_organization_reference"
    t.datetime "period_start"
    t.datetime "period_end"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["category_code"], name: "index_care_teams_on_category_code"
    t.index ["content"], name: "index_care_teams_on_content", using: :gin
    t.index ["deleted"], name: "index_care_teams_on_deleted"
    t.index ["encounter_reference"], name: "index_care_teams_on_encounter_reference"
    t.index ["last_updated"], name: "index_care_teams_on_last_updated"
    t.index ["name"], name: "index_care_teams_on_name"
    t.index ["status"], name: "index_care_teams_on_status"
    t.index ["subject_reference"], name: "index_care_teams_on_subject_reference"
  end

  create_table "client_assertion_jtis", force: :cascade do |t|
    t.string "oauth_client_id", null: false
    t.string "jti", null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.index ["expires_at"], name: "index_client_assertion_jtis_on_expires_at"
    t.index ["oauth_client_id", "jti"], name: "index_client_assertion_jtis_on_oauth_client_id_and_jti", unique: true
  end

  create_table "compositions", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "status"
    t.string "type_code"
    t.string "type_text"
    t.string "category_code"
    t.string "subject_reference"
    t.string "encounter_reference"
    t.datetime "composition_date"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["category_code"], name: "index_compositions_on_category_code"
    t.index ["composition_date"], name: "index_compositions_on_composition_date"
    t.index ["content"], name: "index_compositions_on_content", using: :gin
    t.index ["deleted"], name: "index_compositions_on_deleted"
    t.index ["encounter_reference"], name: "index_compositions_on_encounter_reference"
    t.index ["last_updated"], name: "index_compositions_on_last_updated"
    t.index ["status"], name: "index_compositions_on_status"
    t.index ["subject_reference"], name: "index_compositions_on_subject_reference"
    t.index ["type_code"], name: "index_compositions_on_type_code"
  end

  create_table "conditions", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "clinical_status"
    t.string "verification_status"
    t.string "category_code"
    t.string "severity_code"
    t.string "code_value"
    t.string "code_text"
    t.string "subject_reference"
    t.string "encounter_reference"
    t.datetime "onset_time"
    t.datetime "recorded_time"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["category_code"], name: "index_conditions_on_category_code"
    t.index ["clinical_status"], name: "index_conditions_on_clinical_status"
    t.index ["code_value"], name: "index_conditions_on_code_value"
    t.index ["content"], name: "index_conditions_on_content", using: :gin
    t.index ["deleted"], name: "index_conditions_on_deleted"
    t.index ["encounter_reference"], name: "index_conditions_on_encounter_reference"
    t.index ["last_updated"], name: "index_conditions_on_last_updated"
    t.index ["onset_time"], name: "index_conditions_on_onset_time"
    t.index ["recorded_time"], name: "index_conditions_on_recorded_time"
    t.index ["subject_reference"], name: "index_conditions_on_subject_reference"
    t.index ["verification_status"], name: "index_conditions_on_verification_status"
  end

  create_table "coverages", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "status"
    t.string "type_code"
    t.string "type_text"
    t.string "beneficiary_reference"
    t.string "dependent"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["beneficiary_reference"], name: "index_coverages_on_beneficiary_reference"
    t.index ["content"], name: "index_coverages_on_content", using: :gin
    t.index ["deleted"], name: "index_coverages_on_deleted"
    t.index ["dependent"], name: "index_coverages_on_dependent"
    t.index ["last_updated"], name: "index_coverages_on_last_updated"
    t.index ["status"], name: "index_coverages_on_status"
    t.index ["type_code"], name: "index_coverages_on_type_code"
  end

  create_table "devices", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "status"
    t.string "type_code"
    t.string "patient_reference"
    t.string "owner_reference"
    t.string "location_reference"
    t.string "manufacturer"
    t.string "model_number"
    t.string "device_name_text"
    t.string "url"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "udi_di"
    t.string "lot_number"
    t.string "serial_number"
    t.index ["content"], name: "index_devices_on_content", using: :gin
    t.index ["deleted"], name: "index_devices_on_deleted"
    t.index ["device_name_text"], name: "index_devices_on_device_name_text"
    t.index ["last_updated"], name: "index_devices_on_last_updated"
    t.index ["location_reference"], name: "index_devices_on_location_reference"
    t.index ["lot_number"], name: "index_devices_on_lot_number"
    t.index ["manufacturer"], name: "index_devices_on_manufacturer"
    t.index ["model_number"], name: "index_devices_on_model_number"
    t.index ["owner_reference"], name: "index_devices_on_owner_reference"
    t.index ["patient_reference"], name: "index_devices_on_patient_reference"
    t.index ["serial_number"], name: "index_devices_on_serial_number"
    t.index ["status"], name: "index_devices_on_status"
    t.index ["type_code"], name: "index_devices_on_type_code"
    t.index ["udi_di"], name: "index_devices_on_udi_di"
    t.index ["url"], name: "index_devices_on_url"
  end

  create_table "diagnostic_reports", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "status"
    t.string "category_code"
    t.string "code_value"
    t.string "code_text"
    t.string "subject_reference"
    t.string "encounter_reference"
    t.datetime "effective_time"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["category_code"], name: "index_diagnostic_reports_on_category_code"
    t.index ["code_text"], name: "index_diagnostic_reports_on_code_text"
    t.index ["code_value"], name: "index_diagnostic_reports_on_code_value"
    t.index ["content"], name: "index_diagnostic_reports_on_content", using: :gin
    t.index ["deleted"], name: "index_diagnostic_reports_on_deleted"
    t.index ["effective_time"], name: "index_diagnostic_reports_on_effective_time"
    t.index ["encounter_reference"], name: "index_diagnostic_reports_on_encounter_reference"
    t.index ["last_updated"], name: "index_diagnostic_reports_on_last_updated"
    t.index ["status"], name: "index_diagnostic_reports_on_status"
    t.index ["subject_reference"], name: "index_diagnostic_reports_on_subject_reference"
  end

  create_table "document_references", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "status"
    t.string "doc_status"
    t.string "type_code"
    t.string "type_text"
    t.string "subject_reference"
    t.datetime "document_date"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["content"], name: "index_document_references_on_content", using: :gin
    t.index ["deleted"], name: "index_document_references_on_deleted"
    t.index ["document_date"], name: "index_document_references_on_document_date"
    t.index ["last_updated"], name: "index_document_references_on_last_updated"
    t.index ["status"], name: "index_document_references_on_status"
    t.index ["subject_reference"], name: "index_document_references_on_subject_reference"
    t.index ["type_code"], name: "index_document_references_on_type_code"
  end

  create_table "encounters", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "status"
    t.string "class_code"
    t.string "subject_reference"
    t.datetime "period_start"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "service_provider_reference"
    t.datetime "period_end"
    t.boolean "ambulance"
    t.index ["class_code"], name: "index_encounters_on_class_code"
    t.index ["content"], name: "index_encounters_on_content", using: :gin
    t.index ["deleted"], name: "index_encounters_on_deleted"
    t.index ["last_updated"], name: "index_encounters_on_last_updated"
    t.index ["period_end"], name: "index_encounters_on_period_end"
    t.index ["period_start"], name: "index_encounters_on_period_start"
    t.index ["service_provider_reference"], name: "index_encounters_on_service_provider_reference"
    t.index ["status"], name: "index_encounters_on_status"
    t.index ["subject_reference"], name: "index_encounters_on_subject_reference"
  end

  create_table "family_member_histories", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "status"
    t.string "relationship_code"
    t.string "sex_code"
    t.string "code_text"
    t.string "patient_reference"
    t.datetime "recorded_time"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["code_text"], name: "index_family_member_histories_on_code_text"
    t.index ["content"], name: "index_family_member_histories_on_content", using: :gin
    t.index ["deleted"], name: "index_family_member_histories_on_deleted"
    t.index ["last_updated"], name: "index_family_member_histories_on_last_updated"
    t.index ["patient_reference"], name: "index_family_member_histories_on_patient_reference"
    t.index ["recorded_time"], name: "index_family_member_histories_on_recorded_time"
    t.index ["relationship_code"], name: "index_family_member_histories_on_relationship_code"
    t.index ["sex_code"], name: "index_family_member_histories_on_sex_code"
    t.index ["status"], name: "index_family_member_histories_on_status"
  end

  create_table "flags", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "status"
    t.string "category_code"
    t.string "code_value"
    t.string "code_text"
    t.string "subject_reference"
    t.string "encounter_reference"
    t.string "author_reference"
    t.datetime "period_start"
    t.datetime "period_end"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["category_code"], name: "index_flags_on_category_code"
    t.index ["code_value"], name: "index_flags_on_code_value"
    t.index ["content"], name: "index_flags_on_content", using: :gin
    t.index ["deleted"], name: "index_flags_on_deleted"
    t.index ["encounter_reference"], name: "index_flags_on_encounter_reference"
    t.index ["last_updated"], name: "index_flags_on_last_updated"
    t.index ["period_start"], name: "index_flags_on_period_start"
    t.index ["status"], name: "index_flags_on_status"
    t.index ["subject_reference"], name: "index_flags_on_subject_reference"
  end

  create_table "goals", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "lifecycle_status"
    t.string "achievement_status"
    t.string "subject_reference"
    t.date "start_date"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["achievement_status"], name: "index_goals_on_achievement_status"
    t.index ["content"], name: "index_goals_on_content", using: :gin
    t.index ["deleted"], name: "index_goals_on_deleted"
    t.index ["last_updated"], name: "index_goals_on_last_updated"
    t.index ["lifecycle_status"], name: "index_goals_on_lifecycle_status"
    t.index ["start_date"], name: "index_goals_on_start_date"
    t.index ["subject_reference"], name: "index_goals_on_subject_reference"
  end

  create_table "groups", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "group_type"
    t.boolean "actual"
    t.string "code_value"
    t.string "managing_entity_reference"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actual"], name: "index_groups_on_actual"
    t.index ["code_value"], name: "index_groups_on_code_value"
    t.index ["content"], name: "index_groups_on_content", using: :gin
    t.index ["deleted"], name: "index_groups_on_deleted"
    t.index ["group_type"], name: "index_groups_on_group_type"
    t.index ["last_updated"], name: "index_groups_on_last_updated"
    t.index ["managing_entity_reference"], name: "index_groups_on_managing_entity_reference"
  end

  create_table "imaging_studies", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "status"
    t.string "modality_code"
    t.string "subject_reference"
    t.string "encounter_reference"
    t.datetime "started"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["content"], name: "index_imaging_studies_on_content", using: :gin
    t.index ["deleted"], name: "index_imaging_studies_on_deleted"
    t.index ["encounter_reference"], name: "index_imaging_studies_on_encounter_reference"
    t.index ["last_updated"], name: "index_imaging_studies_on_last_updated"
    t.index ["modality_code"], name: "index_imaging_studies_on_modality_code"
    t.index ["started"], name: "index_imaging_studies_on_started"
    t.index ["status"], name: "index_imaging_studies_on_status"
    t.index ["subject_reference"], name: "index_imaging_studies_on_subject_reference"
  end

  create_table "immunizations", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "status"
    t.string "vaccine_code"
    t.string "vaccine_text"
    t.string "patient_reference"
    t.datetime "occurrence_time"
    t.string "lot_number"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.date "next_dose_date"
    t.index ["content"], name: "index_immunizations_on_content", using: :gin
    t.index ["deleted"], name: "index_immunizations_on_deleted"
    t.index ["last_updated"], name: "index_immunizations_on_last_updated"
    t.index ["lot_number"], name: "index_immunizations_on_lot_number"
    t.index ["next_dose_date"], name: "index_immunizations_on_next_dose_date"
    t.index ["occurrence_time"], name: "index_immunizations_on_occurrence_time"
    t.index ["patient_reference"], name: "index_immunizations_on_patient_reference"
    t.index ["status"], name: "index_immunizations_on_status"
    t.index ["vaccine_code"], name: "index_immunizations_on_vaccine_code"
  end

  create_table "launch_contexts", force: :cascade do |t|
    t.string "token_digest", null: false
    t.string "oauth_client_id", null: false
    t.string "patient_id", null: false
    t.string "encounter_id"
    t.string "practitioner_id", null: false
    t.boolean "need_patient_banner", default: false, null: false
    t.string "issued_by"
    t.datetime "expires_at", null: false
    t.datetime "used_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "app_context"
    t.index ["expires_at"], name: "index_launch_contexts_on_expires_at"
    t.index ["oauth_client_id"], name: "index_launch_contexts_on_oauth_client_id"
    t.index ["token_digest"], name: "index_launch_contexts_on_token_digest", unique: true
  end

  create_table "locations", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "status"
    t.string "name"
    t.string "address_text"
    t.string "type_code"
    t.string "organization_reference"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "partof_reference"
    t.index ["address_text"], name: "index_locations_on_address_text"
    t.index ["content"], name: "index_locations_on_content", using: :gin
    t.index ["deleted"], name: "index_locations_on_deleted"
    t.index ["last_updated"], name: "index_locations_on_last_updated"
    t.index ["name"], name: "index_locations_on_name"
    t.index ["organization_reference"], name: "index_locations_on_organization_reference"
    t.index ["partof_reference"], name: "index_locations_on_partof_reference"
    t.index ["status"], name: "index_locations_on_status"
    t.index ["type_code"], name: "index_locations_on_type_code"
  end

  create_table "medication_administrations", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "status"
    t.string "subject_reference"
    t.string "medication_code"
    t.string "medication_text"
    t.string "context_reference"
    t.string "request_reference"
    t.datetime "effective_time"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "lot_number"
    t.index ["content"], name: "index_medication_administrations_on_content", using: :gin
    t.index ["context_reference"], name: "index_medication_administrations_on_context_reference"
    t.index ["deleted"], name: "index_medication_administrations_on_deleted"
    t.index ["effective_time"], name: "index_medication_administrations_on_effective_time"
    t.index ["last_updated"], name: "index_medication_administrations_on_last_updated"
    t.index ["lot_number"], name: "index_medication_administrations_on_lot_number"
    t.index ["medication_code"], name: "index_medication_administrations_on_medication_code"
    t.index ["medication_text"], name: "index_medication_administrations_on_medication_text"
    t.index ["request_reference"], name: "index_medication_administrations_on_request_reference"
    t.index ["status"], name: "index_medication_administrations_on_status"
    t.index ["subject_reference"], name: "index_medication_administrations_on_subject_reference"
  end

  create_table "medication_dispenses", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "status"
    t.string "subject_reference"
    t.string "medication_code"
    t.string "medication_text"
    t.string "context_reference"
    t.datetime "when_handed_over"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["content"], name: "index_medication_dispenses_on_content", using: :gin
    t.index ["context_reference"], name: "index_medication_dispenses_on_context_reference"
    t.index ["deleted"], name: "index_medication_dispenses_on_deleted"
    t.index ["last_updated"], name: "index_medication_dispenses_on_last_updated"
    t.index ["medication_code"], name: "index_medication_dispenses_on_medication_code"
    t.index ["medication_text"], name: "index_medication_dispenses_on_medication_text"
    t.index ["status"], name: "index_medication_dispenses_on_status"
    t.index ["subject_reference"], name: "index_medication_dispenses_on_subject_reference"
    t.index ["when_handed_over"], name: "index_medication_dispenses_on_when_handed_over"
  end

  create_table "medication_requests", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "status"
    t.string "intent"
    t.string "subject_reference"
    t.datetime "authored_on"
    t.string "medication_code"
    t.string "medication_text"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "encounter_reference"
    t.string "requester_reference"
    t.index ["authored_on"], name: "index_medication_requests_on_authored_on"
    t.index ["content"], name: "index_medication_requests_on_content", using: :gin
    t.index ["deleted"], name: "index_medication_requests_on_deleted"
    t.index ["encounter_reference"], name: "index_medication_requests_on_encounter_reference"
    t.index ["intent"], name: "index_medication_requests_on_intent"
    t.index ["last_updated"], name: "index_medication_requests_on_last_updated"
    t.index ["medication_code"], name: "index_medication_requests_on_medication_code"
    t.index ["medication_text"], name: "index_medication_requests_on_medication_text"
    t.index ["requester_reference"], name: "index_medication_requests_on_requester_reference"
    t.index ["status"], name: "index_medication_requests_on_status"
    t.index ["subject_reference"], name: "index_medication_requests_on_subject_reference"
  end

  create_table "medication_statements", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "status"
    t.string "subject_reference"
    t.string "medication_code"
    t.string "medication_text"
    t.string "context_reference"
    t.datetime "effective_time"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["content"], name: "index_medication_statements_on_content", using: :gin
    t.index ["context_reference"], name: "index_medication_statements_on_context_reference"
    t.index ["deleted"], name: "index_medication_statements_on_deleted"
    t.index ["effective_time"], name: "index_medication_statements_on_effective_time"
    t.index ["last_updated"], name: "index_medication_statements_on_last_updated"
    t.index ["medication_code"], name: "index_medication_statements_on_medication_code"
    t.index ["medication_text"], name: "index_medication_statements_on_medication_text"
    t.index ["status"], name: "index_medication_statements_on_status"
    t.index ["subject_reference"], name: "index_medication_statements_on_subject_reference"
  end

  create_table "medications", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "status"
    t.string "medication_code"
    t.string "medication_text"
    t.string "form_code"
    t.string "manufacturer_reference"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["content"], name: "index_medications_on_content", using: :gin
    t.index ["deleted"], name: "index_medications_on_deleted"
    t.index ["form_code"], name: "index_medications_on_form_code"
    t.index ["last_updated"], name: "index_medications_on_last_updated"
    t.index ["manufacturer_reference"], name: "index_medications_on_manufacturer_reference"
    t.index ["medication_code"], name: "index_medications_on_medication_code"
    t.index ["medication_text"], name: "index_medications_on_medication_text"
    t.index ["status"], name: "index_medications_on_status"
  end

  create_table "oauth_clients", id: :string, force: :cascade do |t|
    t.string "name", null: false
    t.string "secret_digest"
    t.string "scopes", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "jwks"
    t.string "redirect_uris"
    t.string "client_type", default: "confidential", null: false
  end

  create_table "observations", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "status"
    t.string "category_code"
    t.string "code_value"
    t.string "code_text"
    t.string "subject_reference"
    t.string "encounter_reference"
    t.datetime "effective_time"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.decimal "value_quantity"
    t.index ["category_code"], name: "index_observations_on_category_code"
    t.index ["code_text"], name: "index_observations_on_code_text"
    t.index ["code_value"], name: "index_observations_on_code_value"
    t.index ["content"], name: "index_observations_on_content", using: :gin
    t.index ["deleted"], name: "index_observations_on_deleted"
    t.index ["effective_time"], name: "index_observations_on_effective_time"
    t.index ["encounter_reference"], name: "index_observations_on_encounter_reference"
    t.index ["last_updated"], name: "index_observations_on_last_updated"
    t.index ["status"], name: "index_observations_on_status"
    t.index ["subject_reference"], name: "index_observations_on_subject_reference"
    t.index ["value_quantity"], name: "index_observations_on_value_quantity"
  end

  create_table "organizations", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.boolean "active"
    t.string "name"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "partof_reference"
    t.string "identifier_value"
    t.index ["active"], name: "index_organizations_on_active"
    t.index ["content"], name: "index_organizations_on_content", using: :gin
    t.index ["deleted"], name: "index_organizations_on_deleted"
    t.index ["identifier_value"], name: "index_organizations_on_identifier_value"
    t.index ["last_updated"], name: "index_organizations_on_last_updated"
    t.index ["name"], name: "index_organizations_on_name"
    t.index ["partof_reference"], name: "index_organizations_on_partof_reference"
  end

  create_table "patients", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.boolean "active"
    t.string "family"
    t.string "given"
    t.string "name_text"
    t.string "gender"
    t.date "birth_date"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "address_text"
    t.string "phone_digits"
    t.index ["birth_date"], name: "index_patients_on_birth_date"
    t.index ["content"], name: "index_patients_on_content", using: :gin
    t.index ["deleted"], name: "index_patients_on_deleted"
    t.index ["family"], name: "index_patients_on_family"
    t.index ["gender"], name: "index_patients_on_gender"
    t.index ["last_updated"], name: "index_patients_on_last_updated"
    t.index ["name_text"], name: "index_patients_on_name_text"
  end

  create_table "practitioner_roles", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.boolean "active"
    t.string "practitioner_reference"
    t.string "organization_reference"
    t.string "role_code"
    t.string "specialty_code"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["active"], name: "index_practitioner_roles_on_active"
    t.index ["content"], name: "index_practitioner_roles_on_content", using: :gin
    t.index ["deleted"], name: "index_practitioner_roles_on_deleted"
    t.index ["last_updated"], name: "index_practitioner_roles_on_last_updated"
    t.index ["organization_reference"], name: "index_practitioner_roles_on_organization_reference"
    t.index ["practitioner_reference"], name: "index_practitioner_roles_on_practitioner_reference"
    t.index ["role_code"], name: "index_practitioner_roles_on_role_code"
    t.index ["specialty_code"], name: "index_practitioner_roles_on_specialty_code"
  end

  create_table "practitioners", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.boolean "active"
    t.string "family"
    t.string "given"
    t.string "name_text"
    t.string "gender"
    t.date "birth_date"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["birth_date"], name: "index_practitioners_on_birth_date"
    t.index ["content"], name: "index_practitioners_on_content", using: :gin
    t.index ["deleted"], name: "index_practitioners_on_deleted"
    t.index ["family"], name: "index_practitioners_on_family"
    t.index ["gender"], name: "index_practitioners_on_gender"
    t.index ["last_updated"], name: "index_practitioners_on_last_updated"
    t.index ["name_text"], name: "index_practitioners_on_name_text"
  end

  create_table "procedures", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "status"
    t.string "category_code"
    t.string "code_value"
    t.string "code_text"
    t.string "subject_reference"
    t.string "encounter_reference"
    t.datetime "performed_time"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "performed_end"
    t.index ["category_code"], name: "index_procedures_on_category_code"
    t.index ["code_value"], name: "index_procedures_on_code_value"
    t.index ["content"], name: "index_procedures_on_content", using: :gin
    t.index ["deleted"], name: "index_procedures_on_deleted"
    t.index ["encounter_reference"], name: "index_procedures_on_encounter_reference"
    t.index ["last_updated"], name: "index_procedures_on_last_updated"
    t.index ["performed_end"], name: "index_procedures_on_performed_end"
    t.index ["performed_time"], name: "index_procedures_on_performed_time"
    t.index ["status"], name: "index_procedures_on_status"
    t.index ["subject_reference"], name: "index_procedures_on_subject_reference"
  end

  create_table "provenances", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.datetime "recorded"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["content"], name: "index_provenances_on_content", using: :gin
    t.index ["deleted"], name: "index_provenances_on_deleted"
    t.index ["last_updated"], name: "index_provenances_on_last_updated"
    t.index ["recorded"], name: "index_provenances_on_recorded"
  end

  create_table "questionnaire_responses", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "questionnaire_canonical"
    t.string "status"
    t.string "subject_reference"
    t.string "encounter_reference"
    t.string "author_reference"
    t.string "source_reference"
    t.datetime "authored"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "author_name_key"
    t.index ["author_name_key"], name: "index_questionnaire_responses_on_author_name_key"
    t.index ["author_reference"], name: "index_questionnaire_responses_on_author_reference"
    t.index ["authored"], name: "index_questionnaire_responses_on_authored"
    t.index ["content"], name: "index_questionnaire_responses_on_content", using: :gin
    t.index ["deleted"], name: "index_questionnaire_responses_on_deleted"
    t.index ["encounter_reference"], name: "index_questionnaire_responses_on_encounter_reference"
    t.index ["last_updated"], name: "index_questionnaire_responses_on_last_updated"
    t.index ["questionnaire_canonical"], name: "index_questionnaire_responses_on_canonical_prefix", opclass: :text_pattern_ops
    t.index ["questionnaire_canonical"], name: "index_questionnaire_responses_on_questionnaire_canonical"
    t.index ["source_reference"], name: "index_questionnaire_responses_on_source_reference"
    t.index ["status"], name: "index_questionnaire_responses_on_status"
    t.index ["subject_reference"], name: "index_questionnaire_responses_on_subject_reference"
  end

  create_table "questionnaires", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "url"
    t.string "version"
    t.string "name"
    t.string "title"
    t.string "status"
    t.string "subject_type"
    t.string "publisher"
    t.string "code_value"
    t.datetime "questionnaire_date"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "url, COALESCE(version, ''::character varying)", name: "index_questionnaires_on_canonical_unique", unique: true, where: "((deleted = false) AND (url IS NOT NULL))"
    t.index ["code_value"], name: "index_questionnaires_on_code_value"
    t.index ["content"], name: "index_questionnaires_on_content", using: :gin
    t.index ["deleted"], name: "index_questionnaires_on_deleted"
    t.index ["last_updated"], name: "index_questionnaires_on_last_updated"
    t.index ["name"], name: "index_questionnaires_on_name"
    t.index ["publisher"], name: "index_questionnaires_on_publisher"
    t.index ["questionnaire_date"], name: "index_questionnaires_on_questionnaire_date"
    t.index ["status"], name: "index_questionnaires_on_status"
    t.index ["subject_type"], name: "index_questionnaires_on_subject_type"
    t.index ["title"], name: "index_questionnaires_on_title"
    t.index ["url"], name: "index_questionnaires_on_url"
    t.index ["version"], name: "index_questionnaires_on_version"
  end

  create_table "refresh_tokens", force: :cascade do |t|
    t.string "token_digest", null: false
    t.string "oauth_client_id", null: false
    t.bigint "user_id"
    t.string "patient_id", null: false
    t.string "scopes", null: false
    t.bigint "authorization_code_id", null: false
    t.datetime "expires_at", null: false
    t.datetime "used_at"
    t.datetime "revoked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "practitioner_id"
    t.string "encounter_id"
    t.index ["authorization_code_id"], name: "index_refresh_tokens_on_authorization_code_id"
    t.index ["expires_at"], name: "index_refresh_tokens_on_expires_at"
    t.index ["oauth_client_id"], name: "index_refresh_tokens_on_oauth_client_id"
    t.index ["token_digest"], name: "index_refresh_tokens_on_token_digest", unique: true
    t.index ["user_id"], name: "index_refresh_tokens_on_user_id"
  end

  create_table "related_people", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.boolean "active"
    t.string "patient_reference"
    t.string "relationship_code"
    t.string "name_text"
    t.string "gender"
    t.date "birth_date"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["active"], name: "index_related_people_on_active"
    t.index ["birth_date"], name: "index_related_people_on_birth_date"
    t.index ["content"], name: "index_related_people_on_content", using: :gin
    t.index ["deleted"], name: "index_related_people_on_deleted"
    t.index ["gender"], name: "index_related_people_on_gender"
    t.index ["last_updated"], name: "index_related_people_on_last_updated"
    t.index ["name_text"], name: "index_related_people_on_name_text"
    t.index ["patient_reference"], name: "index_related_people_on_patient_reference"
    t.index ["relationship_code"], name: "index_related_people_on_relationship_code"
  end

  create_table "resource_identifiers", force: :cascade do |t|
    t.string "resource_type", null: false
    t.string "resource_id", null: false
    t.string "system"
    t.string "value", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["resource_type", "resource_id"], name: "index_resource_identifiers_on_resource_type_and_resource_id"
    t.index ["system", "value"], name: "index_resource_identifiers_on_system_and_value"
    t.index ["value"], name: "index_resource_identifiers_on_value"
  end

  create_table "resource_tokens", force: :cascade do |t|
    t.string "resource_type", null: false
    t.string "resource_id", null: false
    t.string "param_name", null: false
    t.string "system"
    t.string "code", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["resource_type", "param_name", "code"], name: "index_resource_tokens_on_code_prefix", opclass: { code: :text_pattern_ops }
    t.index ["resource_type", "param_name", "code"], name: "index_resource_tokens_on_resource_type_and_param_name_and_code"
    t.index ["resource_type", "param_name", "system", "code"], name: "idx_on_resource_type_param_name_system_code_a947949d85"
    t.index ["resource_type", "resource_id"], name: "index_resource_tokens_on_resource_type_and_resource_id"
  end

  create_table "resource_versions", force: :cascade do |t|
    t.string "resource_type", null: false
    t.string "resource_id", null: false
    t.integer "version_id", null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["last_updated"], name: "index_resource_versions_on_last_updated"
    t.index ["resource_type", "last_updated"], name: "index_resource_versions_on_resource_type_and_last_updated"
    t.index ["resource_type", "resource_id", "version_id"], name: "index_resource_versions_on_type_id_version", unique: true
  end

  create_table "schedules", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.boolean "active"
    t.datetime "planning_horizon_start"
    t.datetime "planning_horizon_end"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["active"], name: "index_schedules_on_active"
    t.index ["content"], name: "index_schedules_on_content", using: :gin
    t.index ["deleted"], name: "index_schedules_on_deleted"
    t.index ["last_updated"], name: "index_schedules_on_last_updated"
    t.index ["planning_horizon_end"], name: "index_schedules_on_planning_horizon_end"
    t.index ["planning_horizon_start"], name: "index_schedules_on_planning_horizon_start"
  end

  create_table "service_requests", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "status"
    t.string "intent"
    t.string "subject_reference"
    t.datetime "authored_on"
    t.string "code"
    t.string "code_text"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "encounter_reference"
    t.string "requester_reference"
    t.datetime "occurrence_date_time"
    t.datetime "order_end"
    t.index ["authored_on"], name: "index_service_requests_on_authored_on"
    t.index ["code"], name: "index_service_requests_on_code"
    t.index ["code_text"], name: "index_service_requests_on_code_text"
    t.index ["content"], name: "index_service_requests_on_content", using: :gin
    t.index ["deleted"], name: "index_service_requests_on_deleted"
    t.index ["encounter_reference"], name: "index_service_requests_on_encounter_reference"
    t.index ["intent"], name: "index_service_requests_on_intent"
    t.index ["last_updated"], name: "index_service_requests_on_last_updated"
    t.index ["occurrence_date_time"], name: "index_service_requests_on_occurrence_date_time"
    t.index ["order_end"], name: "index_service_requests_on_order_end"
    t.index ["requester_reference"], name: "index_service_requests_on_requester_reference"
    t.index ["status"], name: "index_service_requests_on_status"
    t.index ["subject_reference"], name: "index_service_requests_on_subject_reference"
  end

  create_table "slots", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "status"
    t.string "appointment_type"
    t.string "schedule_reference"
    t.datetime "start_time"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "end_time"
    t.index ["appointment_type"], name: "index_slots_on_appointment_type"
    t.index ["content"], name: "index_slots_on_content", using: :gin
    t.index ["deleted"], name: "index_slots_on_deleted"
    t.index ["end_time"], name: "index_slots_on_end_time"
    t.index ["last_updated"], name: "index_slots_on_last_updated"
    t.index ["schedule_reference"], name: "index_slots_on_schedule_reference"
    t.index ["start_time"], name: "index_slots_on_start_time"
    t.index ["status"], name: "index_slots_on_status"
  end

  create_table "specimens", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "status"
    t.string "type_code"
    t.string "subject_reference"
    t.string "accession_value"
    t.datetime "collected_time"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["accession_value"], name: "index_specimens_on_accession_value"
    t.index ["collected_time"], name: "index_specimens_on_collected_time"
    t.index ["content"], name: "index_specimens_on_content", using: :gin
    t.index ["deleted"], name: "index_specimens_on_deleted"
    t.index ["last_updated"], name: "index_specimens_on_last_updated"
    t.index ["status"], name: "index_specimens_on_status"
    t.index ["subject_reference"], name: "index_specimens_on_subject_reference"
    t.index ["type_code"], name: "index_specimens_on_type_code"
  end

  create_table "tasks", id: :string, force: :cascade do |t|
    t.integer "version_id", default: 1, null: false
    t.jsonb "content", null: false
    t.boolean "deleted", default: false, null: false
    t.datetime "last_updated", null: false
    t.string "status"
    t.string "intent"
    t.string "priority"
    t.string "business_status"
    t.string "group_identifier"
    t.string "performer_type"
    t.string "code"
    t.string "code_text"
    t.string "for_reference"
    t.string "encounter_reference"
    t.string "requester_reference"
    t.string "owner_reference"
    t.string "focus_reference"
    t.datetime "authored_on"
    t.datetime "last_modified"
    t.datetime "execution_period_start"
    t.datetime "execution_period_end"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "restriction_period_end"
    t.index ["authored_on"], name: "index_tasks_on_authored_on"
    t.index ["business_status"], name: "index_tasks_on_business_status"
    t.index ["code"], name: "index_tasks_on_code"
    t.index ["code_text"], name: "index_tasks_on_code_text"
    t.index ["content"], name: "index_tasks_on_content", using: :gin
    t.index ["deleted"], name: "index_tasks_on_deleted"
    t.index ["encounter_reference"], name: "index_tasks_on_encounter_reference"
    t.index ["execution_period_end"], name: "index_tasks_on_execution_period_end"
    t.index ["execution_period_start"], name: "index_tasks_on_execution_period_start"
    t.index ["focus_reference"], name: "index_tasks_on_focus_reference"
    t.index ["for_reference"], name: "index_tasks_on_for_reference"
    t.index ["group_identifier"], name: "index_tasks_on_group_identifier"
    t.index ["intent"], name: "index_tasks_on_intent"
    t.index ["last_modified"], name: "index_tasks_on_last_modified"
    t.index ["last_updated"], name: "index_tasks_on_last_updated"
    t.index ["owner_reference"], name: "index_tasks_on_owner_reference"
    t.index ["performer_type"], name: "index_tasks_on_performer_type"
    t.index ["priority"], name: "index_tasks_on_priority"
    t.index ["requester_reference"], name: "index_tasks_on_requester_reference"
    t.index ["restriction_period_end"], name: "index_tasks_on_restriction_period_end"
    t.index ["status"], name: "index_tasks_on_status"
  end

  create_table "users", force: :cascade do |t|
    t.string "email", null: false
    t.string "password_digest", null: false
    t.string "name"
    t.string "patient_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["email"], name: "index_users_on_email", unique: true
    t.index ["patient_id"], name: "index_users_on_patient_id", unique: true
  end

  add_foreign_key "access_tokens", "authorization_codes"
  add_foreign_key "access_tokens", "oauth_clients"
  add_foreign_key "access_tokens", "users"
  add_foreign_key "authorization_codes", "launch_contexts", on_delete: :nullify
  add_foreign_key "authorization_codes", "oauth_clients"
  add_foreign_key "authorization_codes", "users"
  add_foreign_key "bulk_export_files", "bulk_exports", on_delete: :cascade
  add_foreign_key "bulk_exports", "oauth_clients"
  add_foreign_key "client_assertion_jtis", "oauth_clients"
  add_foreign_key "launch_contexts", "oauth_clients"
  add_foreign_key "refresh_tokens", "authorization_codes"
  add_foreign_key "refresh_tokens", "oauth_clients"
  add_foreign_key "users", "patients"
end
