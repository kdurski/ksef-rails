class CreateKsefInvoices < ActiveRecord::Migration[8.1]
  def change
    create_table :ksef_invoices do |t|
      t.string :profile_id
      t.string :profile_name
      t.string :nip, null: false
      t.string :host, null: false
      t.string :ksef_number, null: false
      t.string :invoice_number
      t.date :issue_date
      t.string :invoice_type
      t.string :seller_name
      t.string :seller_nip
      t.string :buyer_name
      t.string :buyer_nip
      t.string :currency
      t.string :net_amount
      t.string :gross_amount
      t.string :vat_amount
      t.json :raw_metadata
      t.text :xml
      t.datetime :metadata_fetched_at
      t.datetime :xml_fetched_at
      t.datetime :next_xml_fetch_at
      t.integer :xml_fetch_attempts, null: false, default: 0
      t.text :last_sync_error

      t.timestamps
    end

    add_index :ksef_invoices, [ :host, :nip, :ksef_number ], unique: true
    add_index :ksef_invoices, [ :profile_id, :ksef_number ]
    add_index :ksef_invoices, [ :xml_fetched_at, :next_xml_fetch_at ]
  end
end
