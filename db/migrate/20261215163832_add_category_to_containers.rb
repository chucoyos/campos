class AddCategoryToContainers < ActiveRecord::Migration[8.1]
  def change
    add_column :containers, :category, :string
  end
end
