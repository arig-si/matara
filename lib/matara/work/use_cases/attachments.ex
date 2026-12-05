defmodule Matara.Work.UseCases.Attachments do
  import Matara.Work.Item, only: [is_supplier: 2]

  alias Matara.{Floors, Revisions}
  alias Matara.Work.{Attachments, Queries}

  def get_input_file(scope, item_id, sha256) do
    sha256 = String.downcase(sha256)

    with {:ok, item} <- Queries.Items.fetch_visible_item(scope, item_id),
         :ok <- authorize(scope, :get_input_file, item),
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

  defp authorize(scope, :get_input_file, item) when is_supplier(scope, item), do: :ok
  defp authorize(_scope, _action, _item), do: {:error, :forbidden}
end
