defmodule Matara.WorkTexts do
  @moduledoc """
  Turns the texts in the params of a `Matara.Work.WorkOrder` action into text
  ids, as `Matara.Work.Evented` does before it calls the aggregate.
  """

  alias Matara.Work.Evented.Text

  @fields [
    :request,
    :acceptance,
    :understanding,
    :reasons,
    :reply,
    :result,
    :reason,
    :text,
    :answer
  ]

  def refer(params, work_order_id) do
    {params, _texts} = refer_with_texts(params, work_order_id)
    params
  end

  def refer_with_texts(params, work_order_id),
    do: Text.refer(params, work_order_id, Enum.filter(@fields, &Map.has_key?(params, &1)))

  def text_id(work_order_id, body), do: Text.id(work_order_id, body)
end
