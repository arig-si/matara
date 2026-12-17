defmodule Matara.Revisions.UseCases.Profiles do
  @moduledoc false
  import Matara.Revisions.Queries.Revisions, only: [in_revision: 2]

  alias Matara.Repo
  alias Matara.Revisions.Profile
  alias Matara.Revisions.Queries
  alias Matara.Revisions.Station

  def select_profile(revision_id, station_id, name) do
    with {:ok, station} <- Repo.fetch(in_revision(Station, revision_id), station_id) do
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

  def validate_revision_profiles(revision_id) do
    revision_id
    |> Queries.Profiles.revision_profiles()
    |> Repo.all()
    |> List.flatten()
    |> Queries.Profiles.validate_profiles()
  end

  defp find_profile(profiles, nil), do: Enum.find(profiles, & &1.recommended)
  defp find_profile(profiles, name), do: Enum.find(profiles, &(&1.name == name))
end
