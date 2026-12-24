defmodule Matara.RuntimeFixtures do
  @moduledoc false

  alias Matara.Repo
  alias Matara.Runtime.ApprovalRequest
  alias Matara.Runtime.TranscriptPart
  alias Matara.Runtime.Views.CurrentRun
  alias Matara.Work.Views.WorkItem

  def current_run_fixture(work_item_id, attrs \\ %{}) do
    item = Repo.get!(WorkItem, work_item_id)

    %CurrentRun{
      id: item.id,
      work_order_id: item.work_order_id,
      run: 1,
      state: %{
        "value" => "running",
        "waiting_for" => nil,
        "reason" => nil,
        "since" => DateTime.utc_now(),
        "crashes" => 0,
        "run" => 1
      }
    }
    |> Map.merge(attrs)
    |> Repo.insert!()
  end

  def approval_request_fixture(work_item_id, attrs \\ %{}) do
    item = Repo.get!(WorkItem, work_item_id)

    %ApprovalRequest{
      work_item_id: item.id,
      work_order_id: item.work_order_id,
      station_id: item.station_id,
      request_id: Ecto.UUID.generate(),
      attempt: item.attempt,
      run: 1,
      tool_name: "Bash",
      title: "Run the tests",
      arguments_json: ~s({"command":"mix test"}),
      offered_actions: ["allow_once", "reject"],
      state: "waiting",
      raised_at: DateTime.utc_now()
    }
    |> Map.merge(attrs)
    |> Repo.insert!()
    |> ApprovalRequest.project()
  end

  def transcript_part_fixture(work_item_id, attrs \\ %{}) do
    item = Repo.get!(WorkItem, work_item_id)
    jsonl = Map.get(attrs, :jsonl, "{}\n")

    %TranscriptPart{
      work_item_id: item.id,
      station_id: item.station_id,
      attempt: 1,
      turn: 1,
      jsonl: jsonl,
      size: byte_size(jsonl),
      created_at: DateTime.utc_now()
    }
    |> Map.merge(attrs)
    |> Repo.insert!()
  end
end
