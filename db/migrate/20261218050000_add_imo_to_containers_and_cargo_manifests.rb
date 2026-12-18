class AddImoToContainersAndCargoManifests < ActiveRecord::Migration[8.1]
  def change
    add_column :containers, :imo, :boolean, null: false, default: false
    add_column :cargo_manifests, :general_imo, :boolean, null: false, default: false
  end
end
