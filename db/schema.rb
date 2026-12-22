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

ActiveRecord::Schema[8.1].define(version: 2026_12_22_110000) do
  create_table "ksef_api_logs", force: :cascade do |t|
    t.datetime "timestamp"
    t.string "http_method"
    t.string "path"
    t.integer "status"
    t.float "duration"
    t.json "request_headers"
    t.text "request_body"
    t.json "response_headers"
    t.text "response_body"
    t.text "error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "ksef_api_quota_events", force: :cascade do |t|
    t.string "host", null: false
    t.string "nip", null: false
    t.string "request_type", null: false
    t.datetime "occurred_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["host", "nip", "occurred_at"], name: "index_ksef_api_quota_events_on_host_and_nip_and_occurred_at"
    t.index ["occurred_at"], name: "index_ksef_api_quota_events_on_occurred_at"
  end

  create_table "ksef_api_rate_limits", force: :cascade do |t|
    t.string "host", null: false
    t.string "nip", null: false
    t.string "request_type", null: false
    t.json "caps"
    t.datetime "fetched_at"
    t.datetime "retry_at"
    t.index ["host", "nip", "request_type"], name: "index_ksef_api_rate_limits_on_host_and_nip_and_request_type", unique: true
  end

  create_table "ksef_invoice_sync_ranges", force: :cascade do |t|
    t.string "profile_id", null: false
    t.string "host", null: false
    t.string "nip", null: false
    t.date "from_date", null: false
    t.date "to_date", null: false
    t.datetime "completed_at"
    t.integer "page_offset", default: 0, null: false
    t.string "cursor"
    t.datetime "retry_at"
    t.datetime "failed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["profile_id", "host", "nip", "to_date"], name: "index_sync_ranges_by_profile"
    t.index ["profile_id", "host", "nip"], name: "index_one_pending_sync_range_per_profile", unique: true, where: "completed_at IS NULL"
  end

  create_table "ksef_invoices", force: :cascade do |t|
    t.string "profile_id"
    t.string "profile_name"
    t.string "nip", null: false
    t.string "host", null: false
    t.string "ksef_number", null: false
    t.string "invoice_number"
    t.date "issue_date"
    t.string "invoice_type"
    t.string "seller_name"
    t.string "seller_nip"
    t.string "buyer_name"
    t.string "buyer_nip"
    t.string "currency"
    t.string "net_amount"
    t.string "gross_amount"
    t.string "vat_amount"
    t.json "raw_metadata"
    t.text "xml"
    t.datetime "metadata_fetched_at"
    t.datetime "xml_fetched_at"
    t.datetime "next_xml_fetch_at"
    t.integer "xml_fetch_attempts", default: 0, null: false
    t.text "last_sync_error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "permanent_storage_at"
    t.index ["profile_id", "host", "nip", "ksef_number"], name: "index_ksef_invoices_for_profile", unique: true
    t.index ["profile_id", "host", "nip", "permanent_storage_at"], name: "index_ksef_invoices_for_date_filter"
    t.index ["profile_id", "ksef_number"], name: "index_ksef_invoices_on_profile_id_and_ksef_number"
    t.index ["xml_fetched_at", "next_xml_fetch_at"], name: "index_ksef_invoices_on_xml_fetched_at_and_next_xml_fetch_at"
  end

  create_table "ksef_login_requests", force: :cascade do |t|
    t.integer "status", default: 0, null: false
    t.string "profile_id"
    t.string "profile_name"
    t.string "nip", null: false
    t.string "seed_token"
    t.string "host", null: false
    t.string "access_token"
    t.string "refresh_token"
    t.string "access_token_valid_until"
    t.string "refresh_token_valid_until"
    t.text "error_message"
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["profile_id"], name: "index_ksef_login_requests_on_profile_id"
    t.index ["status"], name: "index_ksef_login_requests_on_status"
  end
end
