defmodule MataraWeb.WorkItemMcp.Tools.Ask do
  @moduledoc "Send a question or a direction to your customer. Give work_item_id to send it to the supplier of a Work Item you created. The Ask stays open until answered or until its Work Item is accepted or cancelled. To ask your customer about an earlier Ask addressed to you, set regarding to the id of that Ask. Returns the Ask."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias Matara.Work
  alias MataraWeb.WorkItemMcp.Asks

  schema do
    field :text, :string,
      required: true,
      description: "The question or direction. Maximum 20000 grapheme clusters."

    field :work_item_id, :string,
      regex: ~r/^wi_[0-7][0-9a-hjkmnp-tv-z]{25}$/,
      description:
        "Id of a Work Item you created, to ask its supplier. Defaults to asking your customer."

    field :regarding, :string,
      regex: ~r/^ask_[0-7][0-9a-hjkmnp-tv-z]{25}$/,
      description: "Id of an earlier Ask addressed to you."

    field :wait, :boolean,
      default: false,
      description: "Park your run until the Ask is answered."
  end

  @impl true
  def execute(params, frame) do
    reply(frame, fn scope ->
      id = to_string(Work.new_ask_id())

      attrs = %{
        "id" => id,
        "text" => params.text,
        "wait" => params.wait,
        "regarding_id" => params[:regarding]
      }

      with {:ok, work_order, version} <-
             Work.post_ask(scope, params[:work_item_id] || scope.subject_id, attrs),
           do: Asks.read(scope, work_order.id, version, id)
    end)
  end
end
