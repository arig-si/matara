defmodule MataraWeb.CustomerMcp.Tools.Answer do
  @moduledoc "Answer an open Ask (a question or direction). Copy ask_id from needs_you.asks.data and pass the answer text. An Owner can answer any User-addressed Ask. Other Users can answer Asks addressed to them. ApprovalRequests have their own IDs and are decided in the CLI, web UI or REST."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.CustomerMcp.ToolResponse, only: [tool_response: 2]
  import MataraWeb.CustomerMcp.ToolScope, only: [refresh_scope: 1]

  alias Matara.Work
  alias MataraWeb.WorkJson

  schema do
    field :ask_id, :string,
      required: true,
      regex: ~r/^ask_[0-7][0-9a-hjkmnp-tv-z]{25}$/,
      description: "Ask id from get_work_order.needs_you.asks.data[].ask_id."

    field :answer, :string,
      required: true,
      description: "Full answer to the Ask. Maximum 20000 grapheme clusters."
  end

  @impl true
  def execute(%{ask_id: ask_id, answer: answer}, frame) do
    result =
      with {:ok, scope} <- refresh_scope(frame.assigns.current_scope),
           {:ok, work_order, version} <- Work.answer_ask(scope, ask_id, %{answer: answer}),
           :ok <- Work.await_asks(work_order.id, version),
           {:ok, ask} <- Work.get_ask(scope, ask_id),
           do: {:ok, receipt(WorkJson.ask(ask))}

    {:reply, tool_response(result, frame), frame}
  end

  defp receipt(ask) do
    ask
    |> Map.take([:state, :answer, :answered_by, :answered_at])
    |> Map.put(:ask_id, ask.id)
  end
end
