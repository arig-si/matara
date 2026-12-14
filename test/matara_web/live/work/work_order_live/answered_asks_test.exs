defmodule MataraWeb.Work.WorkOrderLive.AnsweredAsksTest do
  use ExUnit.Case, async: true

  alias MataraWeb.Work.WorkOrderLive.AnsweredAsks

  @card %{id: "a1", stopped_title: nil, asked_at: ~U[2026-12-02 10:00:00Z], answer: nil}
  @answered %{"a1" => %{card: @card, answer: "Yes"}}

  test "keeps the card while the answer is the last thing in the history" do
    assert {@answered, %{asks: [%{answer: "Yes"}]}} =
             AnsweredAsks.keep(@answered, needs([], 7), %{"a1" => 7})
  end

  test "drops the card when something else is read along with the answer" do
    assert {answered, %{asks: []}} = AnsweredAsks.keep(@answered, needs([], 8), %{"a1" => 7})
    assert answered == %{}
  end

  test "keeps the card while the history does not have the answer yet" do
    assert {@answered, %{asks: [%{answer: "Yes"}]}} =
             AnsweredAsks.keep(@answered, needs([], 9), %{})
  end

  test "shows the open Ask once when it still reads as open" do
    assert {@answered, %{asks: [@card]}} =
             AnsweredAsks.keep(@answered, needs([@card], 7), %{"a1" => 7})
  end

  defp needs(asks, last_seq), do: %{asks: asks, last_seq: last_seq}
end
