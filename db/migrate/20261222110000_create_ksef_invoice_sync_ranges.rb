class CreateKsefInvoiceSyncRanges < ActiveRecord::Migration[8.1]
  def change
    create_table :ksef_invoice_sync_ranges do |t|
      t.string :profile_id, null: false
      t.string :host, null: false
      t.string :nip, null: false
      t.date :from_date, null: false
      t.date :to_date, null: false
      t.datetime :completed_at
      t.integer :page_offset, null: false, default: 0
      t.string :cursor
      t.datetime :retry_at
      t.datetime :failed_at
      t.timestamps

      t.index [ :profile_id, :host, :nip, :to_date ], name: "index_sync_ranges_by_profile"
      t.index [ :profile_id, :host, :nip ], unique: true, where: "completed_at IS NULL",
        name: "index_one_pending_sync_range_per_profile"
    end
  end
end
