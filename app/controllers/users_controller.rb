class UsersController < ApplicationController
  before_action :set_user, only: %i[show edit update destroy]

  def index
    authorize User
    @pagy, @users = paginate(apply_filters(policy_scope(User)).includes(:client, :carrier).order(:email))
  end

  def show
  end

  def new
    @user = User.new(params.permit(:client_id, :carrier_id))
    @user.role = "cliente" if @user.client_id
    @user.role = "transporte" if @user.carrier_id
    authorize @user
  end

  def create
    @user = User.new(user_params)
    authorize @user

    if @user.save
      redirect_to users_path, notice: t("flash.users.create")
    else
      render :new, status: :unprocessable_content
    end
  end

  def edit
  end

  def update
    attrs = user_params
    attrs = attrs.except(:password, :password_confirmation) if attrs[:password].blank?

    if @user.update(attrs)
      redirect_to users_path, notice: t("flash.users.update")
    else
      render :edit, status: :unprocessable_content
    end
  end

  def destroy
    if @user.destroy
      redirect_to users_path, notice: t("flash.users.destroy")
    else
      redirect_to @user, alert: t("flash.users.destroy_restricted")
    end
  end

  private

  def filter_fields
    [
      { name: "q", type: :text, label: User.human_attribute_name(:email),
        apply: ->(scope, value) { scope.where("users.email ILIKE ?", like(value)) } },
      { name: "role", type: :select, label: User.human_attribute_name(:role),
        options: User::ROLES.map { |role| [ t("users.roles.#{role}"), role ] },
        apply: ->(scope, value) { scope.where(role: value) } }
    ]
  end

  def set_user
    @user = User.find(params[:id])
    authorize @user
  end

  def user_params
    params.expect(user: %i[email role client_id carrier_id password password_confirmation])
  end
end
