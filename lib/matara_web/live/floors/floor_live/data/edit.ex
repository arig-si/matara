defmodule MataraWeb.Floors.FloorLive.Data.Edit do
  @moduledoc false

  import MataraWeb.CoreComponents, only: [translate_error: 1]

  alias Matara.Floors
  alias Matara.Revisions

  @revision_limit 200

  def open(scope, floor_id) do
    floor = Floors.get_floor!(scope, floor_id)
    default = Revisions.get_revision!(scope, floor.default_revision_id)

    with {:ok, revisions} <-
           Revisions.list_floor_revisions(scope, floor_id, default.number, @revision_limit) do
      {:ok,
       clear(%{
         floor_name: floor.name,
         name: floor.name,
         default_revision_id: floor.default_revision_id,
         revision_id: floor.default_revision_id,
         revisions: Enum.sort_by(revisions.data, & &1.number, :desc),
         confirming?: false
       })}
    end
  rescue
    Ecto.NoResultsError -> {:error, :not_found}
  end

  def draft(edit, params),
    do: clear(%{edit | name: params["name"], revision_id: params["default_revision_id"]})

  def attrs(%{revision_id: id, default_revision_id: id} = edit), do: %{"name" => edit.name}
  def attrs(edit), do: %{"name" => edit.name, "default_revision_id" => edit.revision_id}

  def not_saved(edit, %Ecto.Changeset{} = changeset) do
    %{
      clear(edit)
      | name_errors: errors(changeset, :name),
        revision_errors: revision_errors(edit, changeset)
    }
  end

  def not_saved(edit, reason), do: %{clear(edit) | error: message(reason)}

  def not_deleted(edit, %Ecto.Changeset{}) do
    %{
      clear(edit)
      | confirming?: false,
        error: "This Floor has Work Orders, so it cannot be deleted."
    }
  end

  def not_deleted(edit, reason), do: %{clear(edit) | confirming?: false, error: message(reason)}

  defp clear(edit), do: Map.merge(edit, %{name_errors: [], revision_errors: [], error: nil})

  defp revision_errors(edit, changeset) do
    case changeset.errors[:default_revision_id] do
      {_message, [validation: :root_stations]} ->
        number = Enum.find(edit.revisions, &(&1.id == edit.revision_id)).number

        [
          "Revision #{number} cannot be the default until every Station Group in it has a root Station."
        ]

      _ ->
        errors(changeset, :default_revision_id)
    end
  end

  defp errors(changeset, field),
    do: for({^field, error} <- changeset.errors, do: translate_error(error))

  defp message(:forbidden), do: "Only an Owner or an admin can change this Floor."
  defp message(:not_found), do: "This Floor no longer exists."
end
