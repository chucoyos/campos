Rails.application.routes.draw do
  devise_for :users
  get "catalog_transfers/:catalog/export", to: "catalog_transfers#export", as: :export_catalog_transfer
  post "catalog_transfers/:catalog/import", to: "catalog_transfers#import", as: :import_catalog_transfer
  resources :users
  resources :clients do
    resource :fiscal_profile, controller: "client_fiscal_profiles", only: %i[new create edit update]
    member do
      post "users", action: :link_user, as: :link_user
      delete "users/:user_id", action: :unlink_user, as: :unlink_user
    end
    patch "service_rates/:service_catalog_item_id", to: "client_service_rates#update", as: :service_rate
  end
  resources :yard_areas do
    resources :sections, controller: "yard_area_sections", only: %i[create update destroy] do
      member do
        post :assign_slots
        post :release_slots
      end
    end
  end
  resources :carriers do
    member do
      post "users", action: :link_user, as: :link_user
      delete "users/:user_id", action: :unlink_user, as: :unlink_user
    end
  end
  resources :master_bls do
    member do
      get :template
      post :import
      get :confirm_destroy
      patch :confirm_cargo
      patch :upload_document
      get :document
      delete :remove_document
    end
  end
  resources :cargo_manifests do
    member do
      get :template
      post :import
      patch :confirm
      patch :reopen
      patch :start_initial_inventory
      get "stage_photos/:section", to: "cargo_manifest_photos#index", as: :stage_photos
      post "stage_photos/:section", to: "cargo_manifest_photos#create"
      delete "stage_photos/:section", to: "cargo_manifest_photos#destroy_all"
      post "stage_photos/:section/zip", to: "cargo_manifest_photos#zip", as: :zip_stage_photos
      get "stage_photos/:section/:photo_id", to: "cargo_manifest_photos#show", as: :stage_photo
      delete "stage_photos/:section/:photo_id", to: "cargo_manifest_photos#destroy"
    end
    resources :cargo_items, only: %i[show create update destroy]
  end
  resources :general_cargo_receipts, only: :show do
    member do
      post :issue_pass
      post :report_discrepancy
      post :adjust_item
      delete "items/:item_id", action: :remove_item, as: :remove_item
      patch :confirm_adjustment
      patch :confirm
      post :photos, action: :upload_photos
      get "photos/:photo_id", action: :photo, as: :photo
      delete "photos/:photo_id", action: :remove_photo
    end
  end
  post "cargo_manifests/:id/general_receipt", to: "general_cargo_receipts#create", as: :create_general_cargo_receipt
  resources :general_cargo_receipt_passes, only: :show do
    patch :cancel, on: :member
  end
  get "gate/receipt/:token", to: "general_cargo_receipt_gate#open", as: :general_receipt_gate_pass
  get "gate/receipts/:id", to: "general_cargo_receipt_gate#show", as: :general_receipt_gate
  post "gate/receipts/:id", to: "general_cargo_receipt_gate#complete", as: :complete_general_receipt_gate
  resources :cargo_packagings, except: :show
  resources :service_catalog_items, only: %i[index show new create edit update]
  resources :cfdi_invoices, only: %i[index show new create edit update destroy] do
    get :issuing, on: :collection
    get :issue_notices, on: :collection
    get :cancelling, on: :collection
    post :request_issue, on: :member
    post :retry_issue, on: :member
    post :request_cancel, on: :member
    post :reconcile_cancel, on: :member
    post :retry_email, on: :member
    post :resend_email, on: :member
    post :sync_documents, on: :member
    get :documents, on: :member
    get :download, on: :member
  end
  resources :yard_service_charges, only: :index
  resources :containers do
    member do
      get :photos
      post :upload_photos
      delete :remove_photos
      post :zip_photos
      delete "photos/:photo_id", action: :remove_photo, as: :remove_photo
    end
    resource :yard_storage_start_override, only: :create
  end
  resources :container_assignments, only: %i[index new create] do
    patch :cancel, on: :member
  end
  resources :movement_passes, only: %i[index new create show] do
    patch :cancel, on: :member
  end
  resources :cargo_dispatch_requests, only: %i[index new create show] do
    get :mbl_options, on: :collection
    post :add_instruction, on: :member
    delete "instructions/:instruction_id", action: :remove_instruction, on: :member, as: :remove_instruction
    resources :cargo_dispatch_trips, only: %i[create]
  end
  resources :cargo_dispatch_trips, only: %i[index show] do
    member do
      post :reserve
      patch :assign_carrier
      patch :prepare
      patch :confirm_loading
      patch :cancel
      post :issue_pass
      get :tally
      get :exit_photos, to: "cargo_dispatch_trip_photos#index"
      post :exit_photos, to: "cargo_dispatch_trip_photos#create"
      delete :exit_photos, to: "cargo_dispatch_trip_photos#destroy_all"
      post :zip_exit_photos, to: "cargo_dispatch_trip_photos#zip"
      get "exit_photos/:photo_id", to: "cargo_dispatch_trip_photos#show", as: :exit_photo
      delete "exit_photos/:photo_id", to: "cargo_dispatch_trip_photos#destroy"
    end
  end
  resources :cargo_dispatch_passes, only: %i[show] do
    patch :cancel, on: :member
  end
  get "gate/cargo/:token", to: "cargo_dispatch_gate#open", as: :cargo_gate_pass
  get "gate/cargo_passes/:id", to: "cargo_dispatch_gate#show", as: :cargo_gate_movement
  post "gate/cargo_passes/:id", to: "cargo_dispatch_gate#complete", as: :complete_cargo_gate_movement
  post "forklift/dispatch/:id/report", to: "cargo_dispatch_forklift#report", as: :report_cargo_dispatch
  resources :deconsolidations, only: %i[index show create] do
    patch :advance, on: :member
    get :labels, on: :member
  end
  get "forklift", to: "forklift#index", as: :forklift
  post "forklift/pick", to: "forklift#pick", as: :forklift_pick
  post "forklift/store", to: "forklift#store", as: :forklift_store
  resources :work_schedules, only: %i[index new create show] do
    patch :cancel, on: :member
  end
  get "gate", to: "gate#index", as: :gate
  post "gate/scan", to: "gate#scan", as: :scan_gate_pass
  get "gate/passes/:token", to: "gate#open_pass", as: :gate_pass
  get "gate/movements/:id", to: "gate#show", as: :gate_movement
  post "gate/movements/:id/photos", to: "gate#upload_photos", as: :gate_movement_photos
  delete "gate/movements/:id/photos/:photo_id", to: "gate#remove_photo", as: :remove_gate_movement_photo
  post "gate/movements/:id/exit_photos", to: "gate#upload_exit_photos", as: :gate_movement_exit_photos
  delete "gate/movements/:id/exit_photos/:photo_id", to: "gate#remove_exit_photo", as: :remove_gate_movement_exit_photo
  post "gate/complete/:id", to: "gate#complete", as: :complete_gate_movement
  get "crane", to: "crane#index", as: :crane
  get "crane/rehandles/search", to: "crane#search_rehandles", as: :search_crane_rehandles
  get "crane/rehandles/new", to: "crane#new_rehandle", as: :new_crane_rehandle
  post "crane/rehandles", to: "crane#create_rehandle", as: :create_crane_rehandle
  patch "crane/work_orders/:id/complete", to: "crane#complete", as: :complete_crane_work_order
  patch "crane/work_orders/:id/cancel", to: "crane#cancel", as: :cancel_crane_work_order
  patch "crane/rehandling_requests/:id/cancel", to: "crane#cancel_request", as: :cancel_crane_rehandling_request
  patch "crane/movement_plans/:id/cancel", to: "crane#cancel_plan", as: :cancel_crane_movement_plan
  patch "crane/movement_plans/:id/destination", to: "crane#update_plan_destination", as: :update_crane_movement_plan_destination
  patch "crane/movement_plans/:id/retry", to: "crane#retry_plan", as: :retry_crane_movement_plan
  get "containers/:container_id/movements/:id/photos", to: "containers#movement_photos", as: :container_movement_photos
  get "yard", to: "yard#index", as: :yard
  resources :yard_slots, only: [] do
    patch :toggle, on: :member
  end
  get "warehouse", to: "warehouse#index", as: :warehouse
  get "warehouse/labels", to: "warehouse#labels", as: :warehouse_labels
  resources :warehouse_slots, only: :show do
    patch :store, on: :member
    get :movable_items, on: :member
  end
  get "home/index"
  # Define your application routes per the DSL in https://guides.rubyonrails.org/routing.html

  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", as: :rails_health_check

  # Render dynamic PWA files from app/views/pwa/* (remember to link manifest in application.html.erb)
  # get "manifest" => "rails/pwa#manifest", as: :pwa_manifest
  # get "service-worker" => "rails/pwa#service_worker", as: :pwa_service_worker

  # Defines the root path route ("/")
  # Los administradores aterrizan en MBL; el resto en la página de inicio.
  authenticated :user, ->(user) { user.admin? } do
    root "master_bls#index", as: :admin_root
  end
  authenticated :user, ->(user) { user.cliente? && user.client_id.present? } do
    root "master_bls#index", as: :client_root
  end
  root "home#index"

  match "/:code", to: "errors#show", via: :all, constraints: { code: /400|404|422|500/ }, as: :error
end
