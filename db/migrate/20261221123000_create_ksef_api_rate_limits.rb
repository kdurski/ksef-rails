class CreateKsefApiRateLimits < ActiveRecord::Migration[8.1]
  def up
    create_table :ksef_api_rate_limits do |t|
      t.string :host, null: false
      t.string :nip, null: false
      t.string :request_type, null: false
      t.json :caps
      t.datetime :fetched_at
      t.datetime :retry_at
      t.index [ :host, :nip, :request_type ], unique: true
    end

    # Count recent requests made before the upgrade without retaining document IDs in the quota log.
    execute <<~SQL
      UPDATE ksef_api_quota_events SET request_type = CASE
        WHEN request_type LIKE 'GET /invoices/ksef/%' THEN 'invoiceDownload'
        WHEN request_type LIKE 'POST /invoices/query/metadata%' THEN 'invoiceMetadata'
        WHEN request_type LIKE '% /auth/%' OR request_type LIKE 'GET /security/%' THEN 'anonymous'
        ELSE 'other' END
    SQL
  end

  def down
    drop_table :ksef_api_rate_limits
  end
end
