defmodule MataraWeb.Floors.FloorLive.Data.Edit do
  @moduledoc false

  import MataraWeb.ErrorMessages, only: [translate_error: 1]

  alias Matara.Ids
  alias Matara.Revisions

  @revision_limit 200

  def open(scope, floor) do
    default = Revisions.get_revision!(scope, floor.default_revision_id)

    with {:ok, revisions} <-
           Revisions.list_floor_revisions(scope, floor.id, default.number, @revision_limit) do
      {:ok,
       clear(%{
         name: floor.name,
         default_revision_id: floor.default_revision_id,
         revision_id: floor.default_revision_id,
         revisions: Enum.sort_by(revisions.data, & &1.number, :desc),
         confirming?: false
       })}
    end
  end

  def draft(edit, params),
    do: clear(%{edit | name: params["name"], revision_id: revision_id(params)})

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

  defp revision_id(%{"default_revision_id" => value}) do
    case Ids.parse_revision_id(value) do
      {:ok, id} -> id
      :error -> value
    end
  end

  defp revision_id(_params), do: nil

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
end
