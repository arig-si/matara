defmodule MataraWeb.WorkItemMcp.Tools.Answer do
  @moduledoc "Answer an open question or direction addressed to you about your Work Item or one you created, using the Ask id. Marks the Ask answered. Returns the Ask."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias Matara.Work
  alias MataraWeb.WorkItemMcp.Asks

  schema do
    field :ask_id, :string,
      required: true,
      regex: ~r/^ask_[0-7][0-9a-hjkmnp-tv-z]{25}$/,
      description: "Id of the Ask."

    field :answer, :string,
      required: true,
      description: "The answer. Maximum 20000 grapheme clusters."
  end

  @impl true
  def execute(params, frame) do
    reply(frame, fn scope ->
      with {:ok, work_order, version} <-
             Work.answer_ask(scope, params.ask_id, %{"answer" => params.answer}),
           do: Asks.read(scope, work_order.id, version, params.ask_id)
    end)
  end
end
