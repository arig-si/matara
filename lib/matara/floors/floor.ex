defmodule Matara.Floors.Floor do
  @moduledoc false
  use Matara.Schema
  use Matara.OpenApi

  import Ecto.Changeset
  import Matara.Configuration

  alias Matara.Ids
  alias Matara.Text

  @primary_key {:id, TypeID, prefix: Ids.floor_prefix(), type: :uuid, read_after_writes: true}
  schema "floors" do
    field :name, :string
    field :top_group_name, :string
    field :deleted_at, :utc_datetime_usec
    field :default_revision_id, TypeID, prefix: Ids.revision_prefix(), type: :uuid
  end

  open_api_property(key: :id, schema: id(Ids.floor_prefix()))
  open_api_property(key: :name, schema: %Schema{type: :string, minLength: 1, maxLength: 200})

  open_api_property(
    key: :top_group_name,
    schema: %Schema{
      type: :string,
      minLength: 1,
      maxLength: 64,
      pattern: "^[a-z][a-z0-9-]*$"
    }
  )

  open_api_property(key: :default_revision_id, schema: id(Ids.revision_prefix()))

  open_api_schema(
    title: "Floor",
    description: "A workspace with a history of Revisions.",
    required: [:id, :name, :top_group_name, :default_revision_id],
    properties: [:id, :name, :top_group_name, :default_revision_id]
  )

  def create_changeset(floor, attrs) do
    changeset =
      floor |> rename_changeset(attrs) |> cast(attrs, [:top_group_name], empty_values: [])

    changeset =
      case {get_change(changeset, :name), changeset.params} do
        {name, params} when is_binary(name) and not is_map_key(params, "top_group_name") ->
          key = key_from_name(name)
          put_change(changeset, :top_group_name, if(key?(key), do: key, else: "top"))

        _ ->
          changeset
      end

    changeset
    |> validate_required([:top_group_name])
    |> validate_key(:top_group_name)
  end

  def update_changeset(floor, attrs) do
    floor
    |> rename_changeset(attrs)
    |> cast(attrs, [:default_revision_id], empty_values: [], force_changes: true)
    |> validate_required([:default_revision_id])
    |> foreign_key_constraint(:default_revision_id)
  end

  def delete_changeset(floor, now), do: change(floor, deleted_at: now)

  def rename_changeset(floor, attrs) do
    floor
    |> cast(attrs, [:name], empty_values: [])
    |> validate_required([:name])
    |> Text.validate(:name, 200, :nonempty_string)
    |> unique_constraint(:name)
  end
end
