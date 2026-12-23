# frozen_string_literal: true

# Stop the app and its workers before importing a consistent SQLite backup.
# asdf exec bundle exec rails runner script/import_sqlite.rb /path/to/backup.sqlite3
abort "Run the import in development." unless Rails.env.development?
abort "Provide one SQLite snapshot." unless ARGV.one? && File.file?(ARGV.first)

require "sqlite3"

# A bulk insert can contain complete invoices. Never log SQL or error details.
ActiveRecord::Base.logger = nil

def import_table(source, model)
  table = model.table_name
  expected = source.get_first_value("SELECT COUNT(*) FROM #{table}")
  source.query("SELECT * FROM #{table} ORDER BY id") do |result|
    abort "Schema mismatch for #{table}." unless result.columns.sort == model.column_names.sort

    result.each_slice(50) do |rows|
      rows.each do |row|
        row.each do |column, raw|
          next if raw.nil?

          type = model.type_for_attribute(column)
          row[column] = type.type == :json ? JSON.parse(raw) : type.deserialize(raw)
          abort "Invalid value for #{table}.#{column}." if row[column].nil?
        end
      end

      model.insert_all!(rows, returning: false, record_timestamps: false)
      saved = model.where(id: rows.pluck("id")).order(:id).map(&:attributes)
      abort "Content mismatch for #{table}." unless saved == rows
    end
  end
  abort "Count mismatch for #{table}." unless model.count == expected
  expected
end

begin
  models = [ KsefInvoice, KsefInvoiceSyncRange, KsefApiQuotaEvent, KsefApiRateLimit ]
  counts = {}
  SQLite3::Database.open(ARGV.first, readonly: true, results_as_hash: true) do |source|
    source.transaction do
      abort "Invalid SQLite snapshot." unless source.get_first_value("PRAGMA quick_check") == "ok"

      ApplicationRecord.with_connection do |target|
        abort "Expected the ksef_dev PostgreSQL database." unless target.adapter_name == "PostgreSQL" && target.current_database == "ksef_dev"

        target.transaction do
          tables = models.map(&:quoted_table_name).join(", ")
          target.execute("LOCK TABLE #{tables} IN SHARE ROW EXCLUSIVE MODE NOWAIT")
          abort "Target tables must be empty." if models.any?(&:exists?)

          models.each { |model| counts[model.table_name] = import_table(source, model) }
          models.each { |model| target.reset_pk_sequence!(model.table_name) }
        end
      end
    end
  end
  counts.each { |table, count| puts "#{table} verified: #{count}" }
rescue StandardError => error
  abort "Import failed (#{error.class}). Inspect the snapshot and target schema."
end
