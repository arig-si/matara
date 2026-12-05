defmodule Matara.ApprovalDetailUpgradeTest do
  use ExUnit.Case, async: false

  alias Ecto.Adapters.Postgres
  alias Ecto.Migrator
  alias Matara.Repo

  @cutover 20_261_205_000_000
  @at ~U[2026-12-01 00:00:00.000000Z]

  test "the upgrade records the approval detail on existing approval events" do
    config =
      Keyword.merge(Repo.config(),
        database: "matara_approval_detail_upgrade_#{Ecto.UUID.generate()}",
        pool: DBConnection.ConnectionPool,
        pool_size: 2
      )

    assert :ok = Postgres.storage_up(config)
    on_exit(fn -> assert :ok = Postgres.storage_down(config) end)
    repo = start_supervised!({Repo, Keyword.merge(config, name: nil, url: nil)})
    Repo.put_dynamic_repo(repo)

    Migrator.run(Repo, :up, to_exclusive: @cutover, log: false)
    {item, order} = work_item()
    answered = approval_request(item, %{state: "answered", action: "allow_once"})
    closed = approval_request(item, %{state: "closed", close_reason: "run_ended"})
    answered_id = Ecto.UUID.load!(answered)
    closed_id = Ecto.UUID.load!(closed)

    events = [
      {"approval_request_raised", %{"approval_request_id" => answered_id}},
      {"approval_request_answered", %{"approval_request_id" => answered_id}},
      {"approval_request_raised", %{"approval_request_id" => closed_id}},
      {"approval_request_closed",
       %{"approval_request_id" => closed_id, "close_reason" => "run_ended"}},
      {"approval_untranslatable", %{"request_id" => closed_id, "tool_name" => "other"}},
      {"rejected", %{"approval_request_id" => answered_id}}
    ]

    for {{kind, detail}, seq} <- Enum.with_index(events, 1) do
      insert("history_events", %{
        seq: seq,
        kind: kind,
        detail: detail,
        item_id: item,
        order_id: order,
        actor: %{"kind" => "system"},
        at: @at,
        attempt: 1
      })
    end

    assert Migrator.run(Repo, :up, to: @cutover, log: false) == [@cutover]

    assert Repo.query!("SELECT detail FROM history_events ORDER BY seq").rows == [
             [%{"approval_request_id" => answered_id, "tool_name" => "record"}],
             [
               %{
                 "approval_request_id" => answered_id,
                 "tool_name" => "record",
                 "action" => "allow_once"
               }
             ],
             [%{"approval_request_id" => closed_id, "tool_name" => "record"}],
             [
               %{
                 "approval_request_id" => closed_id,
                 "tool_name" => "record",
                 "close_reason" => "run_ended"
               }
             ],
             [%{"request_id" => closed_id, "tool_name" => "other"}],
             [%{"approval_request_id" => answered_id}]
           ]
  end

  defp work_item do
    user = insert("users", %{email: "upgrade@example.test", inserted_at: @at, updated_at: @at})
    floor = insert("floors", %{name: "Upgrade", top_group_name: "Team"})
    revision = insert("revisions", %{floor_id: floor, number: 1})
    group = insert("station_groups", %{revision_id: revision, name: "Team"})
    station = insert("stations", %{revision_id: revision, group_id: group, name: "Worker"})
    order = insert("work_orders", %{revision_id: revision, submitted_by_user_id: user})

    item =
      insert("work_items", %{
        order_id: order,
        station_id: station,
        state: "in_work",
        title: "Upgrade",
        request: "Upgrade",
        attempt: 1,
        budget_nano: 1,
        own_spend_nano: 0,
        spent_nano: 0,
        wanted: %{"value" => "idle", "run" => 0}
      })

    {item, order}
  end

  defp approval_request(item, attrs) do
    insert(
      "approval_requests",
      Map.merge(attrs, %{
        item_id: item,
        runner_session_id: Ecto.UUID.bingenerate(),
        request_id: Ecto.UUID.bingenerate(),
        attempt: 1,
        run: 0,
        tool_name: "record",
        title: "Record",
        arguments_json: "{}",
        offered_actions: ["allow_once", "reject"],
        raised_at: @at
      })
    )
  end

  defp insert(table, attrs) do
    {1, [%{id: id}]} = Repo.insert_all(table, [attrs], returning: [:id])
    id
  end
end
