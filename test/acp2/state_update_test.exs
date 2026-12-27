defmodule ACP2.StateUpdateTest do
  use ExUnit.Case, async: true

  import Ecto.Changeset, only: [apply_changes: 1]

  alias ACP2.Error
  alias ACP2.StateUpdate

  defp changeset(attrs), do: StateUpdate.changeset(%StateUpdate{}, attrs)
  defp read(attrs), do: attrs |> changeset() |> apply_changes()

  test "reads the state and why the agent stopped" do
    assert %StateUpdate{state: :running, stop_reason: nil} = read(%{"state" => "running"})

    assert %StateUpdate{state: :idle, stop_reason: :end_turn} =
             read(%{"state" => "idle", "stop_reason" => "end_turn"})
  end

  test "reads the error the agent stopped with" do
    error = %{"code" => -32_603, "message" => "Model unavailable"}

    assert %StateUpdate{stop_reason: :error, error: %Error{message: "Model unavailable"}} =
             read(%{"state" => "idle", "stop_reason" => "error", "error" => error})
  end

  test "keeps a state and a stop reason the client doesn't know" do
    assert %StateUpdate{state: "_paused"} = read(%{"state" => "_paused"})

    assert %StateUpdate{stop_reason: "_budget"} =
             read(%{"state" => "idle", "stop_reason" => "_budget"})
  end

  test "needs a state" do
    refute changeset(%{}).valid?
    refute changeset(%{"state" => 1}).valid?
  end
end
