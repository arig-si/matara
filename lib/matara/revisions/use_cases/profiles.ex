defmodule Matara.Revisions.UseCases.Profiles do
  import Ecto.Query

  alias Matara.Repo
  alias Matara.Revisions.{Profile, Station}
  alias Matara.Work.Input

  def select_profile(revision_id, station_id, name) do
    with {:ok, station} <- fetch(in_revision(Station, revision_id), station_id) do
      case find_profile(station.profiles, name) do
        %{} = profile ->
          with :ok <- Profile.validate_settings(profile), do: {:ok, profile.name}

        nil when is_nil(name) ->
          {:ok, nil}

        nil ->
          names = Enum.map_join(station.profiles, ", ", & &1.name)
          available = if names == "", do: "none", else: names

          {:error,
           {:rule,
            "profile must name an available Profile at Station #{station.name} (#{available})."}}
      end
    end
  end

  def selected_profile(profiles, name) do
    case Enum.find(profiles, &(&1.name == name)) do
      nil ->
        {:ok, nil}

      profile ->
        with :ok <- Profile.validate_settings(profile) do
          {:ok, Map.take(profile, [:name, :harness, :model, :effort, :harness_settings])}
        end
    end
  end

  defp find_profile(profiles, nil), do: Enum.find(profiles, & &1.recommended)
  defp find_profile(profiles, name), do: Enum.find(profiles, &(&1.name == name))

  defp in_revision(schema, revision_id) do
    from row in schema, where: row.revision_id == ^revision_id
  end

  defp fetch(query, id) do
    with {:ok, id} <- Input.parse_id(id),
         record when not is_nil(record) <- Repo.get(query, id) do
      {:ok, record}
    else
      _ -> {:error, :not_found}
    end
  end
end
