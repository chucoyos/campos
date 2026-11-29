class CreateClientFiscalProfiles < ActiveRecord::Migration[8.1]
  def change
    create_table :client_fiscal_profiles do |t|
      t.references :client, null: false, foreign_key: true, index: { unique: true }
      t.string :rfc, null: false
      t.string :legal_name, null: false
      t.string :tax_regime_code, null: false
      t.string :cfdi_use_code, null: false
      t.string :payment_form_code, null: false
      t.string :payment_method_code, null: false
      t.string :country_code, null: false
      t.string :state, null: false
      t.string :postal_code, null: false
      t.string :email, null: false
      t.string :street
      t.string :neighborhood
      t.string :exterior_number
      t.string :interior_number
      t.string :municipality
      t.timestamps
    end
  end
end
