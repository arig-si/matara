defmodule Matara.WorkTexts do
  @moduledoc """
  Turns the texts in the params of a `Matara.Work.WorkOrder` action into text
  ids and gives the action its time, as `Matara.Work` does before it calls the
  aggregate.
  """

  alias Matara.Work.Text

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

  def refer_with_texts(params, work_order_id) do
    params
    |> Map.put_new(:at, DateTime.utc_now())
    |> Text.refer(work_order_id, Enum.filter(@fields, &Map.has_key?(params, &1)))
  end

  def text_id(work_order_id, body), do: Text.id(work_order_id, body)
end
