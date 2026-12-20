defmodule MataraWeb.Shared.Views.Ask do
  @moduledoc """
  The wire shape of an Ask, with an `ask_` id.
  """

  import MataraWeb.Shared.Views.Body
  import MataraWeb.Shared.Views.Id

  def show(ask) do
    %{
      id: id(ask.id),
      item_id: id(ask.work_item_id),
      asking_station_id: ask.asking_station_id,
      asked_to: recipient(ask),
      text: body(ask.text),
      wait: ask.wait,
      regarding_id: id(ask.regarding_id),
      state: to_string(ask.state),
      answer: body(ask.answer_text),
      answered_by: answered_by(ask),
      answered_at: ask.answered_at
    }
  end

  defp recipient(ask) do
    %{kind: to_string(ask.asked_to_kind), id: ask.asked_to_id}
  end

  defp answered_by(%{state: :answered, answered_by_user_id: user_id}) when is_binary(user_id),
    do: %{kind: "user", id: user_id}

  defp answered_by(%{state: :answered} = ask), do: recipient(ask)
  defp answered_by(_ask), do: nil
end
