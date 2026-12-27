defmodule Matara.LlmWorkers.ExtensionRequests do
  @moduledoc "Answers what Extensions ask about the Work Item a session was opened for."
  @behaviour Matara.Extensions.RequestHandler

  alias Matara.Ids
  alias Matara.Work

  @invalid_params {:error, -32_602, "Invalid params"}
  @unknown_work_item {:error, -32_014, "Unknown Work Item"}

  @impl true
  def handle_request(_identifier, "workItem/get", %{"workItemId" => work_item_id})
      when is_binary(work_item_id) do
    with {:ok, id} <- Ids.parse_work_item_id(work_item_id),
         {:ok, item} <- Work.fetch_work_item(id) do
      {:ok, %{ended: Work.work_item_ended?(item)}}
    else
      _none -> @unknown_work_item
    end
  end

  def handle_request(_identifier, "workItem/get", _params), do: @invalid_params
end
