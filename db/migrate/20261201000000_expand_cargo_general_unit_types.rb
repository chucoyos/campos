class ExpandCargoGeneralUnitTypes < ActiveRecord::Migration[8.0]
  def up
    remove_check_constraint :cargo_dispatch_passes, name: "cargo_dispatch_passes_unit_type_valid"
    add_check_constraint :cargo_dispatch_passes,
      "unit_type IN ('sencillo', 'full', 'caja_seca', 'rabon', 'torton', 'camioneta_35_ton', 'camioneta_1_ton', 'plana')",
      name: "cargo_dispatch_passes_unit_type_valid"

    execute "UPDATE general_cargo_receipt_passes SET unit_type = 'caja_seca' WHERE unit_type IN ('sencillo', 'full')"
    remove_check_constraint :general_cargo_receipt_passes, name: "general_cargo_receipt_passes_unit_type_valid"
    add_check_constraint :general_cargo_receipt_passes,
      "unit_type IN ('caja_seca', 'rabon', 'torton', 'camioneta_35_ton', 'camioneta_1_ton', 'plana')",
      name: "general_cargo_receipt_passes_unit_type_valid"
  end

  def down
    execute "UPDATE cargo_dispatch_passes SET unit_type = 'full' WHERE unit_type IN ('caja_seca', 'rabon', 'torton', 'camioneta_35_ton', 'camioneta_1_ton', 'plana')"
    remove_check_constraint :cargo_dispatch_passes, name: "cargo_dispatch_passes_unit_type_valid"
    add_check_constraint :cargo_dispatch_passes, "unit_type IN ('sencillo', 'full')",
      name: "cargo_dispatch_passes_unit_type_valid"

    execute "UPDATE general_cargo_receipt_passes SET unit_type = 'full' WHERE unit_type IN ('caja_seca', 'rabon', 'torton', 'camioneta_35_ton', 'camioneta_1_ton', 'plana')"
    remove_check_constraint :general_cargo_receipt_passes, name: "general_cargo_receipt_passes_unit_type_valid"
    add_check_constraint :general_cargo_receipt_passes, "unit_type IN ('sencillo', 'full')",
      name: "general_cargo_receipt_passes_unit_type_valid"
  end
end
