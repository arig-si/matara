defmodule Matara.AskUpgradeTest do
  use ExUnit.Case, async: false

  alias Ecto.Adapters.Postgres
  alias Ecto.Migrator
  alias Matara.Repo
  alias Matara.Work.Ask

  @cutover 20_261_201_000_012
  @authored "Question: keep question_id and the word question."
  @at ~N[2026-12-01 00:00:00]
  @wanted %{"value" => "idle", "run" => 2, "since" => "2026-12-01T00:00:00Z", "detail" => nil}

  test "the Ask upgrade preserves stored records and authored text and converts blocked work and history" do
    # The cutover uses unqualified SQL and Ecto migrations need two connections.
    config =
      Keyword.merge(Repo.config(),
        database: "matara_ask_upgrade_#{Ecto.UUID.generate()}",
        pool: DBConnection.ConnectionPool,
        pool_size: 2
      )

    assert :ok = Postgres.storage_up(config)
    on_exit(fn -> assert :ok = Postgres.storage_down(config) end)
    repo = start_supervised!({Repo, Keyword.merge(config, name: nil, url: nil)})
    Repo.put_dynamic_repo(repo)

    Migrator.run(Repo, :up, to_exclusive: @cutover, log: false)
    {item, order, open, answered, closed} = legacy_rows()
    open_id = Ecto.UUID.load!(open)
    answered_id = Ecto.UUID.load!(answered)
    closed_id = Ecto.UUID.load!(closed)

    Repo.query!("UPDATE work_items SET wanted = $1 WHERE id = $2", [
      Map.merge(@wanted, %{"reason" => "question", "question_id" => open_id}),
      item
    ])

    events = [
      {"question_asked", %{"question_id" => open_id, "text" => @authored, "wait" => true}},
      {"question_answered", %{"question_id" => answered_id, "answer" => "question"}},
      {"question_closed", %{"question_id" => closed_id, "reason" => "cancelled"}},
      {"wanted_changed",
       %{"question_id" => open_id, "reason" => "question", "old_reason" => "question"}},
      {"rejected", %{"reason" => "question"}}
    ]

    for {{kind, detail}, seq} <- Enum.with_index(events, 1) do
      Repo.insert_all("history_events", [
        %{
          seq: seq,
          kind: kind,
          detail: detail,
          item_id: item,
          order_id: order,
          actor: %{"kind" => "system"},
          at: @at,
          attempt: 1
        }
      ])
    end

    legacy_asks = Repo.query!("SELECT to_jsonb(q) FROM work_questions q ORDER BY id").rows
    assert length(legacy_asks) == 3
    assert Migrator.run(Repo, :up, to: @cutover, log: false) == [@cutover]
    assert Repo.query!("SELECT to_regclass('work_questions')::text").rows == [[nil]]
    assert Repo.query!("SELECT to_jsonb(a) FROM work_asks a ORDER BY id").rows == legacy_asks

    assert Ask.waited_id(%{id: Ecto.UUID.load!(item)}) == open_id

    assert Repo.query!("SELECT wanted, request FROM work_items WHERE id = $1", [item]).rows ==
             [[Map.merge(@wanted, %{"reason" => "ask", "ask_id" => open_id}), @authored]]

    assert Repo.query!("SELECT kind, detail FROM history_events ORDER BY seq").rows == [
             ["ask_asked", %{"ask_id" => open_id, "text" => @authored, "wait" => true}],
             ["ask_answered", %{"ask_id" => answered_id, "answer" => "question"}],
             ["ask_closed", %{"ask_id" => closed_id, "reason" => "cancelled"}],
             ["wanted_changed", %{"ask_id" => open_id, "reason" => "ask", "old_reason" => "ask"}],
             ["rejected", %{"reason" => "question"}]
           ]
  end

  defp legacy_rows do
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
        request: @authored,
        attempt: 1,
        budget_nano: 1,
        own_spend_nano: 0,
        spent_nano: 0,
        wanted: @wanted
      })

    attrs = %{
      item_id: item,
      asking_station_id: station,
      asking_item_id: item,
      asked_to_kind: "user",
      asked_to_id: user,
      text: @authored
    }

    answered =
      insert(
        "work_questions",
        Map.merge(attrs, %{
          state: "answered",
          answer: "question",
          answered_at: @at,
          answered_by_user_id: user
        })
      )

    open = insert("work_questions", Map.merge(attrs, %{wait: true, regarding_id: answered}))
    closed = insert("work_questions", Map.put(attrs, :state, "closed"))
    {item, order, open, answered, closed}
  end

  defp insert(table, attrs) do
    {1, [%{id: id}]} = Repo.insert_all(table, [attrs], returning: [:id])
    id
  end
end
