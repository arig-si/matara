defmodule Matara.Repo.Migrations.CreateWorkItemAttachmentViews do
  use Ecto.Migration

  def change do
    create table(:work_item_attachment_views, primary_key: false) do
      add :work_item_id, :uuid, primary_key: true
      add :kind, :text, primary_key: true
      add :attempt, :integer, primary_key: true
      add :position, :integer, primary_key: true
      add :work_order_id, :uuid, null: false
      add :label, :text, null: false
      add :url, :text
      add :file_sha256, :text
    end

    create index(:work_item_attachment_views, [:file_sha256, :work_item_id],
             where: "file_sha256 IS NOT NULL"
           )

    create index(:work_item_attachment_views, [:work_order_id])
  end
end
