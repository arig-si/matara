defmodule Matara.Revisions.Queries.Profiles do
  import Ecto.Query
  import Matara.Revisions.Queries.Revisions, only: [in_revision: 2]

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

  def validate_revision_profiles(revision_id) do
    Station
    |> in_revision(revision_id)
    |> order_by([station], station.id)
    |> select([station], station.profiles)
    |> Repo.all()
    |> List.flatten()
    |> validate_profiles()
  end

  def validate_profiles(profiles) do
    Enum.reduce_while(profiles, :ok, fn profile, :ok ->
      case Profile.validate_settings(profile) do
        :ok -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp find_profile(profiles, nil), do: Enum.find(profiles, & &1.recommended)
  defp find_profile(profiles, name), do: Enum.find(profiles, &(&1.name == name))

  defp fetch(query, id) do
    with {:ok, id} <- Input.parse_id(id),
         record when not is_nil(record) <- Repo.get(query, id) do
      {:ok, record}
    else
      _ -> {:error, :not_found}
    end
  end
end
