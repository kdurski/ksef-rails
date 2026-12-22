class AddPermanentStorageAtToKsefInvoices < ActiveRecord::Migration[8.1]
  class Invoice < ActiveRecord::Base
    self.table_name = "ksef_invoices"
  end

  def up
    add_column :ksef_invoices, :permanent_storage_at, :datetime
    add_index :ksef_invoices, [ :profile_id, :host, :nip, :permanent_storage_at ], name: "index_ksef_invoices_for_date_filter"
    add_index :ksef_invoices, [ :profile_id, :host, :nip, :ksef_number ], unique: true, name: "index_ksef_invoices_for_profile"
    remove_index :ksef_invoices, [ :host, :nip, :ksef_number ]

    Invoice.reset_column_information
    Invoice.select(:id, :raw_metadata).find_each do |invoice|
      timestamp = invoice.raw_metadata&.dig("permanentStorageDate")
      invoice.update_columns(permanent_storage_at: timestamp) if timestamp.present?
    end
  end

  def down
    add_index :ksef_invoices, [ :host, :nip, :ksef_number ], unique: true
    remove_index :ksef_invoices, name: "index_ksef_invoices_for_profile"
    remove_index :ksef_invoices, name: "index_ksef_invoices_for_date_filter"
    remove_column :ksef_invoices, :permanent_storage_at
  end
end
