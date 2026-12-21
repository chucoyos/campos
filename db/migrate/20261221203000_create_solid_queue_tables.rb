class CreateSolidQueueTables < ActiveRecord::Migration[8.1]
  TABLES = %w[
    solid_queue_blocked_executions solid_queue_claimed_executions solid_queue_failed_executions
    solid_queue_jobs solid_queue_pauses solid_queue_processes solid_queue_ready_executions
    solid_queue_recurring_executions solid_queue_recurring_tasks solid_queue_scheduled_executions
    solid_queue_semaphores solid_queue_batches solid_queue_batch_executions
  ].freeze

  def up
    existing = TABLES & connection.data_sources
    if existing.empty?
      define_queue_schema(connection)
    elsif existing.size == TABLES.size
      define_queue_schema(ExistingSchemaVerifier.new(connection))
    else
      raise "Solid Queue tiene una instalación incompleta; revise sus tablas antes de continuar."
    end
  end

  def down
    raise ActiveRecord::IrreversibleMigration, "Las tablas de Solid Queue pueden contener trabajos."
  end

  class ExistingSchemaVerifier
    def initialize(connection)
      @connection = connection
    end

    def create_table(name)
      definition = ActiveRecord::ConnectionAdapters::TableDefinition.new(@connection, name)
      yield definition
      columns = @connection.columns(name).index_by(&:name)
      primary_key = columns["id"]
      incompatible!(name, "clave primaria") unless @connection.primary_key(name) == "id" &&
        primary_key && primary_key.type == :integer && primary_key.limit == 8 && !primary_key.null

      definition.columns.each do |expected|
        actual = columns.delete(expected.name)
        expected_type = expected.type == :bigint ? :integer : expected.type
        expected_limit = case expected.type
        when :bigint then 8
        when :integer then expected.options.fetch(:limit, 4)
        else expected.options[:limit]
        end
        compatible = actual && actual.type == expected_type &&
          actual.limit == expected_limit &&
          actual.null == expected.options.fetch(:null, true) &&
          actual.default == expected.options[:default]&.to_s && actual.default_function.nil?
        incompatible!(name, "columna #{expected.name}") unless compatible
      end

      columns.except("id").each_value do |column|
        incompatible!(name, "columna adicional #{column.name}") if !column.null && column.default.nil? && column.default_function.nil?
      end

      indexes = @connection.indexes(name).index_by(&:name)
      definition.indexes.each do |columns, options|
        index = indexes[options.fetch(:name)]
        compatible = index && index.columns == Array(columns) &&
          index.unique == options.fetch(:unique, false) && index.where.nil?
        incompatible!(name, "índice #{options.fetch(:name)}") unless compatible
      end
    end

    def add_foreign_key(from, to, column:, on_delete:)
      found = @connection.foreign_keys(from).any? do |key|
        key.to_table == to && key.column == column && key.on_delete == on_delete
      end
      incompatible!(from, "clave foránea #{column}") unless found
    end

    private

    def incompatible!(table, detail)
      raise "Esquema de Solid Queue incompatible: #{table}, #{detail}."
    end
  end

  private

  def define_queue_schema(schema)
    schema.create_table "solid_queue_blocked_executions" do |t|
      t.bigint "job_id", null: false
      t.string "queue_name", null: false
      t.integer "priority", default: 0, null: false
      t.string "concurrency_key", null: false
      t.datetime "expires_at", null: false
      t.datetime "created_at", null: false
      t.index [ "concurrency_key", "priority", "job_id" ], name: "index_solid_queue_blocked_executions_for_release"
      t.index [ "expires_at", "concurrency_key" ], name: "index_solid_queue_blocked_executions_for_maintenance"
      t.index [ "job_id" ], name: "index_solid_queue_blocked_executions_on_job_id", unique: true
    end

    schema.create_table "solid_queue_claimed_executions" do |t|
      t.bigint "job_id", null: false
      t.bigint "process_id"
      t.datetime "created_at", null: false
      t.index [ "job_id" ], name: "index_solid_queue_claimed_executions_on_job_id", unique: true
      t.index [ "process_id", "job_id" ], name: "index_solid_queue_claimed_executions_on_process_id_and_job_id"
    end

    schema.create_table "solid_queue_failed_executions" do |t|
      t.bigint "job_id", null: false
      t.text "error"
      t.datetime "created_at", null: false
      t.index [ "job_id" ], name: "index_solid_queue_failed_executions_on_job_id", unique: true
    end

    schema.create_table "solid_queue_jobs" do |t|
      t.string "queue_name", null: false
      t.string "class_name", null: false
      t.text "arguments"
      t.integer "priority", default: 0, null: false
      t.string "active_job_id"
      t.datetime "scheduled_at"
      t.datetime "finished_at"
      t.string "concurrency_key"
      t.datetime "created_at", null: false
      t.datetime "updated_at", null: false
      t.bigint "batch_id"
      t.index [ "active_job_id" ], name: "index_solid_queue_jobs_on_active_job_id"
      t.index [ "batch_id" ], name: "index_solid_queue_jobs_on_batch_id"
      t.index [ "class_name" ], name: "index_solid_queue_jobs_on_class_name"
      t.index [ "finished_at" ], name: "index_solid_queue_jobs_on_finished_at"
      t.index [ "queue_name", "finished_at" ], name: "index_solid_queue_jobs_for_filtering"
      t.index [ "scheduled_at", "finished_at" ], name: "index_solid_queue_jobs_for_alerting"
    end

    schema.create_table "solid_queue_pauses" do |t|
      t.string "queue_name", null: false
      t.datetime "created_at", null: false
      t.index [ "queue_name" ], name: "index_solid_queue_pauses_on_queue_name", unique: true
    end

    schema.create_table "solid_queue_processes" do |t|
      t.string "kind", null: false
      t.datetime "last_heartbeat_at", null: false
      t.bigint "supervisor_id"
      t.integer "pid", null: false
      t.string "hostname"
      t.text "metadata"
      t.datetime "created_at", null: false
      t.string "name", null: false
      t.index [ "last_heartbeat_at" ], name: "index_solid_queue_processes_on_last_heartbeat_at"
      t.index [ "name", "supervisor_id" ], name: "index_solid_queue_processes_on_name_and_supervisor_id", unique: true
      t.index [ "supervisor_id" ], name: "index_solid_queue_processes_on_supervisor_id"
    end

    schema.create_table "solid_queue_ready_executions" do |t|
      t.bigint "job_id", null: false
      t.string "queue_name", null: false
      t.integer "priority", default: 0, null: false
      t.datetime "created_at", null: false
      t.index [ "job_id" ], name: "index_solid_queue_ready_executions_on_job_id", unique: true
      t.index [ "priority", "job_id" ], name: "index_solid_queue_poll_all"
      t.index [ "queue_name", "priority", "job_id" ], name: "index_solid_queue_poll_by_queue"
    end

    schema.create_table "solid_queue_recurring_executions" do |t|
      t.bigint "job_id", null: false
      t.string "task_key", null: false
      t.datetime "run_at", null: false
      t.datetime "created_at", null: false
      t.index [ "job_id" ], name: "index_solid_queue_recurring_executions_on_job_id", unique: true
      t.index [ "task_key", "run_at" ], name: "index_solid_queue_recurring_executions_on_task_key_and_run_at", unique: true
    end

    schema.create_table "solid_queue_recurring_tasks" do |t|
      t.string "key", null: false
      t.string "schedule", null: false
      t.string "command", limit: 2048
      t.string "class_name"
      t.text "arguments"
      t.string "queue_name"
      t.integer "priority", default: 0
      t.boolean "static", default: true, null: false
      t.text "description"
      t.datetime "created_at", null: false
      t.datetime "updated_at", null: false
      t.index [ "key" ], name: "index_solid_queue_recurring_tasks_on_key", unique: true
      t.index [ "static" ], name: "index_solid_queue_recurring_tasks_on_static"
    end

    schema.create_table "solid_queue_scheduled_executions" do |t|
      t.bigint "job_id", null: false
      t.string "queue_name", null: false
      t.integer "priority", default: 0, null: false
      t.datetime "scheduled_at", null: false
      t.datetime "created_at", null: false
      t.index [ "job_id" ], name: "index_solid_queue_scheduled_executions_on_job_id", unique: true
      t.index [ "scheduled_at", "priority", "job_id" ], name: "index_solid_queue_dispatch_all"
    end

    schema.create_table "solid_queue_semaphores" do |t|
      t.string "key", null: false
      t.integer "value", default: 1, null: false
      t.datetime "expires_at", null: false
      t.datetime "created_at", null: false
      t.datetime "updated_at", null: false
      t.index [ "expires_at" ], name: "index_solid_queue_semaphores_on_expires_at"
      t.index [ "key", "value" ], name: "index_solid_queue_semaphores_on_key_and_value"
      t.index [ "key" ], name: "index_solid_queue_semaphores_on_key", unique: true
    end

    schema.create_table "solid_queue_batches" do |t|
      t.string "active_job_batch_id"
      t.string "description"
      t.text "on_finish"
      t.text "on_success"
      t.text "on_failure"
      t.text "metadata"
      t.integer "total_jobs", default: 0, null: false
      t.integer "completed_jobs", default: 0, null: false
      t.integer "failed_jobs", default: 0, null: false
      t.datetime "enqueued_at"
      t.datetime "finished_at"
      t.datetime "failed_at"
      t.datetime "created_at", null: false
      t.datetime "updated_at", null: false
      t.index [ "active_job_batch_id" ], name: "index_solid_queue_batches_on_active_job_batch_id", unique: true
      t.index [ "finished_at" ], name: "index_solid_queue_batches_on_finished_at"
    end

    schema.create_table "solid_queue_batch_executions" do |t|
      t.bigint "job_id", null: false
      t.bigint "batch_id", null: false
      t.datetime "created_at", null: false
      t.index [ "job_id" ], name: "index_solid_queue_batch_executions_on_job_id", unique: true
      t.index [ "batch_id" ], name: "index_solid_queue_batch_executions_on_batch_id"
    end

    schema.add_foreign_key "solid_queue_batch_executions", "solid_queue_batches", column: "batch_id", on_delete: :cascade
    schema.add_foreign_key "solid_queue_batch_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
    schema.add_foreign_key "solid_queue_blocked_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
    schema.add_foreign_key "solid_queue_claimed_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
    schema.add_foreign_key "solid_queue_failed_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
    schema.add_foreign_key "solid_queue_ready_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
    schema.add_foreign_key "solid_queue_recurring_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
    schema.add_foreign_key "solid_queue_scheduled_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  end
end
