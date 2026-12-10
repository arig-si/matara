defmodule MataraWeb.Floors.FloorLive.Data.Read do
  @moduledoc false

  alias Matara.CrossContext
  alias Matara.Floors
  alias Matara.Revisions
  alias MataraWeb.Floors.FloorLive.Data.Contents
  alias MataraWeb.Floors.FloorLive.Data.Summary
  alias MataraWeb.Floors.FloorLive.Data.Switch

  def read(scope, floor_id, number, limit, station_id) do
    with {:ok, overview} <- floor(scope, floor_id),
         selected = number || overview.default_revision_number,
         {:ok, contents} <- contents(scope, floor_id, selected),
         {:ok, tabs} <- Revisions.list_floor_revisions(scope, floor_id, selected, limit) do
      {:ok,
       %{
         summary: Summary.build(overview),
         switch: Switch.build(floor_id, overview.default_revision_number, selected, tabs),
         contents: Contents.build(contents),
         station: Contents.selected_station(contents, station_id)
       }}
    end
  end

  defp floor(scope, floor_id) do
    with {:error, _reason} <-
           CrossContext.floor_overview(scope, Floors.get_floor!(scope, floor_id)),
         do: {:error, :floor_not_found}
  rescue
    Ecto.NoResultsError -> {:error, :floor_not_found}
  end

  defp contents(scope, floor_id, number) do
    with {:error, _reason} <- Revisions.read_revision_contents(scope, floor_id, number),
         do: {:error, :revision_not_found}
  end
end
