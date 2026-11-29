class YardServiceChargeGenerator
  class Error < StandardError
    def initialize(key)
      super(I18n.t("yard_service_charges.errors.#{key}"))
    end
  end

  MOVEMENT_KINDS = {
    "ingreso" => "truck_to_yard",
    "salida" => "yard_to_truck",
    "traspaleo" => "truck_to_truck",
    "reacomodo" => "rehandle"
  }.freeze

  def self.call(movement:, work_order:)
    new(movement, work_order).call
  end

  def self.configuration_issue(work_order:)
    container = work_order.container
    return if container.with_master_bl?

    target = work_order.movement_plan || work_order.rehandling_request if work_order.reacomodo?
    return if target && target.container_id != container.id
    return I18n.t("yard_service_charges.errors.missing_client") unless container.client_id

    kinds = [ MOVEMENT_KINDS.fetch(work_order.movement_type) ]
    kinds << "storage" if work_order.salida?
    return I18n.t("yard_service_charges.errors.missing_configuration") unless ServiceCatalogItem.active.where(kind: kinds).count == kinds.size

    return unless work_order.salida?
    start_movement = container.movements.where(movement_type: "ingreso").order(:created_at, :id).first
    started_on = start_movement&.created_at&.in_time_zone&.to_date || container.yard_storage_start_override&.started_on
    return I18n.t("yard_service_charges.errors.missing_storage_start") unless started_on
    return I18n.t("yard_service_charges.errors.invalid_storage_start") if started_on > Time.zone.today

    service = ServiceCatalogItem.active.find_by(kind: "storage")
    return I18n.t("yard_service_charges.errors.missing_configuration") unless service

    rate = ClientServiceRate.find_by(client_id: container.client_id, service_catalog_item: service)
    grace_days = rate&.grace_days || service.grace_days
    unit_amount = rate&.amount || service.amount
    return I18n.t("yard_service_charges.errors.missing_configuration") if grace_days.nil? || unit_amount.nil?

    days = [ (Time.zone.today - started_on).to_i + 1 - grace_days, 0 ].max
    I18n.t("yard_service_charges.errors.amount_exceeded") if unit_amount * days > ServiceCatalogItem::MAX_AMOUNT
  end

  def initialize(movement, work_order)
    @movement = movement
    @work_order = work_order
    @container = movement.container
  end

  def call
    return if @container.with_master_bl? || blocking_rehandle?

    client = Client.lock.find_by(id: @container.client_id)
    raise Error, :missing_client unless client

    kind = MOVEMENT_KINDS.fetch(@movement.movement_type)
    create_charge(client, kind)
    create_storage_charge(client) if @movement.movement_type == "salida"
  end

  private

  def blocking_rehandle?
    return false unless @work_order.reacomodo?

    target = @work_order.movement_plan || @work_order.rehandling_request
    target && target.container_id != @container.id
  end

  def configured_service(client, kind)
    service = ServiceCatalogItem.lock.find_by(kind: kind, active: true)
    raise Error, :missing_configuration unless service

    rate = ClientServiceRate.find_by(client: client, service_catalog_item: service)
    [ service, rate ]
  end

  def create_charge(client, kind, quantity: 1, storage: {})
    service, rate = configured_service(client, kind)
    unit_amount = rate&.amount || service.amount
    raise Error, :missing_configuration if unit_amount.nil?
    amount = unit_amount * quantity
    raise Error, :amount_exceeded if amount > ServiceCatalogItem::MAX_AMOUNT

    YardServiceCharge.create!(
      container_movement: @movement, container: @container, client: client, service_catalog_item: service,
      service_code: service.code, service_name: service.name, kind: kind, currency: service.currency,
      sat_product_code: service.sat_product_code, sat_unit_code: service.sat_unit_code, tax_object: service.tax_object,
      unit_amount: unit_amount, quantity: quantity, amount: amount, **storage
    )
  end

  def create_storage_charge(client)
    service, rate = configured_service(client, "storage")
    start_movement = @container.movements.where(movement_type: "ingreso").order(:created_at, :id).first
    override = @container.yard_storage_start_override unless start_movement
    started_on = start_movement&.created_at&.in_time_zone&.to_date || override&.started_on
    raise Error, :missing_storage_start unless started_on

    ended_on = @movement.created_at.in_time_zone.to_date
    raise Error, :invalid_storage_start if started_on > ended_on

    total_days = (ended_on - started_on).to_i + 1
    grace_days = rate&.grace_days || service.grace_days
    raise Error, :missing_configuration if grace_days.nil?

    billable_days = [ total_days - grace_days, 0 ].max
    unit_amount = rate&.amount || service.amount
    raise Error, :missing_configuration if unit_amount.nil?
    return if billable_days.zero? || unit_amount.zero?

    create_charge(client, "storage", quantity: billable_days, storage: {
      yard_storage_start_override: override, storage_entry_movement: start_movement,
      storage_start_on: started_on, storage_end_on: ended_on,
      storage_total_days: total_days, storage_grace_days: grace_days
    })
  end
end
