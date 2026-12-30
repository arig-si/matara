defmodule MataraWeb.ExtensionAPI.WorkItemHandler do
  @moduledoc false
  @behaviour MataraWeb.ExtensionAPI.RequestHandler

  alias Matara.Ids
  alias Matara.Work
  alias MataraWeb.ExtensionAPI.Errors

  @impl true
  def methods, do: ~w(workItem/get)

  @impl true
  def handle_request(_identifier, "workItem/get", %{"workItemId" => work_item_id})
      when is_binary(work_item_id) do
    with {:ok, id} <- Ids.parse_work_item_id(work_item_id),
         {:ok, item} <- Work.fetch_work_item(id) do
      {:ok, %{ended: Work.work_item_ended?(item)}}
    else
      _none -> Errors.reply(:unknown_work_item)
    end
  end

  def handle_request(_identifier, "workItem/get", _params), do: Errors.invalid_params()
end
