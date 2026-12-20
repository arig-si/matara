defmodule Matara.RevisionsFixtures do
  @moduledoc false

  alias Matara.Repo
  alias Matara.Revisions.Profile
  alias Matara.Revisions.Station

  @doc "Stores harness settings the Station's Profile would refuse, as an older release could."
  def unsupported_settings_fixture(station_id) do
    profile = %Profile{
      name: "codex",
      harness: "codex",
      model: "example",
      when: "By default",
      recommended: true,
      harness_settings: %{"mcp_servers" => %{}}
    }

    Station
    |> Repo.get!(station_id)
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.put_embed(:profiles, [profile])
    |> Repo.update!()
  end
end
