class RestrictGeneralCargoReceiptUnitTypes < ActiveRecord::Migration[8.0]
  def up
    execute "UPDATE general_cargo_receipt_passes SET unit_type = 'caja_seca' WHERE unit_type IN ('sencillo', 'full')"
    remove_check_constraint :general_cargo_receipt_passes, name: "general_cargo_receipt_passes_unit_type_valid"
    add_check_constraint :general_cargo_receipt_passes,
      "unit_type IN ('caja_seca', 'rabon', 'torton', 'camioneta_35_ton', 'camioneta_1_ton', 'plana')",
      name: "general_cargo_receipt_passes_unit_type_valid"
  end

  def down
    remove_check_constraint :general_cargo_receipt_passes, name: "general_cargo_receipt_passes_unit_type_valid"
    add_check_constraint :general_cargo_receipt_passes,
      "unit_type IN ('sencillo', 'full', 'caja_seca', 'rabon', 'torton', 'camioneta_35_ton', 'camioneta_1_ton', 'plana')",
      name: "general_cargo_receipt_passes_unit_type_valid"
  end
end
