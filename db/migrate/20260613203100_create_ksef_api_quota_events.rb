class CreateKsefApiQuotaEvents < ActiveRecord::Migration[8.1]
  def change
    create_table :ksef_api_quota_events do |t|
      t.string :host, null: false
      t.string :nip, null: false
      t.string :request_type, null: false
      t.datetime :occurred_at, null: false

      t.timestamps
    end

    add_index :ksef_api_quota_events, [ :host, :nip, :occurred_at ]
    add_index :ksef_api_quota_events, :occurred_at
  end
end
