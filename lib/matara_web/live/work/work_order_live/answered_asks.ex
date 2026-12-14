defmodule MataraWeb.Work.WorkOrderLive.AnsweredAsks do
  @moduledoc """
  Keeps the card of an Ask the user just answered on the page. The Ask stops being open
  before the history records the answer, so the card stays until the history has an entry
  after the answer's own.
  """

  alias MataraWeb.Work.WorkOrderLive.Data.NeedsYou

  def keep(answered, needs, answered_at) do
    answered =
      Map.filter(answered, fn {id, _entry} ->
        is_nil(answered_at[id]) or answered_at[id] >= needs.last_seq
      end)

    open_ids = MapSet.new(needs.asks, & &1.id)

    cards =
      for {id, %{card: card, answer: text}} <- answered, not MapSet.member?(open_ids, id) do
        %{card | answer: text}
      end

    {answered, %{needs | asks: NeedsYou.sort(needs.asks ++ cards)}}
  end
end
