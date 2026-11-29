RSpec.configure do |config|
  config.before do
    now = Time.current
    defaults = [
      [ "camion_piso", "Camión-piso", "truck_to_yard", nil ],
      [ "piso_camion", "Piso-camión", "yard_to_truck", nil ],
      [ "camion_camion", "Camión-camión", "truck_to_truck", nil ],
      [ "reacomodo", "Reacomodo", "rehandle", nil ],
      [ "almacenaje", "Almacenaje", "storage", 7 ]
    ]
    ServiceCatalogItem.insert_all(
      defaults.map do |code, name, kind, grace|
        { code: code, name: name, kind: kind, amount: 100, currency: "MXN", active: true,
          sat_product_code: "81141601", sat_unit_code: "E48", tax_object: "02",
          grace_days: grace, created_at: now, updated_at: now }
      end,
      unique_by: :index_service_catalog_items_on_kind
    )
  end
end
