defmodule Matara.Revisions.Queries.Profiles do
  @moduledoc false
  import Ecto.Query
  import Matara.Revisions.Queries.Revisions, only: [in_revision: 2]

  alias Matara.Revisions.Profile
  alias Matara.Revisions.Station

  def revision_profiles(revision_id) do
    Station
    |> in_revision(revision_id)
    |> order_by([station], station.id)
    |> select([station], station.profiles)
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

  def validate_profiles(profiles) do
    Enum.reduce_while(profiles, :ok, fn profile, :ok ->
      case Profile.validate_settings(profile) do
        :ok -> {:cont, :ok}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end
end
