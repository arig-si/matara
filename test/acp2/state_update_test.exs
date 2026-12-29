defmodule ACP2.StateUpdateTest do
  use ExUnit.Case, async: true

  import Ecto.Changeset, only: [apply_changes: 1]

  alias ACP2.Background
  alias ACP2.BackgroundWork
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

  test "reads the background work" do
    background = [
      %{"type" => "terminal", "terminal_id" => "3"},
      %{"type" => "tool_call", "tool_call_id" => "call_9"},
      %{"type" => "subagent", "session_id" => "sess_2"}
    ]

    assert %StateUpdate{
             background: %Background{
               work: [
                 %BackgroundWork{type: :terminal, terminal_id: "3"},
                 %BackgroundWork{type: :tool_call, tool_call_id: "call_9"},
                 %BackgroundWork{type: :subagent, session_id: "sess_2"}
               ]
             }
           } = read(%{"state" => "idle", "background" => background})
  end

  test "tells no background work apart from background work that is not reported" do
    assert %StateUpdate{background: %Background{work: []}} =
             read(%{"state" => "idle", "background" => []})

    assert %StateUpdate{background: nil} = read(%{"state" => "idle"})
  end

  test "keeps background work of a type the client doesn't know" do
    background = [%{"type" => "_watcher", "session_id" => 7}]

    assert %StateUpdate{background: %Background{work: [work]}} =
             read(%{"state" => "idle", "background" => background})

    assert %BackgroundWork{type: "_watcher", session_id: nil} = work
  end

  test "counts background work it cannot read as not reported" do
    terminal = %{"type" => "terminal", "terminal_id" => "3"}

    for background <- [
          "none",
          %{},
          [terminal, "4"],
          [terminal, %{}],
          [%{"type" => 1}],
          [%{"type" => "terminal"}],
          [%{"type" => "tool_call", "tool_call_id" => 9}]
        ] do
      changeset = changeset(%{"state" => "idle", "background" => background})

      assert changeset.valid?
      assert %StateUpdate{state: :idle, background: nil} = apply_changes(changeset)
    end
  end

  test "needs a state" do
    refute changeset(%{}).valid?
    refute changeset(%{"state" => 1}).valid?
  end
end
