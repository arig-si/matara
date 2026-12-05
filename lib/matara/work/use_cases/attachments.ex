defmodule Matara.Work.UseCases.Attachments do
  alias Matara.{Floors, Revisions}
  alias Matara.Work.{Access, Attachments, Queries}

  def get_input_file(scope, item_id, sha256) do
    sha256 = String.downcase(sha256)

    with {:ok, item} <- Queries.Items.fetch_visible_item(scope, item_id),
         :ok <- Access.supplier(scope, item),
         true <- Enum.any?(item.attachments, &(&1["file_sha256"] == sha256)),
         {:ok, revision} <- item_revision(scope, item) do
      Floors.get_file(scope, revision.floor_id, sha256, Attachments.attached_files(scope))
    else
      false -> {:error, :not_found}
      {:error, _} = error -> error
    end
  end

  defp item_revision(scope, item) do
    with {:ok, _station, revision} <- Revisions.runner_station(scope, item.station_id),
         do: {:ok, revision}
  end
end
