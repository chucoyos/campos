class AddPatonaUnitTypeToMovementPassVehicles < ActiveRecord::Migration[8.0]
  def up
    remove_check_constraint :movement_pass_vehicles, name: "movement_pass_vehicles_unit_type_check"
    add_check_constraint :movement_pass_vehicles,
                         "unit_type IN ('sencillo', 'full', 'patona_plana_2_ejes')",
                         name: "movement_pass_vehicles_unit_type_check"
  end

  def down
    remove_check_constraint :movement_pass_vehicles, name: "movement_pass_vehicles_unit_type_check"
    add_check_constraint :movement_pass_vehicles,
                         "unit_type IN ('sencillo', 'full')",
                         name: "movement_pass_vehicles_unit_type_check"
  end
end
